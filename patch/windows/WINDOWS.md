# RAM-FAN（Windows 补丁）— 受控非 PnP 访问

将 DIMM 温度持续写入 NCT6796D 的 `Virtual_TEMP`（SIO 页 `0x0c` / reg `0x36`），使 `FAN5=MEM_FAN` 在 BIOS 温度源为“内存温度”时按 BIOS 曲线运行。

驱动采用非 PnP 控制设备架构，不绑定 PnP 设备栈，也不接收 `EvtDeviceAdd` 或 translated resources：

- 驱动以普通内核服务加载（`sc create RAMFanPnP type= kernel`），创建控制设备 `\Device\RamFanVirtTemp`。
- `IOCTL_RAMFAN_QUERY_HW`：通过系统 PnP 枚举确认 PCI `DEV_790B` 存在，并探测标准 SIO `0x2e/0x2f` 的 NCT chip id，作为拒绝式硬件门禁。
- `IOCTL_RAMFAN_READ_DIMM_TEMP`：受控 SMBus 读取（`0xb00` 事务寄存器，命令 `0x31`，地址 `0x53..0x50`）。
- `IOCTL_RAMFAN_FEED_ONCE`：单次完成读取、校验、取最高温、写回并读回校验（NCT page `0x0c` / reg `0x36`，含页保存与恢复）。每轮全读 4 槽，有效温度范围 `1..120°C`（屏蔽 `0°C`），单槽瞬时异常或超时同轮重试一次；四槽均无有效读数时整轮跳过写入。身份门禁带 60 秒缓存心跳。
- 用户态服务：`--identity` 门禁检查、`--dimm` 读取测试、`--once` 单次写回、`--install`/`--uninstall`；SCM 常驻以 0.5 秒周期执行 `FEED_ONCE`（`AUTO_START` 开机自启，依赖 `RAMFanPnP`），支持连续失败退避、恢复失败独立 `FATAL`、日志节流，停止时保留 NCT 当前值。

## 硬件访问边界

- **身份校验**：适用主板为 MS-iCraft B850 AIGA。驱动的 `HwMatched` 判定检查系统枚举中是否存在目标控制器 `DEV_790B` 且 NCT chip id 为 `0xd802`，不额外读取主板型号字符串。
- **端口访问**：驱动直接访问下方列出的固定端口，无系统级独占仲裁，运行前需关闭其他同类硬件监控工具。

驱动访问范围限定为：读取 `Enum\PCI`（`DEV_790B` 存在性）、标准 SIO `0x2e/0x2f`（chip id 探针）、SMBus 基址 `0xb00` 事务寄存器（SPD word-read，命令 `0x31`）、NCT 自定义 SIO `0x295/0x296`（仅写 page `0x0c` / reg `0x36` 并读回校验，含页保存与恢复）。不提供任意端口或任意寄存器 IOCTL。

## 前置条件

- Windows 11 x64（10.0.26200 已验证），管理员权限（安装脚本可自动 UAC 提权）。
- Visual Studio Build Tools 2022+（C++ 负载）+ Windows SDK + WDK 10。
- 目标机硬件：AMD FCH SMBus `VEN_1022&DEV_790B`；NCT chip id `0xd802`。
- testsigning 开启、测试证书 `RAMFanTestSign` 在 Machine 存储（`experiment-b-prep.ps1` 可准备）。
- 开发脚本用 PowerShell 7；分发脚本 `install.ps1`/`uninstall.ps1` 兼容 PowerShell 5.1。

## 构建

```powershell
pwsh -File build.ps1 -Configuration Debug
pwsh -File build.ps1 -Configuration Release
```

产物：`driver\x64\<Config>\ramfan.sys`、`service\x64\<Config>\ramfan-service.exe`。

## 纯逻辑自检（本机，无硬件访问）

```powershell
pwsh -NoProfile -File .\test-identity-model.ps1
pwsh -NoProfile -File .\test-smbus-model.ps1
```

- `test-identity-model.ps1` 编译并运行驱动实际使用的 `identity_model.c`，覆盖 chip id 匹配/失败/非预期/控制器缺失判定。
- `test-smbus-model.ps1` 验证 HST 状态分类、温度换算、温度范围和 SPD 地址顺序。

两个脚本不加载驱动、不打开设备、不访问端口。

## 编译、签名和打包

```powershell
pwsh -NoProfile -File .\build-release.ps1
```

在 `patch/windows/` 下运行。需要 PowerShell 7、PATH 中的 `7z.exe`、Windows SDK 的 x64 SignTool，以及 `LocalMachine\My` 中与 `RAMFanTestSign.cer` 匹配且可用的签名私钥。签名主机须能通过 `signtool verify /pa` 验证该证书。

脚本运行两项离线自检并编译 x64 Release，在临时目录中签署驱动（`/ph`）和服务副本，逐一验签。两份二进制、安装和卸载脚本、公开证书、安装指南、README 和许可证共八个文件打入 7z。通过 `7z t` 后写入 `release/B850AIGA-RAM-FAN-PatchFix.7z` 并输出 SHA-256。脚本不安装驱动，也不上传文件。

