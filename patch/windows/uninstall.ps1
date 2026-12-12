# uninstall.ps1 — RAMFan Virtual_TEMP 补丁卸载（自动请求 UAC 提权）
#
# 删除：喂值服务 RAMFan、内核驱动服务 RAMFanPnP、System32\drivers\ramfan.sys。
# 同时默认关闭 testsigning（与 install.ps1 自动开启对应，需重启生效）。
# 注意：
#   - 内核驱动一旦加载，sc stop 可能返回 1052、ramfan.sys 被占用无法删除，
#     重启后请再次运行本脚本，检查并清理残留文件。
#   - 卸载不清除 NCT 最后写入的 Virtual_TEMP 值（保留到 NCT 复位/系统重启）。
#   - 不自动改内存完整性（HVCI）设置，不删测试证书（可能被其他测试驱动共用），
#     两者只打印命令，由你自行决定。Secure Boot 同理，需自行回 BIOS 开启。
#
# 用法（普通权限即可，自动请求 UAC）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1
#   pwsh -NoProfile -ExecutionPolicy Bypass -File .\uninstall.ps1   # PS7
#
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'

# ---- 0. 提权：非管理员时以当前宿主自动重启（UAC），不写死 pwsh.exe ----
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    $hostExe = (Get-Process -Id $PID -ErrorAction SilentlyContinue).Path
    if (-not $hostExe) {
        $hostExe = Join-Path $PSHOME $(if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' })
    }
    if (-not (Test-Path -LiteralPath $hostExe)) {
        Write-Host "ERROR: 找不到 PowerShell 宿主: $hostExe" -ForegroundColor Red
        exit 1
    }
    Write-Host '需要管理员权限，正在请求提升（UAC）...'
    $args2 = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    try {
        $p = Start-Process -FilePath $hostExe -ArgumentList $args2 -Verb RunAs -Wait -PassThru
    } catch {
        Write-Host "ERROR: 请求管理员权限失败或已被取消：$($_.Exception.Message)" -ForegroundColor Red
        exit 1
    }
    exit $p.ExitCode
}

$failed = $false
$pending = $false

function Assert-Deployment([string]$name, [string]$file) {
    sc.exe query $name | Out-Null
    if ($LASTEXITCODE -in 0, 1072) {
        $key = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
        $image = (Get-ItemProperty -LiteralPath $key -Name ImagePath).ImagePath.Trim('"')
        $image = $image -replace '^\\\?\?\\', ''
        $image = $image -replace '^\\SystemRoot\\', "$env:WINDIR\"
        if ($image -ne $file) { throw "服务 $name 指向其他路径：$image，拒绝卸载。" }
    } elseif ($LASTEXITCODE -ne 1060) {
        throw "sc query $name 失败 (exit $LASTEXITCODE)"
    }
    if (Test-Path -LiteralPath $file) {
        $source = Join-Path $PSScriptRoot (Split-Path -Leaf $file)
        if ($source -eq $file) { throw '请从原始解压目录运行卸载脚本。' }
        $expected = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
        if (-not $expected -or (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $expected) {
            throw "无法确认 $file 属于本安装包，请使用安装时的原始版本。"
        }
    }
}

function Remove-Deployment([string]$name, [string]$file) {
    $loaded = $false
    sc.exe query $name | Out-Null
    if ($LASTEXITCODE -eq 0) {
        sc.exe stop $name
        if ($LASTEXITCODE -eq 1052 -and $name -eq 'RAMFanPnP') {
            Write-Warning '驱动无法热卸载，需重启释放。'
            $loaded = $true
            $script:pending = $true
        } elseif ($LASTEXITCODE -eq 0) {
            $deadline = (Get-Date).AddSeconds(10)
            do {
                Start-Sleep -Milliseconds 300
                $state = sc.exe query $name
                if ($LASTEXITCODE -eq 1060) { break }
                if ($LASTEXITCODE -ne 0) { throw "sc query $name 失败 (exit $LASTEXITCODE)" }
                if ($state -match '\bSTOPPED\b') { break }
                if ((Get-Date) -ge $deadline) { throw "等待 $name 停止超时。" }
            } while ($true)
        } elseif ($LASTEXITCODE -notin 1060, 1062) {
            throw "sc stop $name 失败 (exit $LASTEXITCODE)"
        }
        sc.exe delete $name
        if ($LASTEXITCODE -notin 0, 1060, 1072) { throw "sc delete $name 失败 (exit $LASTEXITCODE)" }
        sc.exe query $name | Out-Null
    }
    if ($LASTEXITCODE -in 0, 1072) {
        Write-Warning "$name 仍存在或已标记删除，需重启后复查。"
        $script:pending = $true
    } elseif ($LASTEXITCODE -ne 1060) {
        throw "sc query $name 失败 (exit $LASTEXITCODE)"
    } else {
        Write-Host "已确认服务 $name 不存在。"
    }

    # 服务项已不存在时也清理上一次卸载留下的副本，保留日志。
    if ($loaded) {
        Write-Warning "重启后请再次运行卸载脚本删除 $file。"
        return
    }
    if (Test-Path -LiteralPath $file) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw "不是文件：$file" }
        try {
            Remove-Item -LiteralPath $file -Force
        } catch [IO.IOException] {
            if (($_.Exception.HResult -band 0xffff) -notin 32, 33) { throw }
            Write-Warning "$file 被占用，需重启后重新卸载。"
            $script:pending = $true
            return
        }
        if (Test-Path -LiteralPath $file) { throw "未能删除 $file" }
        Write-Host "已删除 $file"
    }
}

