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
- **云端预编译通用包与可选自动更新：** 由 GitHub Actions 自动构建 `arm64 + x86_64` Universal 预编译包，**无需安装 Xcode Command Line Tools，也无需本机编译**，约 1–2 秒极速完成安装。开启自动更新后，每次启动异步校验 GitHub Releases SHA-256 并原地无缝升级（断网不阻塞启动）。
- **最小权限运行：** 守护进程以独立的隐藏无登录系统账号 `_plugawake`（`/usr/bin/false`、`/var/empty`）运行而非 `root`，无法读取 `root` 或个人用户文件；通过 `/private/etc/sudoers.d/plugawake` 仅精确放行 3 条 `pmset` 命令（`disablesleep 0`、`disablesleep 1`、`sleepnow`，无通配符）。关闭自动更新时 `plugawake.app` 归属 `root`（对守护进程只读）。
- **开机自启与后台图标：** 作为系统级 `LaunchDaemon` 开机自动启动（不在菜单栏或程序坞驻留图标），封装为无界面 `plugawake.app` Bundle 并内嵌自定义 macOS 图标，供安装弹窗及「系统设置 → 通用 → 登录项与扩展」识别。

## 环境要求

- macOS 12.0+（Apple Silicon 及 Intel，无需安装 Xcode Command Line Tools）

## 使用方法

### 安装 / 更改自动更新 / 彻底卸载（一条命令搞定）

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/plugawake/main/plugawake.sh | sudo bash
```

- **首次运行（未安装）：** 弹出 macOS 原生窗口（SSH 环境下自动降级为终端菜单），可直接安装并选择是否开启「每次启动自动更新」。
- **再次运行（已安装）：** 自动识别当前版本与自动更新状态，可一键选择 **「更新 / 更改自动更新」** 或 **「彻底卸载」**（卸载会清理 `_plugawake` 系统账号、sudoers 规则、App Bundle、plist、日志，并恢复 `pmset -a disablesleep 0` 且自动校验零残留）。

### 查看状态与日志

```bash
/usr/local/libexec/plugawake --status
tail -f /var/log/plugawake/plugawake.log
```

## 注意事项

- **与系统息屏/锁屏/休眠设置的关系：** 插电期间仅阻止**整机系统休眠**，不影响系统自带的**自动关闭显示器（息屏）、屏保与锁屏密码计时**；拔电切回电池后自动恢复 `disablesleep 0`，所有电池休眠/息屏规则均按系统原设置生效。
- 插电期间（`SleepDisabled=1`）系统菜单 ** → 睡眠** 不会休眠；离开请用 `⌃⌘Q` 锁屏熄屏，或拔电休眠。
- 请避免与其他会修改 `disablesleep` 的合盖防休眠工具（如 Amphetamine 合盖模式、NoSleep）同时开启，以免互相覆盖状态。
- 开启 FileVault 时若经历**冷关机/重启**，需本机解锁磁盘一次后后台服务才会启动（日常休眠与锁屏不受影响）。

## 开源协议

[MIT](./LICENSE)