## 实机安装/验证（分发脚本，一键流程）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

第一遍运行：检测 Secure Boot（ON 则提示去 BIOS 关闭，脚本不能改）→ testsigning OFF 则自动 `bcdedit /set testsigning on` → 内存完整性运行/配置为启用则自动关闭（注册表）→ 测试证书缺失则自动导入同目录 RAMFanTestSign.cer → 有上述改动则提示重启。重启后再次运行同一脚本完成安装：复制驱动到 `%WinDir%\System32\drivers\ramfan.sys`，`sc create RAMFanPnP`（type= kernel, **auto**），复制服务到 `C:\ProgramData\RAMFan\ramfan-service.exe` 并 `--install`（AUTO_START + 依赖 RAMFanPnP），`sc start` 两者（0.5s 常驻喂值）。

安装后查看日志。常驻服务独占控制设备，运行时不要并行执行 `--identity`、`--dimm` 或 `--once`。单次自检须先停喂值服务，完成后恢复，步骤见 [INSTALL.md](INSTALL.md)。

```powershell
Get-Content C:\ProgramData\RAMFan\ramfan.log -Tail 20   # 观察喂值循环
```

部署前检查同名服务及目标文件，冲突时停止。部署失败时按喂值服务、驱动的顺序尝试清理本次新增的服务和文件。不要并发注册同名服务：`--install` 也会对已存在的服务返回成功。

卸载脚本 `uninstall.ps1` 自动提权，检查服务删除、文件清理及 testsigning 配置。失败返回 `1`；待重启或清理完成返回 `0`。如提示待重启，重启后重跑卸载脚本。

开发用脚本 `identity-gate-prep.ps1` / `identity-gate-rollback.ps1` 与分发脚本并存，用于开发阶段逐级验证身份门禁、SMBus 读取与单次写回。

身份门禁未通过时检查：

- `ControllerFound=0`：系统 PnP 枚举中不存在 `VEN_1022&DEV_790B`（非目标硬件或该控制器被禁用）。
- `ChipId=ffff`：标准 SIO `0x2e/0x2f` 探针失败（端口被占用、无 NCT 芯片或访问被拒）。
- 身份校验未通过时，驱动拒绝执行后续读取与写回。

## 已知风险与边界

- 控制设备 ACL 仅允许 SYSTEM 与管理员访问。
- 标准 SIO `0x2e/0x2f` 与自定义端口 `0x295/0x296` 为主板级共享端口，运行前需停止 HWiNFO、OpenHardwareMonitor 等工具（`install.ps1` 会检测）。
- 仅写入 NCT page `0x0c` / reg `0x36`（`Virtual_TEMP`），不修改曲线、模式或温度源。所有槽位均无有效读数时跳过本轮写入（保留旧值），连续长时间失败会导致旧值过期。
- 停止服务或卸载驱动不清除 NCT 最后写入值，该值保持到 NCT 复位或系统重启。
- `sc stop` 返回 1052：内核驱动加载后无法热卸载，需重启释放文件（服务项删除后不会再次自动加载）。
- 本驱动为自签测试版，需开启 `testsigning` 并关闭 Secure Boot 与内存完整性。

## 组件

| 组件           | 文件                                                              | 说明                                                                                                             |
| -------------- | ----------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| 内核驱动       | `driver/ramfan.c`、`driver/hw.c`、`driver/identity_model.c` | 非 PnP 控制设备；门禁 + 读取 + 写回 + 温度屏蔽/重试                                                              |
| 身份判定纯逻辑 | `driver/identity_model.h`、`driver/identity_model.c`          | 无 WDF 依赖：chip id 匹配判定，宿主自检使用                                                                      |
| 共享定义       | `driver/ramfan_ioctl.h`                                         | IOCTL、固定目标端口白名单、硬件常量                                                                              |
| 用户态服务     | `service/ramfan-service.c`                                      | `--identity`/`--dimm`/`--once`；SCM 常驻 0.5s 循环（`--install`/`--uninstall`）                        |
| 构建           | `build.ps1`                                                     | 定位 VS/WDK，x64 Debug/Release                                                                                   |
| 发布打包 | `build-release.ps1` | 自检、编译、签名、验签和 7z 打包 |
| 分发安装       | `install.ps1`、`uninstall.ps1`                                | 自动提权；一键配置环境（testsigning/HVCI/证书）+ 重启续装 + AUTO_START 部署；卸载默认关 testsigning；PS 5.1 兼容 |
| 安装说明       | `INSTALL.md`                                                    | 面向测试版用户的安装/卸载/风险说明                                                                               |
| 测试证书       | `RAMFanTestSign.cer`                                            | 公钥证书（驱动加载失败 577 时导入）                                                                              |
| 开发脚本       | `identity-gate-prep.ps1`、`identity-gate-rollback.ps1`        | 签名 + 加载驱动 + 运行检查                                                               |
| 历史工具       | `experiment-b-prep.ps1`、`experiment-b-rollback.ps1`          | 证书/签名/清理通用工具；`experiment-b-logs/` 结果不入库                                                        |