try {
    $svcFile = 'C:\ProgramData\RAMFan\ramfan-service.exe'
    $sysFile = Join-Path $env:WINDIR 'System32\drivers\ramfan.sys'
    Assert-Deployment RAMFan $svcFile
    Assert-Deployment RAMFanPnP $sysFile
    Remove-Deployment RAMFan $svcFile
    Remove-Deployment RAMFanPnP $sysFile
} catch {
    Write-Host "ERROR: 卸载未完成，未修改 testsigning：$_" -ForegroundColor Red
    exit 1
}

# 默认关闭 testsigning。已删除的配置项不重复删除。
$bcd = Join-Path $env:WINDIR 'System32\bcdedit.exe'
function Test-SigningEntry {
    $entries = & $bcd /enum '{current}'
    if ($LASTEXITCODE -ne 0 -or -not $entries) { throw "查询启动配置失败 (exit $LASTEXITCODE)" }
    return [bool]($entries -match '^\s*testsigning\s+')
}
try {
    if (Test-SigningEntry) {
        & $bcd /deletevalue testsigning
        if ($LASTEXITCODE -ne 0) { throw "删除 testsigning 失败 (exit $LASTEXITCODE)" }
        if (Test-SigningEntry) { throw '启动配置仍包含 testsigning。' }
        Write-Host '已删除 testsigning 配置，重启后生效。'
        $pending = $true
    }
} catch {
    Write-Host "ERROR: $_" -ForegroundColor Red
    $failed = $true
}

if ($failed) {
    Write-Host '=== 卸载未完成，请处理上述错误后重试 ===' -ForegroundColor Red
    exit 1
} elseif ($pending) {
    Write-Host '=== 卸载待重启，请重启后再次运行本脚本确认并清理残留文件 ===' -ForegroundColor Yellow
} else {
    Write-Host '=== 卸载完成 ===' -ForegroundColor Green
}
Write-Host 'Secure Boot：安装时若你在 BIOS 关闭过，卸载后请自行回 BIOS 重新开启（本脚本不碰 BIOS）。'
Write-Host '内存完整性（HVCI）与测试证书未自动改动；如需恢复/删除（自行决定）：'
Write-Host '  # 重新启用内存完整性：Windows 安全中心 → 设备安全性 → 内核隔离 → 内存完整性 → 开'
Write-Host '  或者（管理员）：'
Write-Host "    New-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard' -Name EnableVirtualizationBasedSecurity -PropertyType DWord -Value 1 -Force"
Write-Host "    New-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' -Name Enabled -PropertyType DWord -Value 1 -Force"
Write-Host '  删除测试证书（其他测试驱动可能共用，谨慎）：'
Write-Host '  Get-ChildItem Cert:\LocalMachine\Root, Cert:\LocalMachine\TrustedPublisher |'
Write-Host "    Where-Object { `$_.Subject -like '*RAMFanTestSign*' } | Remove-Item"
exit 0
