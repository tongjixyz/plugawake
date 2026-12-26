<p align="left">
  <img src="./Assets/icon.png" width="72" height="72" alt="plugawake" />
</p>

# plugawake

**English** | [简体中文](./README.zh-CN.md)

A lightweight macOS `LaunchDaemon` written in Swift and IOKit. Keeps your MacBook awake while connected to AC power (including with the lid closed) and lets it sleep normally on battery.

## Features

- **Stay awake on AC power:** Enables `disablesleep 1` and holds a `PreventSystemSleep` assertion whenever an AC adapter or USB-C PD display is connected. Plugging in power while already asleep with the lid closed promotes the Mac to `FullWake` so Wi-Fi, VPNs, and remote access stay available.
- **Sleep normally on battery:** Waits 5 seconds after unplugging (to filter brief USB-PD renegotiation drops), restores `disablesleep 0`, and runs `pmset sleepnow` if the lid is closed.
- **Event-driven:** Uses `IOKit` callbacks (`IOPSNotification` and `IORegisterForSystemPower`) without polling. Works with 80% battery charge limits and external displays, with 1 MiB log rotation.
- **Least privilege:** Runs under a dedicated hidden non-login user (`_plugawake`) instead of `root`, with `/private/etc/sudoers.d/plugawake` restricted to `pmset -a disablesleep 0`, `pmset -a disablesleep 1`, and `pmset sleepnow`.
- **Optional auto-update:** Can be enabled during setup to check GitHub Releases on startup (SHA-256 verified, in-place restart). When disabled, `plugawake.app` stays owned by `root` (read-only to the daemon).

## Requirements

- macOS 12.0 or later (Apple Silicon & Intel; uses prebuilt Universal binaries from GitHub Releases, no Xcode Command Line Tools needed)

## Install & Manage

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/plugawake/main/plugawake.sh | sudo bash
```

Use the same command to install, update, change the auto-update setting, or uninstall:

- **Not installed:** Downloads the prebuilt Universal binary, asks whether to enable startup auto-update, and registers the `LaunchDaemon` (starts at boot, no menu bar or Dock icon).
- **Already installed:** Shows the current version and auto-update state, allowing you to update/reconfigure or uninstall cleanly (removes all files, the `_plugawake` account, and restores `pmset -a disablesleep 0`).

Falls back to a terminal menu automatically in headless/SSH sessions.

## Status & Logs

```bash
/usr/local/libexec/plugawake --status
tail -f /var/log/plugawake/plugawake.log
```

## Notes

- Only system sleep is prevented while on AC power. Display sleep, screen savers, and lock-screen timers follow your macOS settings; battery sleep works normally once unplugged.
- While `SleepDisabled=1` is active on AC power, ** → Sleep** will not put the Mac to sleep. Use **Lock Screen (`⌃⌘Q`)** to turn off the display, or unplug power to sleep.
- Avoid running other tools that modify `disablesleep` (such as Amphetamine Closed-Display Mode or NoSleep) at the same time.
- With FileVault enabled, macOS requires a local disk unlock after a cold boot or reboot before any `LaunchDaemon` can start.

## License

[MIT](./LICENSE)
