<p align="left">
  <img src="./Assets/icon.png" width="72" height="72" alt="plugawake 图标" />
</p>

# plugawake

[English](./README.md) | **简体中文**

基于 `Swift` + `IOKit` 的轻量级 macOS 系统守护进程（`LaunchDaemon`）：**不插电合盖正常休眠省电；接通电源后不休眠，已合盖休眠的也会在插电瞬间自动唤醒并保持网络在线**。

## 核心逻辑

- **接通电源（AC / Type-C 供电显示器）：** 开启 `disablesleep 1` + `PreventSystemSleep` 拦截合盖休眠。即使在合盖休眠状态下插上电源，也会自动转为完全唤醒（`FullWake`），保证 Wi-Fi、Tailscale/VPN 与远程服务持续在线。
- **使用电池：** 正常休眠省电。合盖状态下拔掉电源，经过 **5 秒防抖**（过滤 USB-PD 握手抖动）后自动恢复 `disablesleep 0` 并触发 `pmset sleepnow` 立即休眠，直接装包不发热。
- **零轮询（`~0%` CPU）：** 纯 `IOKit` 事件回调驱动，兼容 80% 充电上限与外接显示器，日志满 `1 MiB` 自动轮转。
- **可选启动自动更新：** 首次安装时弹出 macOS 原生对话框询问是否开启；选择「是」后，每次启动守护进程都会异步检查 GitHub 源码 SHA-256 变更，自动编译校验并原地无缝重启（断网不阻塞启动）。
- **最小权限运行：** 守护进程以独立的隐藏无登录系统账号 `_plugawake`（`/usr/bin/false`、`/var/empty`）运行而非 `root`，无法读取 `root` 或个人用户文件；通过 `/private/etc/sudoers.d/plugawake` 仅精确放行 3 条 `pmset` 命令（`disablesleep 0`、`disablesleep 1`、`sleepnow`，无通配符）。关闭自动更新时 `plugawake.app` 归属 `root`（对守护进程只读）。
- **开机自启与后台图标：** 作为系统级 `LaunchDaemon` 开机自动启动（不在菜单栏或程序坞驻留图标），封装为无界面 `plugawake.app` Bundle 并内嵌自定义 macOS 图标，供安装弹窗及「系统设置 → 通用 → 登录项与扩展」识别。

## 环境要求

- macOS 12.0+（Apple Silicon 及 Intel）
- Xcode Command Line Tools（`xcode-select --install`）

## 使用方法

### 安装

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/plugawake/main/install.sh | sudo bash
```

首次安装时会弹出 macOS 原生窗口询问是否开启「每次启动自动更新」（无图形界面的 SSH 环境会自动降级为终端提问），选择会保存在 `/Library/Application Support/plugawake/config`，后续重装不再重复弹窗。如需重新修改自动更新开关，可运行：

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/plugawake/main/install.sh | sudo bash -s -- --prompt-auto-update
```

### 查看状态与日志

```bash
/usr/local/libexec/plugawake --status
tail -f /var/log/plugawake/plugawake.log
```

### 彻底卸载（无残留）

停止并注销守护进程，清理应用 Bundle、软链接、sudoers 规则、`_plugawake` 系统账号、plist、日志及空目录，恢复系统默认 `pmset -a disablesleep 0` 并自动校验无残留：

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/plugawake/main/uninstall.sh | sudo bash
```

## 注意事项

- **与系统息屏/锁屏/休眠设置的关系：** 插电期间仅阻止**整机系统休眠**，不影响系统自带的**自动关闭显示器（息屏）、屏保与锁屏密码计时**；拔电切回电池后自动恢复 `disablesleep 0`，所有电池休眠/息屏规则均按系统原设置生效。
- 插电期间（`SleepDisabled=1`）系统菜单 ** → 睡眠** 不会休眠；离开请用 `⌃⌘Q` 锁屏熄屏，或拔电休眠。
- 请避免与其他会修改 `disablesleep` 的合盖防休眠工具（如 Amphetamine 合盖模式、NoSleep）同时开启，以免互相覆盖状态。
- 开启 FileVault 时若经历**冷关机/重启**，需本机解锁磁盘一次后后台服务才会启动（日常休眠与锁屏不受影响）。

## 开源协议

[MIT](./LICENSE)
