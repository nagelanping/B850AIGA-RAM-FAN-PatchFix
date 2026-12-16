# B850 AIGA 内存风扇补丁维护指南

Linux 和 Windows 均已实现。只处理已报告的问题、必要的兼容性修复、文档和经批准的发布。不要从旧实验记录推导新任务。

## 接手与目录

1. 先看 `git status -sb`、`git log -1 --oneline` 和[维护交接](dev-docs/HANDOFF.md)。保留已有改动。
2. 根据问题查[用户说明](README.md)、[Linux 维护说明](patch/linux/LINUX.md)或 [Windows 维护说明](patch/windows/WINDOWS.md)。随包安装说明分别在 [Linux](patch/linux/INSTALL.md) 和 [Windows](patch/windows/INSTALL.md) 目录。
3. 先复现并查调用方，再改负责该行为的模块。一次只修一个问题，不顺带重构另一平台或扩展硬件范围。

`ref/` 是只读分析材料。源码注释中的旧 `LOG.md`、`WORKFLOW.md` 按平台查 `archive/0.1/linux/` 或 `archive/implementation/`。这些快照只用于追溯，保留当时的路径、进度和审批记录。

`release/` 是本地发布目录；`tmp/` 保留旧分析产物。新任务草稿放 `.agent/scratch/<日期>_<主题>/`，结案后移入本地 `archive/<日期>_<主题>/`。不要提交产物、私钥或机器日志。

## 唯一权威实现

路径相对各平台的 `patch/linux/` 或 `patch/windows/`。

| 职责                   | 实现入口                                                                                                      |
| ---------------------- | ------------------------------------------------------------------------------------------------------------- |
| Linux 周期与完整性判断 | `src/main.rs` 的 `run_cycle`                                                                              |
| Linux 传感器与单位换算 | `src/sysfs.rs` 的 `read_hwmon_temps`、`millideg_to_celsius`                                             |
| Linux 端口与写回       | `src/port.rs`、`src/nct.rs` 的 `select_page`、`write_virtemp`                                         |
| Windows 服务调度与自检 | `service/ramfan-service.c`，单次自检入口 `RunFeedOnce`                                                    |
| Windows 身份判断       | `driver/identity_model.c` 的 `RamFanEvaluateIdentity`                                                     |
| Windows 完整写回事务   | `driver/ramfan.c` 的 `RamFanFeedOnce`；端口操作在 `driver/hw.c`，接口和常量在 `driver/ramfan_ioctl.h` |

## 硬件与失败行为

- 两个平台默认每 0.5 秒采样，取最高有效 DIMM 温度。只向 NCT `Virtual_TEMP`（页 `0x0c`、寄存器 `0x36`，整数 °C）写温度并读回校验。选择页时保留高四位。
- 不刷 BIOS，不改 BIOS 变量、页 `0x09` 的曲线、模式或温度源。停服务不清除末值；持续失败会使温度过期，不能写猜测值或承诺失效保护。
- Linux 只用 Rust 标准库，经 `spd5118` hwmon 读温度，经 `/dev/port` 写回。范围 `0..120°C`，读取不完整就跳过本轮。不改 `nct6775`，不自行抢占 SMBus。
- Windows 的 `RAMFanPnP` 是非 PnP KMDF 驱动。服务常驻循环调用 `IOCTL_RAMFAN_FEED_ONCE`，不接触裸端口。驱动锁住完整事务，写前保存页，成功和失败均尝试恢复。
- Windows 每轮读四槽，范围 `1..120°C`，瞬时异常或超时同轮重试一次。允许部分槽有效，无有效温度不写。不要套用 Linux 的完整性规则。
- 身份不匹配时拒绝读温和写回。固定端口范围见 Windows 维护说明，不新增通用端口或寄存器接口，不引入第三方端口驱动。SMBus 超时清理须有界，禁止强制复位共享控制器。

## 目标机实测（Measured, not assumed）

- `FAN5=MEM_FAN` 使用的源 `0x0a` 是软件写入值，不是 DDR 传感器。Linux `temp_sel` 是 hwmon 通道索引，不能直接当作源编码。
- SMBus 成功时 `HST_STS` 也可能置位 `0x02`。SPD 的 7 位地址 `0x53` 对应读地址字节 `0xa7`。
- Windows 目标机无法用 `HalGetBusDataByOffset` 读取 PCI 配置，`PNP0C02` 过滤驱动和功能驱动替换均不可行。不要恢复这些路径。身份匹配不代表持有或独占资源。
- 驱动内部锁不能排除固件、ACPI/WMI、监控软件或 Linux 内核的并发访问。实机验证时停止其他访问 NCT 或 SMBus 的工具。

## 授权与实机操作

- 签名、加载驱动、实机读写、提权、改动系统设置、重启、推送或对外发布前，直接向机主说明操作及影响，取得本次明确同意。不得沿用历史授权。
- Linux 需要 root 的 `/dev/port` 操作由用户执行。两个平台的 `--once` 都会写硬件，不属于离线测试。
- Windows 仅交付测试签名版，须说明安全设置变化及卸载后的残留。
- 实机操作前记录原值和回滚方法；记录 OS、BIOS、内存、基线、命令、结果、签名状态、回滚结果和未决风险。

## 验证与提交

文档改动检查相对路径、命令、归档完整性和 `git diff --cached --check`。非平凡硬件逻辑要有可运行的回归检查。

Linux 代码改动在 `patch/linux/` 执行：

```sh
cargo fmt --check
cargo check --offline
cargo test --offline
cargo clippy --offline
```

Windows 代码改动在配有 VS、SDK、WDK 的 Windows 主机上，从 `patch/windows/` 执行：

```powershell
pwsh -NoProfile -File .\test-identity-model.ps1
pwsh -NoProfile -File .\test-smbus-model.ps1
pwsh -File .\build.ps1 -Configuration Release
```

## 本地发布包

从仓库根目录执行。脚本仅生成本地文件，不安装、不上传。Windows 脚本包含签名步骤，执行前须请示。

| 平台         | 编译、检查和打包                                            | 产物                                         |
| ------------ | ----------------------------------------------------------- | -------------------------------------------- |
| Linux x86-64 | `bash patch/linux/build-release.sh`                       | `release/B850AIGA-RAM-FAN-PatchFix.tar.gz` |
| Windows x64  | `pwsh -NoProfile -File .\patch\windows\build-release.ps1` | `release/B850AIGA-RAM-FAN-PatchFix.7z`     |

Windows 交付前须完成静态检查、驱动页哈希签名和服务签名验证、安装与重启续装、自启、卸载和回滚实测。

## 审查与记录

每项大任务及 `patch/` 改动均须在提交和打包前经独立子代理审查。核对端口、状态位、单位、平台差异、IOCTL、签名与资源限制、并发、失败和停止策略、回滚及历史证据。主代理复核差异后使用声明式提交。

`dev-docs/` 随代码入库。未结项写入交接，待用户决定的取舍写入[决策记录](dev-docs/DECISIONS.md)，二者均不构成授权。按 ISO 周在 `dev-docs/logs/YYYY-Www.md` 顶部追加验证结果和限制。实现入口、硬件约束或命令改变时同步重写对应说明。
