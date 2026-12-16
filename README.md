# MS-iCraft B850 AIGA 内存风扇曲线修复

修复 MAXSUN MS-iCraft B850 AIGA（铭瑄 B850 瑷珈）主板的固件 Bug：系统重启后，`FAN5=MEM_FAN` 内存风扇转速曲线失效，风扇不再跟随内存温度调速。

- **零固件侵入**：不刷 BIOS、不改写 BIOS 中已有设置，仅在系统后台补齐固件漏写的温度通道。
- **跨平台开机自启**：提供实机验证的 Linux 正式版（systemd 服务）与 Windows 一键安装版（测试签名），重启后自动恢复随温调速。
- **安全可逆**：严格限定只写单一温度寄存器，随时可停用或卸载，不留固件修改痕迹。

发布包见本仓库 Releases 页面。

## 问题根因

通过固件分析确认，BIOS 将 `FAN5=MEM_FAN` 的温度源配置为 NCT6796D 的 `Virtual_TEMP`（SIO 页 `0x0c`、寄存器 `0x36`）。该通道没有绑定硬件传感器，固件只在 BIOS Setup 打开内存风扇曲线页面时写入温度；进入操作系统后不再更新，风扇因此停留在低转速。

本补丁以 0.5 秒周期读取各条 DIMM 的实时温度，取最高有效值写入 NCT `Virtual_TEMP` 并读回校验，使内存风扇按 BIOS 中原有曲线正常工作。全过程不修改风扇曲线、温度源、BIOS 或固件。

### Bug 与修复示意图

![MS-iCraft B850 AIGA 内存风扇固件缺陷与双平台修复架构图](docs/assets/architecture.svg)

## 实现概览

两个平台均采用最小权限与最小写入面设计，不引入第三方端口驱动：

| 维度     | Linux (`patch/linux`)                              | Windows (`patch/windows`)                                                                  |
| -------- | ---------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| 形态     | 纯 Rust 标准库守护进程（零外部 crate）+ systemd 服务 | 非 PnP KMDF 内核驱动 `RAMFanPnP` + SCM 常驻服务 `RAMFan`                                 |
| 温度读取 | 读取内核 `spd5118` hwmon（sysfs）                  | 驱动内经 AMD FCH SMBus (`0xb00`) 直接执行 SPD word-read                                    |
| 写回校验 | 经 `/dev/port` 写入 `0x0c:0x36` 并读回校验       | 驱动加锁完成读温、页保存、写回、读回校验与页恢复                                             |
| 硬件保护 | 有效范围 `0..120°C`，读取不完整即跳过本轮         | 拒绝式硬件门禁（PCI `DEV_790B` + NCT chip id `0xd802`），固定端口白名单，无通用 I/O 接口 |

## 下载与安装

从本仓库 GitHub Releases 页面下载对应平台的发布包：

| 平台    | 发布包                               | 说明                                 |
| ------- | ------------------------------------ | ------------------------------------ |
| Linux   | `B850AIGA-RAM-FAN-PatchFix.tar.gz` | 需 `spd5118` hwmon                 |
| Windows | `B850AIGA-RAM-FAN-PatchFix.7z`     | 测试签名版，安装前请阅读下方安全说明 |

解压后，按包内 `INSTALL.md` 安装。

### Windows 说明

该版本使用自签测试证书。安装脚本 `install.ps1` 会自动开启 `testsigning`、关闭内存完整性并导入测试证书；需要重启时脚本会提示，重启后再次运行即可完成安装。**Secure Boot 须在 BIOS/UEFI 中手动关闭**（脚本无法修改），检测到仍处于开启状态时脚本会给出提示。

关闭 Secure Boot 与内存完整性会降低系统安全防护，请确认可接受后再安装。运行 `uninstall.ps1` 卸载时默认会关闭 `testsigning`（重启后生效）；Secure Boot 与内存完整性如需恢复，可按需在 BIOS 和 Windows 安全中心中重新开启。

- **内存完整性与 VBS**：关闭内存完整性会连带停用基于虚拟化的安全（VBS）组件，部分依赖 VBS 的内核级游戏反作弊可能报错或无法启动。若使用此类游戏且依赖内存完整性，建议不安装本补丁或仅在需要时临时使用。
- **测试模式水印**：`testsigning` 开启期间，桌面右下角会显示“测试模式”水印，这是 Windows 对测试签名模式的正常标识，关闭 `testsigning` 后即消失（同时驱动不再加载）。本补丁不隐藏水印，也不建议使用第三方去水印工具。

## 验证与边界

- **Linux**：安装、观测与管理见包内 `INSTALL.md`（由 systemd 托管）。
- **Windows**：安装后查看 `C:\ProgramData\RAMFan\ramfan.log` 中最新的 `FEED ok` 记录。常驻服务 `RAMFan` 独占设备，运行时不要并行执行 `--once` 自检。

边界行为：停止服务不会清除最后一次写入的 `Virtual_TEMP` 值，该值保持到 NCT 复位或系统重启；连续读取失败时会保持旧值，长时间失败会导致旧值过期。

## 已验证范围

- **主板**：MAXSUN MS-iCraft B850 AIGA（含 PCI `VEN_1022&DEV_790B` FCH SMBus、NCT chip id `0xd802`）。
- **BIOS**：`E1.6D` 已实机验证；`E2.7D` 固件静态比对未见修复逻辑，基本确认 Bug 未修复。
- **温度源**：Linux 内核 `spd5118` hwmon；Windows FCH SMBus SPD word-read。
- **NCT 芯片**：NCT6796D-S / NCT6799D 兼容系列。

其他主板、其他 NCT 型号或缺少上述温度源的系统不在已验证范围内。

## 仓库结构与文档

- [docs/blog-ram-fan-fix.md](docs/blog-ram-fan-fix.md)：问题排查经过与双平台实现记录。
- [patch/linux/LINUX.md](patch/linux/LINUX.md) / [patch/linux/INSTALL.md](patch/linux/INSTALL.md)：Linux 端实现、构建打包与安装指南。
- [patch/windows/WINDOWS.md](patch/windows/WINDOWS.md) / [patch/windows/INSTALL.md](patch/windows/INSTALL.md)：Windows 驱动与服务架构、自检构建、签名打包与安装说明。
- `ref/`：只读 BIOS 分析与硬件探测参考材料。

## 许可证

MIT License。分发需保留版权。
