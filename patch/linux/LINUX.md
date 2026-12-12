# ram-fan-virtual-temp（Linux 补丁）

把 DIMM 温度持续喂给 NCT6796D 的 `Virtual_TEMP`（SIO 页 `0x0c` reg `0x36`），
使 `FAN5=MEM_FAN` 在 BIOS 数据源为"内存温度"时按 BIOS 曲线运行。

每 0.5 秒：读内核 `spd5118` hwmon（sysfs）各 `temp*_input` → 取有效读数最高值 → 写入。
只写这一个寄存器；不修改曲线、温度源、模式、BIOS 或内核驱动。

## 为什么读 sysfs 而不是自己发 SMBus

目标机的 `i2c_piix4` 已绑定 FCH SMBus `0xb00`，两根 DIMM 分别对应两个 `spd5118` hwmon 设备。直接从用户态发起 SMBus 事务无法与内核协调，因此服务只从 sysfs 读取温度。

## 编译和打包

在 `patch/linux/` 下执行 `bash build-release.sh`。需要 Bash、GNU tar、gzip、GNU coreutils、Rust x86-64 GNU 工具链、rustfmt 和 Clippy。

脚本离线检查格式、编译和测试，构建 Release 二进制，将其与 systemd 单元、安装指南、README 和许可证打包。核对包内文件后写入仓库根目录下的 `release/B850AIGA-RAM-FAN-PatchFix.tar.gz` 并输出 SHA-256。单独编译可执行 `cargo build --release --frozen`。

## 实机验证

需要 root（`/dev/port`）。测试前记录基线：

```bash
sudo modprobe nct6775           # 每次重启后需手动加载，出现 hwmon9
cat /sys/class/hwmon/hwmon9/{fan5_input,pwm5}
sudo target/release/ram-fan-virtual-temp --once   # 逐传感器打印读数与写入结果（cwd=patch/linux）
echo $?
cat /sys/class/hwmon/hwmon9/{fan5_input,pwm5}     # 对照转速变化
```

验收点：两个 `spd5118` 传感器全部读到合理温度；写入读回一致；
`pwm5`/`fan5_input` 随温度变化（历史数据：30°C→76/1031rpm，40°C→101/1326rpm）。

## 安装为服务

```bash
sudo install -Dm755 target/release/ram-fan-virtual-temp /usr/local/sbin/ram-fan-virtual-temp
sudo install -Dm644 ram-fan-virtual-temp.service /etc/systemd/system/ram-fan-virtual-temp.service
sudo systemctl daemon-reload
sudo systemctl enable --now ram-fan-virtual-temp.service
journalctl -u ram-fan-virtual-temp -f
```

## 回滚

```bash
sudo systemctl disable --now ram-fan-virtual-temp.service
sudo rm /etc/systemd/system/ram-fan-virtual-temp.service /usr/local/sbin/ram-fan-virtual-temp
```

注意：停止服务**不会**清除最后一次写入的 `0x0c:0x36` 值——它会保持到 NCT 复位/重启。
要恢复"失效基线"（约 941 rpm）必须重启，而不是只停服务。

## 失败行为

- 任一已发现传感器本轮读取失败：整轮跳过写入（保持上一次值），日志给出首个错误。
- 没有任何传感器（`spd5118` 未加载等）：本轮不写。
- 模块重载换号后，服务按新扫描结果重新发现传感器。采样时通过 `/proc/self/fd` 在同一个打开的目录内核对 `name` 并读取温度。目录编号被其他设备复用或无法访问该目录时，跳过本轮写入。
- NCT 写失败或读回不一致：记 ERROR，下一轮重试。
- 读取失败时不写 0°C、不写猜测值；仅写入传感器实际回报的 0–120°C 读数。

## 已验证状态与已知风险

- 目标机实测：与 `nct6775` 同时运行的两分钟采样中未观察到毛刺。用户态多步 SIO 访问无法与内核驱动保持原子性，仍有竞态风险。
- 服务在 `ProtectSystem=strict` 下可正常访问 `/dev/port` 和 `/sys`。
- 读取失败时跳过写入并告警，不设超时回退温度。
