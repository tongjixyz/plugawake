# ac-keepawake

**English** | [简体中文](./README.zh-CN.md)

Lightweight macOS `LaunchDaemon` (`Swift` + `IOKit`) that keeps your MacBook **awake on AC power**—even with the lid closed and no monitor attached, or when plugged in **while already asleep**—while sleeping normally on battery.

## What It Does

- **On AC Power:** Prevents clamshell & system sleep (`disablesleep 1` + `PreventSystemSleep`). Plugging AC or a USB-C PD monitor into a closed, sleeping MacBook automatically wakes it into `FullWake` so Wi-Fi, VPNs (Tailscale / WireGuard), and remote tools stay online.
- **On Battery:** Sleeps normally to save battery. Unplugging power while the lid is closed waits for a **5s debounce** (filtering brief USB-PD negotiation blips), restores `disablesleep 0`, and runs `pmset sleepnow` so it is safe to put straight into a bag.
- **Zero Polling (`~0%` CPU):** Pure `IOKit` event callbacks (`IOPSNotification` + `IORegisterForSystemPower`), compatible with 80% charge-limit holds, external displays, and built-in 1 MiB log rotation.

## Requirements

- macOS 12.0+ (Apple Silicon & Intel)
- Xcode Command Line Tools (`xcode-select --install`)

## Usage

### Install

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/ac-keepawake/main/install.sh | sudo bash
```

*(Optional custom unplug debounce: `curl -fsSL https://raw.githubusercontent.com/tongjixyz/ac-keepawake/main/install.sh | sudo env DEBOUNCE_SECONDS=8 bash`)*

### Check Status & Logs

```bash
/usr/local/libexec/ac-keepawake --status
tail -f /var/log/ac-keepawake.log
```

### Uninstall (Clean Removal)

Stops the daemon, removes the binary, plist, logs, and empty directories, and restores `pmset -a disablesleep 0`:

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/ac-keepawake/main/uninstall.sh | sudo bash
```

## Notes

- While on AC (`SleepDisabled=1`), ** → Sleep** is disabled; use **Lock Screen (`⌃⌘Q`)** to turn off displays, or unplug AC to sleep.
- After a **cold shutdown/reboot** with FileVault enabled, macOS requires one local disk unlock before any `LaunchDaemon` starts (normal sleep/lock is unaffected).

## License

[MIT](./LICENSE)
