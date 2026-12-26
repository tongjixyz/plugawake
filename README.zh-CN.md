# ac-keepawake

[English](./README.md) | **简体中文**

基于 `Swift` + `IOKit` 的轻量级 macOS 系统守护进程（`LaunchDaemon`）：**不插电合盖正常休眠省电；接通电源后不休眠，已合盖休眠的也会在插电瞬间自动唤醒并保持网络在线**。

## 核心逻辑

- **接通电源（AC / Type-C 供电显示器）：** 开启 `disablesleep 1` + `PreventSystemSleep` 拦截合盖休眠。即使在合盖休眠状态下插上电源，也会自动转为完全唤醒（`FullWake`），保证 Wi-Fi、Tailscale/VPN 与远程服务持续在线。
- **使用电池：** 正常休眠省电。合盖状态下拔掉电源，经过 **5 秒防抖**（过滤 USB-PD 握手抖动）后自动恢复 `disablesleep 0` 并触发 `pmset sleepnow` 立即休眠，直接装包不发热。
- **零轮询（`~0%` CPU）：** 纯 `IOKit` 事件回调驱动，兼容 80% 充电上限与外接显示器，日志满 `1 MiB` 自动轮转。

## 环境要求

- macOS 12.0+（Apple Silicon 及 Intel）
- Xcode Command Line Tools（`xcode-select --install`）

## 使用方法

### 安装

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/ac-keepawake/main/install.sh | sudo bash
```

*（可选自定义拔电防抖秒数：`curl -fsSL https://raw.githubusercontent.com/tongjixyz/ac-keepawake/main/install.sh | sudo env DEBOUNCE_SECONDS=8 bash`）*

### 查看状态与日志

```bash
/usr/local/libexec/ac-keepawake --status
tail -f /var/log/ac-keepawake.log
```

### 彻底卸载（无残留）

停止并注销守护进程，清理可执行文件、plist、日志及空目录，恢复系统默认 `pmset -a disablesleep 0` 并自动校验无残留：

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/ac-keepawake/main/uninstall.sh | sudo bash
```

## 注意事项

- 插电期间（`SleepDisabled=1`）系统菜单 ** → 睡眠** 不会休眠；离开请用 `⌃⌘Q` 锁屏熄屏，或拔电休眠。
- 开启 FileVault 时若经历**冷关机/重启**，需本机解锁磁盘一次后后台服务才会启动（日常休眠与锁屏不受影响）。

## 开源协议

[MIT](./LICENSE)
