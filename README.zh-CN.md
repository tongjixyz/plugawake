<p align="left">
  <img src="./Assets/icon.png" width="72" height="72" alt="plugawake" />
</p>

# plugawake

[English](./README.md) | **简体中文**

一个轻量级的 macOS 后台守护进程（`LaunchDaemon`），使用 `Swift` 和 `IOKit` 编写。接通电源时阻止合盖与系统休眠，拔掉电源切回电池后恢复正常休眠。

## 功能

- **插电保持唤醒：** 接通电源（电源适配器或支持供电的 Type-C 显示器）后，开启 `disablesleep 1` 并持有 `PreventSystemSleep` 断言。即使在已合盖休眠状态下插电，也会自动唤醒至 `FullWake`，保持网络和远程服务在线。
- **拔电正常休眠：** 拔掉电源后等待 5 秒防抖（避免 USB-PD 握手瞬断误触发），随后恢复 `disablesleep 0`；若此时处于合盖状态，则执行 `pmset sleepnow` 立即休眠。
- **事件驱动：** 基于 `IOKit` 的电源与系统休眠回调（`IOPSNotification`、`IORegisterForSystemPower`），无需定时轮询；兼容电池 80% 充电上限与外接显示器，日志文件满 `1 MiB` 自动轮转。
- **最小权限运行：** 守护进程以隐藏的无登录系统账号 `_plugawake` 运行，仅通过 `/private/etc/sudoers.d/plugawake` 放行 `pmset -a disablesleep 0`、`pmset -a disablesleep 1` 和 `pmset sleepnow` 三条命令。
- **自动更新（可选）：** 安装时可选择是否在每次启动时检查 GitHub Releases 预编译通用包（SHA-256 校验后原地重启更新）。关闭自动更新时，`plugawake.app` 对守护进程只读。

## 系统要求

- macOS 12.0 及以上（支持 Apple Silicon 与 Intel，使用 GitHub Releases 预编译通用包，无需安装 Xcode Command Line Tools）

## 安装与管理

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/plugawake/main/plugawake.sh | sudo bash
```

同一条命令用于安装、更新、修改自动更新设置和卸载：

- **未安装时：** 下载预编译包并询问是否开启启动自动更新，随后安装为系统级 `LaunchDaemon` 并开机自启（不在菜单栏或程序坞显示图标）。
- **已安装时：** 自动读取当前版本和配置，可选择更新/修改自动更新开关，或卸载（停止服务、删除相关文件与 `_plugawake` 账号，并恢复 `pmset -a disablesleep 0`）。

无图形界面的 SSH 环境会自动切换为终端菜单。

## 状态与日志

```bash
/usr/local/libexec/plugawake --status
tail -f /var/log/plugawake/plugawake.log
```

## 说明

- 插电时仅阻止整机系统休眠，不影响系统自带的息屏、屏保和锁屏设置；拔电后恢复默认电池休眠规则。
- 插电期间（`SleepDisabled=1`），菜单栏的 ** → 睡眠** 会失效。需要锁屏熄屏请使用 `⌃⌘Q`，需要休眠请拔掉电源。
- 不要与其他会修改 `disablesleep` 的工具（如 Amphetamine 合盖模式、NoSleep）同时使用，以免状态互相覆盖。
- 开启 FileVault 后，冷开机或重启需要先在本机解锁磁盘，后台服务才会启动（日常锁屏和休眠不受影响）。

## 协议

[MIT](./LICENSE)
