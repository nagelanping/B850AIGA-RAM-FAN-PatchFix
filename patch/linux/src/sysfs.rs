//! sysfs 后端：从内核 `spd5118` hwmon 读取 DIMM 温度（毫摄氏度）。
//!
//! 实机验证（2026-09-04）：两根 DIMM 对应 `spd5118` hwmon 各一个（hwmon4/hwmon6），
//! 内核经 `i2c_piix4`（FCH SMBus 0xb00）按需采样。读 sysfs 避免用户态 raw SMBus
//! 与内核竞争（WORKFLOW.md 阶段 0 第 2 条的优先路径）。

use std::fs;
use std::io;
use std::os::fd::AsRawFd;
use std::path::{Path, PathBuf};

const SENSOR_NAME: &str = "spd5118";

/// hwmon 目录是否仍是本传感器。目录消失返回 false，其它 I/O 错误向上传递。
pub fn is_sensor(dir: &Path) -> io::Result<bool> {
    match fs::metadata(dir) {
        Ok(_) => {}
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(e) => return Err(e),
    }
    Ok(fs::read_to_string(dir.join("name"))?.trim() == SENSOR_NAME)
}

/// 扫描 /sys/class/hwmon，返回所有 spd5118 hwmon 目录。
pub fn find_sensor_hwmuns() -> io::Result<Vec<PathBuf>> {
    let mut out = Vec::new();
    for entry in fs::read_dir("/sys/class/hwmon")? {
        let dir = entry?.path();
        if is_sensor(&dir)? {
            out.push(dir);
        }
    }
    Ok(out)
}

/// 读取一个 hwmon 目录下全部 temp*_input，返回 (文件路径, 摄氏度) 列表。
pub fn read_hwmon_temps(dir: &Path) -> Vec<(PathBuf, io::Result<u32>)> {
    // hwmon 编号可能在扫描后被复用。名称和温度必须来自同一个已打开的目录。
    let sensor = match fs::File::open(dir) {
        Ok(sensor) => sensor,
        Err(e) => return vec![(dir.to_path_buf(), Err(e))],
    };
    let pinned = PathBuf::from(format!("/proc/self/fd/{}", sensor.as_raw_fd()));
    match is_sensor(&pinned) {
        Ok(true) => {}
        Ok(false) => {
            let err = io::Error::new(io::ErrorKind::InvalidData, "hwmon is no longer spd5118");
            return vec![(dir.to_path_buf(), Err(err))];
        }
        Err(e) => return vec![(dir.to_path_buf(), Err(e))],
    }
    let mut out = Vec::new();
    let rd = match fs::read_dir(&pinned) {
        Ok(rd) => rd,
        Err(e) => return vec![(dir.to_path_buf(), Err(e))],
    };
    for entry in rd {
        let e = match entry {
            Ok(e) => e,
            Err(e) => return vec![(dir.to_path_buf(), Err(e))],
        };
        let name = e.file_name().to_string_lossy().into_owned();
        let channel = name
            .strip_prefix("temp")
            .and_then(|s| s.strip_suffix("_input"));
        if channel.is_some_and(|s| !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit())) {
            out.push((dir.join(name), read_temp_input(&e.path())));
        }
    }
    if out.is_empty() {
        out.push((
            dir.to_path_buf(),
            Err(io::Error::new(
                io::ErrorKind::NotFound,
                format!("no temp*_input in {}", dir.display()),
            )),
        ));
    }
    out
}

/// temp*_input（毫摄氏度，可为负）→ 整数摄氏度（四舍五入），范围外拒绝。
pub fn millideg_to_celsius(milli: i64) -> io::Result<u32> {
    if !(0..=120_000).contains(&milli) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("{milli} m°C out of range 0..120000"),
        ));
    }
    Ok(((milli + 500) / 1000) as u32)
}

fn read_temp_input(path: &Path) -> io::Result<u32> {
    let s = fs::read_to_string(path)?;
    let milli: i64 = s
        .trim()
        .parse()
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    millideg_to_celsius(milli)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sensor_dir(label: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("rvft-{label}-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        fs::write(dir.join("name"), "spd5118\n").unwrap();
        dir
    }

    #[test]
    fn millideg_rounding() {
        assert_eq!(millideg_to_celsius(41250).unwrap(), 41);
        assert_eq!(millideg_to_celsius(43250).unwrap(), 43);
        assert_eq!(millideg_to_celsius(0).unwrap(), 0);
        assert_eq!(millideg_to_celsius(120_000).unwrap(), 120);
        // 实机 raw 对照：704 -> 44.0°C；sysfs 同数量级
        assert_eq!(millideg_to_celsius(44_000).unwrap(), 44);
    }

    #[test]
    fn out_of_range_rejected() {
        assert!(millideg_to_celsius(-1).is_err());
        assert!(millideg_to_celsius(-50).is_err()); // 未实现传感器的常见值
        assert!(millideg_to_celsius(120_001).is_err());
        assert!(millideg_to_celsius(i64::MIN).is_err());
    }
    #[test]
    fn read_hwmon_temps_empty_dir_reports_error() {
        let dir = sensor_dir("empty");
        let res = read_hwmon_temps(&dir);
        assert_eq!(res.len(), 1);
        assert!(res[0].1.is_err());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn read_hwmon_temps_reads_temp_input() {
        let dir = sensor_dir("temp");
        fs::write(dir.join("temp1_input"), "43250\n").unwrap();
        fs::write(dir.join("temp1_max"), "80000\n").unwrap();
        let res = read_hwmon_temps(&dir);
        assert_eq!(res.len(), 1);
        assert_eq!(res[0].1.as_ref().unwrap(), &43);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn reused_hwmon_number_rejects_other_sensor() {
        let dir = sensor_dir("reused");
        assert!(is_sensor(&dir).unwrap());
        fs::write(dir.join("name"), "other\n").unwrap();
        fs::write(dir.join("temp1_input"), "49000\n").unwrap();
        let res = read_hwmon_temps(&dir);
        assert_eq!(res.len(), 1);
        assert_eq!(
            res[0].1.as_ref().unwrap_err().kind(),
            io::ErrorKind::InvalidData
        );
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn invalid_hwmon_path_preserves_error_kind() {
        let dir = sensor_dir("invalid");
        let res = read_hwmon_temps(&dir.join("name"));
        assert_eq!(
            res[0].1.as_ref().unwrap_err().kind(),
            io::ErrorKind::NotADirectory
        );
        fs::remove_dir_all(dir).unwrap();
    }
}
