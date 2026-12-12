# PowerShell 7：构建、测试签名并打包，不安装或加载驱动。
#Requires -Version 7.0
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$release = Join-Path $root 'release'
$name = 'B850AIGA-RAM-FAN-PatchFix.7z'
$sevenZip = (Get-Command 7z.exe -CommandType Application | Select-Object -First 1).Source
$kits = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
$signTool = Get-ChildItem $kits -Recurse -Filter signtool.exe |
    Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $signTool) { throw '未找到 x64 signtool.exe。' }

& "$PSScriptRoot\test-identity-model.ps1"
& "$PSScriptRoot\test-smbus-model.ps1"
& "$PSScriptRoot\build.ps1" -Configuration Release

$stage = Join-Path $release ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage -Force | Out-Null
try {
    Copy-Item -LiteralPath "$PSScriptRoot\driver\x64\Release\ramfan.sys", "$PSScriptRoot\service\x64\Release\ramfan-service.exe" -Destination $stage
    foreach ($file in 'install.ps1', 'uninstall.ps1', 'INSTALL.md', 'RAMFanTestSign.cer') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination $stage
    }
    Copy-Item -LiteralPath "$root\README.md", "$root\LICENSE" -Destination $stage

    # 用随包公钥证书的指纹选择私钥，避免同名证书错配。
    $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new("$stage\RAMFanTestSign.cer")
    $thumb = $cert.Thumbprint
    if (-not (Get-Item "Cert:\LocalMachine\My\$thumb").HasPrivateKey) { throw '缺少与随包证书匹配的签名私钥。' }
    Push-Location -LiteralPath $stage
    try {
        foreach ($file in 'ramfan.sys', 'ramfan-service.exe') {
            $options = @('/fd', 'sha256', '/sm', '/s', 'My', '/sha1', $thumb)
            if ($file -eq 'ramfan.sys') { $options += '/ph' }
            & $signTool.FullName sign @options $file
            if ($LASTEXITCODE -ne 0) { throw "$file 签名失败。" }
            & $signTool.FullName verify /pa $file
            if ($LASTEXITCODE -ne 0) { throw "$file 签名验证失败。" }
        }
        $files = @(Get-ChildItem -File -Name)
        if ($files.Count -ne 8) { throw '发布文件数量不符。' }
        & $sevenZip a -t7z $name @files
        if ($LASTEXITCODE -ne 0) { throw '7z 打包失败。' }
        & $sevenZip t $name
        if ($LASTEXITCODE -ne 0) { throw '7z 完整性检查失败。' }
    } finally {
        Pop-Location
    }
    $archive = Join-Path $release $name
    [IO.File]::Move((Join-Path $stage $name), $archive, $true)
    Get-FileHash -LiteralPath $archive -Algorithm SHA256
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
