<p align="left">
  <img src="./Assets/icon.png" width="72" height="72" alt="plugawake icon" />
</p>

# plugawake

**English** | [简体中文](./README.zh-CN.md)

Lightweight macOS `LaunchDaemon` (`Swift` + `IOKit`) that keeps your MacBook **awake on AC power**—even with the lid closed and no monitor attached, or when plugged in **while already asleep**—while sleeping normally on battery.

## What It Does

- **On AC Power:** Prevents clamshell & system sleep (`disablesleep 1` + `PreventSystemSleep`). Plugging AC or a USB-C PD monitor into a closed, sleeping MacBook automatically wakes it into `FullWake` so Wi-Fi, VPNs (Tailscale / WireGuard), and remote tools stay online.
- **On Battery:** Sleeps normally to save battery. Unplugging power while the lid is closed waits for a **5s debounce** (filtering brief USB-PD negotiation blips), restores `disablesleep 0`, and runs `pmset sleepnow` so it is safe to put straight into a bag.
- **Zero Polling (`~0%` CPU):** Pure `IOKit` event callbacks (`IOPSNotification` + `IORegisterForSystemPower`), compatible with 80% charge-limit holds, external displays, and built-in 1 MiB log rotation.
- **Prebuilt Universal Binary & Optional Auto-Update:** Built automatically on GitHub Actions as a Universal (`arm64` + `x86_64`) macOS 12.0+ binary—fast ~1–2s install with **no Xcode Command Line Tools required**. If auto-update is enabled, checks GitHub Releases asynchronously on startup (SHA-256 verification + in-place restart).
- **Least-Privilege Runtime:** Runs as a dedicated hidden non-login service account (`_plugawake`, shell `/usr/bin/false`, home `/var/empty`) instead of `root`, with `/private/etc/sudoers.d/plugawake` strictly allowing only the 3 exact `pmset` commands needed (`disablesleep 0`, `disablesleep 1`, `sleepnow`). When auto-update is disabled, `plugawake.app` stays `root`-owned (read-only to the daemon).
- **Auto-Start & Clean Background Identity:** Runs automatically at boot as a system `LaunchDaemon` (no menu bar or Dock icon), wrapped in a headless `plugawake.app` bundle with a custom macOS icon for the setup dialog and **System Settings → General → Login Items & Extensions**.

## Requirements

- macOS 12.0+ (Apple Silicon & Intel)

## Usage

### Install / Configure Auto-Update / Uninstall (One Command)

```bash
curl -fsSL https://raw.githubusercontent.com/tongjixyz/plugawake/main/plugawake.sh | sudo bash
```

- **First run (not installed):** Opens a native macOS dialog (or terminal menu over SSH) to install `plugawake` and choose whether to enable automatic updates on startup.
- **Re-run anytime (already installed):** Automatically detects your current version & auto-update setting, letting you **update / toggle auto-update** or **cleanly uninstall** with zero residue (restores `pmset -a disablesleep 0` and removes the `_plugawake` account, sudoers rule, app bundle, plist, and logs).

### Check Status & Logs

```bash
/usr/local/libexec/plugawake --status
tail -f /var/log/plugawake/plugawake.log
```

## Notes

- **Display Sleep & Lock Screen:** `plugawake` only prevents **system sleep** (`PreventSystemSleep` + `disablesleep 1` on AC)—it does **not** prevent display sleep, screen savers, or lock-screen timers. On battery, all native macOS sleep timers work normally.
- While on AC (`SleepDisabled=1`), ** → Sleep** is disabled; use **Lock Screen (`⌃⌘Q`)** to turn off displays, or unplug AC to sleep.
- Avoid running another clamshell `disablesleep` utility (such as Amphetamine Closed-Display Mode or NoSleep) at the same time, as they can overwrite each other's `disablesleep` state.
- After a **cold shutdown/reboot** with FileVault enabled, macOS requires one local disk unlock before any `LaunchDaemon` starts (normal sleep/lock is unaffected).

## License

[MIT](./LICENSE)
