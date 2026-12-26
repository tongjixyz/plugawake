import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

let appVersion = "1.0.0"

// MARK: - Logger (with 1 MiB self-rotation)

final class Logger {
    static let shared = Logger()

    private var logFilePath: String? = nil
    private let maxBytes: UInt64 = 1_048_576 // 1 MiB
    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone.current
        return f
    }()

    func configure(filePath: String?) {
        lock.lock()
        defer { lock.unlock() }
        logFilePath = filePath
    }

    func info(_ message: String) {
        lock.lock()
        defer { lock.unlock() }

        let line = "[\(formatter.string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        guard let path = logFilePath else {
            FileHandle.standardOutput.write(data)
            return
        }

        rotateIfNeeded(path: path)
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else {
            FileHandle.standardError.write(data)
            return
        }
        defer { close(fd) }
        data.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                _ = write(fd, base, ptr.count)
            }
        }
    }

    private func rotateIfNeeded(path: String) {
        var st = stat()
        guard stat(path, &st) == 0, st.st_size >= off_t(maxBytes) else {
            return
        }
        _ = rename(path, "\(path).1")
    }
}

func log(_ message: String) {
    Logger.shared.info(message)
}

// MARK: - Hardware Power & Lid State

struct PowerSnapshot {
    let onAC: Bool
    let adapterWatts: Int?
    let batteryPercent: Int?
    let isCharging: Bool
    let lidClosed: Bool
    let kernelSleepDisabled: Bool

    /// True if battery is critically low (<= 3%) and still discharging despite an attached cable
    /// (e.g., an underpowered 2.5W USB port under heavy CPU load). Allows emergency hibernation.
    var isCriticalBatteryDischarging: Bool {
        if let pct = batteryPercent, pct <= 3, !isCharging {
            return true
        }
        return false
    }

    var shouldStayAwake: Bool {
        return onAC && !isCriticalBatteryDischarging
    }
}

func readPowerSnapshot() -> PowerSnapshot {
    var providingAC = false
    var batteryPercent: Int? = nil
    var isCharging = false

    if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
        if let type = IOPSGetProvidingPowerSourceType(blob)?.takeRetainedValue() as String?,
           type == kIOPMACPowerKey {
            providingAC = true
        }
        if let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                if let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] {
                    if let cap = desc[kIOPSCurrentCapacityKey as String] as? Int {
                        batteryPercent = cap
                    }
                    if let charging = desc[kIOPSIsChargingKey as String] as? Bool {
                        isCharging = charging
                    } else if let chargingNum = desc[kIOPSIsChargingKey as String] as? Int {
                        isCharging = (chargingNum != 0)
                    }
                }
            }
        }
    }

    var adapterAttached = false
    var adapterWatts: Int? = nil
    if let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
        let watts = details["Watts"] as? Int ?? 0
        let voltage = details["AdapterVoltage"] as? Int ?? 0
        if watts > 0 || voltage > 0 {
            adapterAttached = true
            if watts > 0 {
                adapterWatts = watts
            }
        }
    }

    var lidClosed = false
    var sleepDisabled = false
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    if service != 0 {
        defer { IOObjectRelease(service) }
        if let lidProp = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() {
            lidClosed = (lidProp as? Bool) ?? false
        }
        if let sdProp = IORegistryEntryCreateCFProperty(
            service,
            "SleepDisabled" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() {
            if let b = sdProp as? Bool {
                sleepDisabled = b
            } else if let n = sdProp as? Int {
                sleepDisabled = (n != 0)
            }
        }
    }

    return PowerSnapshot(
        onAC: providingAC || adapterAttached,
        adapterWatts: adapterWatts,
        batteryPercent: batteryPercent,
        isCharging: isCharging,
        lidClosed: lidClosed,
        kernelSleepDisabled: sleepDisabled
    )
}

// MARK: - Safe Subprocess Runner

private let safeEnvironment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

@discardableResult
func runSync(_ launchPath: String, _ arguments: [String]) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: launchPath)
    task.arguments = arguments
    task.environment = safeEnvironment
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    do {
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    } catch {
        log("Failed to execute \(launchPath) \(arguments.joined(separator: " ")): \(error)")
        return -1
    }
}

func runBackground(_ launchPath: String, _ arguments: [String]) {
    DispatchQueue.global(qos: .userInitiated).async {
        _ = runSync(launchPath, arguments)
    }
}

// MARK: - Power Controller

final class PowerController {
    private var sleepDisabled: Bool? = nil
    private var needsWakeSync: Bool = false
    private var preventSleepAssertionID: IOPMAssertionID = 0
    private var userActivityAssertionID: IOPMAssertionID = 0
    private var batteryDebounceTimer: Timer? = nil
    private var wakeRecheckTimers: [Timer] = []
    private var rootPort: io_connect_t = 0
    private var notifierObject: io_object_t = 0
    private var notifyPortRef: IONotificationPortRef? = nil
    private var signalSources: [DispatchSourceSignal] = []

    private let batteryDebounceSeconds: TimeInterval

    init(batteryDebounceSeconds: TimeInterval) {
        self.batteryDebounceSeconds = batteryDebounceSeconds
    }

    func start() {
        let snap = readPowerSnapshot()
        log("Starting ac-keepawake v\(appVersion) (onAC=\(snap.onAC), watts=\(snap.adapterWatts.map(String.init) ?? "n/a"), battery=\(snap.batteryPercent.map { "\($0)%" } ?? "n/a"), lidClosed=\(snap.lidClosed), debounce=\(batteryDebounceSeconds)s)")
        if snap.shouldStayAwake {
            enableACKeepAwake(promoteWake: false, forceSync: true, reason: "startup")
        } else {
            releasePreventSleepAssertion()
            setSleepDisabled(false, forceSync: true, reason: "startup")
        }

        registerPowerSourceNotifications()
        registerSystemPowerNotifications()
        registerSignalHandlers()
    }

    // MARK: - IOKit Assertions & pmset

    private func acquirePreventSleepAssertion() {
        guard preventSleepAssertionID == 0 else { return }
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "ac-keepawake: stay awake on AC power" as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            preventSleepAssertionID = id
            log("Acquired PreventSystemSleep assertion (id=\(id))")
        } else {
            log("Failed to acquire PreventSystemSleep assertion: \(result)")
        }
    }

    private func releasePreventSleepAssertion() {
        guard preventSleepAssertionID != 0 else { return }
        let id = preventSleepAssertionID
        preventSleepAssertionID = 0
        let result = IOPMAssertionRelease(id)
        if result == kIOReturnSuccess {
            log("Released PreventSystemSleep assertion (id=\(id))")
        } else {
            log("Failed to release PreventSystemSleep assertion (id=\(id)): \(result)")
        }
    }

    private func declareUserActivity(reason: String) {
        let result = IOPMAssertionDeclareUserActivity(
            "ac-keepawake: wake on AC power" as CFString,
            kIOPMUserActiveLocal,
            &userActivityAssertionID
        )
        if result == kIOReturnSuccess {
            log("Declared user activity to promote FullWake (id=\(userActivityAssertionID), reason=\(reason))")
        } else {
            log("IOPMAssertionDeclareUserActivity failed (\(result)), falling back to caffeinate -u")
            runBackground("/usr/bin/caffeinate", ["-u", "-t", "5"])
        }
    }

    @discardableResult
    private func setSleepDisabled(_ disable: Bool, forceSync: Bool = false, reason: String) -> Bool {
        if !forceSync && sleepDisabled == disable {
            return true
        }
        let value = disable ? "1" : "0"
        let status = runSync("/usr/bin/pmset", ["-a", "disablesleep", value])
        if status == 0 {
            sleepDisabled = disable
            log("pmset -a disablesleep \(value) succeeded (reason=\(reason))")
            return true
        } else {
            log("pmset -a disablesleep \(value) failed with exit code \(status) (reason=\(reason))")
            return false
        }
    }

    private func cancelWakeRecheckTimers() {
        for timer in wakeRecheckTimers {
            timer.invalidate()
        }
        wakeRecheckTimers.removeAll()
    }

    // MARK: - State Transitions

    func enableACKeepAwake(promoteWake: Bool, forceSync: Bool = false, reason: String) {
        batteryDebounceTimer?.invalidate()
        batteryDebounceTimer = nil
        cancelWakeRecheckTimers()

        let shouldSync = forceSync || needsWakeSync
        needsWakeSync = false

        let wasDisabled = (sleepDisabled == true)
        acquirePreventSleepAssertion()
        setSleepDisabled(true, forceSync: shouldSync, reason: reason)

        if promoteWake || shouldSync || !wasDisabled {
            declareUserActivity(reason: reason)
        }
    }

    func scheduleBatterySleepRestore(reason: String, allowImmediateLidSleep: Bool) {
        if sleepDisabled == false && preventSleepAssertionID == 0 && batteryDebounceTimer == nil {
            return
        }
        batteryDebounceTimer?.invalidate()
        log("Battery/low-power state detected (reason=\(reason)); waiting \(batteryDebounceSeconds)s debounce...")
        batteryDebounceTimer = Timer.scheduledTimer(withTimeInterval: batteryDebounceSeconds, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.batteryDebounceTimer = nil
            let snap = readPowerSnapshot()
            if snap.shouldStayAwake {
                log("Debounce cancelled: AC power active")
                self.enableACKeepAwake(promoteWake: false, reason: "debounce-ac-restored")
                return
            }
            self.releasePreventSleepAssertion()
            let ok = self.setSleepDisabled(false, forceSync: true, reason: "battery-confirmed")
            if ok && allowImmediateLidSleep && snap.lidClosed {
                log("On battery with lid closed; triggering pmset sleepnow")
                runBackground("/usr/bin/pmset", ["sleepnow"])
            }
        }
    }

    func handlePowerSourceChange(reason: String) {
        let snap = readPowerSnapshot()
        if snap.shouldStayAwake {
            // Only runs pmset + wake promotion on battery/unknown -> AC transitions,
            // ignoring routine 1% battery-level updates while already on AC.
            enableACKeepAwake(promoteWake: false, reason: reason)
        } else if snap.onAC && snap.isCriticalBatteryDischarging {
            scheduleBatterySleepRestore(reason: "critical-battery-\(snap.batteryPercent ?? 0)pct", allowImmediateLidSleep: true)
        } else {
            scheduleBatterySleepRestore(reason: reason, allowImmediateLidSleep: true)
        }
    }

    // MARK: - IOKit Notifications

    private func registerPowerSourceNotifications() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { ctx in
            guard let ctx = ctx else { return }
            let controller = Unmanaged<PowerController>.fromOpaque(ctx).takeUnretainedValue()
            controller.handlePowerSourceChange(reason: "power-source-change")
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            log("Registered IOPSNotificationCreateRunLoopSource")
        } else {
            log("ERROR: Failed to create power source notification run loop source")
        }
    }

    private func registerSystemPowerNotifications() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceInterestCallback = { refcon, _, messageType, messageArgument in
            guard let refcon = refcon else { return }
            let controller = Unmanaged<PowerController>.fromOpaque(refcon).takeUnretainedValue()
            controller.handleSystemPowerMessage(messageType: messageType, messageArgument: messageArgument)
        }
        rootPort = IORegisterForSystemPower(context, &notifyPortRef, callback, &notifierObject)
        if rootPort != 0, let notifyPort = notifyPortRef {
            CFRunLoopAddSource(
                CFRunLoopGetMain(),
                IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(),
                .defaultMode
            )
            log("Registered IORegisterForSystemPower")
        } else {
            log("ERROR: Failed to register for system power notifications")
        }
    }

    private func handleSystemPowerMessage(messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
        let notificationID = Int(bitPattern: messageArgument)
        let kCanSystemSleep: UInt32     = 0xE0000270
        let kSystemWillSleep: UInt32    = 0xE0000280
        let kSystemWillPowerOn: UInt32  = 0xE0000320
        let kSystemHasPoweredOn: UInt32 = 0xE0000300

        switch messageType {
        case kCanSystemSleep:
            let snap = readPowerSnapshot()
            if snap.shouldStayAwake {
                log("Intercepted kIOMessageCanSystemSleep while on AC; cancelling sleep")
                enableACKeepAwake(promoteWake: false, reason: "cancel-sleep-on-ac")
                IOCancelPowerChange(rootPort, notificationID)
            } else {
                IOAllowPowerChange(rootPort, notificationID)
            }
        case kSystemWillSleep:
            needsWakeSync = true
            cancelWakeRecheckTimers()
            IOAllowPowerChange(rootPort, notificationID)
        case kSystemWillPowerOn:
            let snap = readPowerSnapshot()
            log("System wake event: will-power-on (onAC=\(snap.onAC), lidClosed=\(snap.lidClosed))")
            if snap.shouldStayAwake {
                // Block early re-sleep immediately; defer declareUserActivity until HasPoweredOn
                // so display/network drivers and WindowServer are ready.
                batteryDebounceTimer?.invalidate()
                batteryDebounceTimer = nil
                acquirePreventSleepAssertion()
                if setSleepDisabled(true, forceSync: true, reason: "will-power-on") {
                    needsWakeSync = false
                }
            }
        case kSystemHasPoweredOn:
            let snap = readPowerSnapshot()
            log("System wake event: has-powered-on (onAC=\(snap.onAC), lidClosed=\(snap.lidClosed))")
            if snap.shouldStayAwake {
                enableACKeepAwake(promoteWake: true, forceSync: needsWakeSync, reason: "has-powered-on")
            } else {
                // Re-check after wake in case USB-PD / dock negotiation takes a few seconds
                cancelWakeRecheckTimers()
                for delay in [1.0, 3.0, 6.0] {
                    let timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                        guard let self = self else { return }
                        let recheck = readPowerSnapshot()
                        if recheck.shouldStayAwake, (self.sleepDisabled != true || self.needsWakeSync) {
                            self.enableACKeepAwake(promoteWake: true, forceSync: true, reason: "has-powered-on-recheck-\(Int(delay))s")
                        }
                    }
                    wakeRecheckTimers.append(timer)
                }
            }
        default:
            break
        }
    }

    // MARK: - Graceful Shutdown

    private func registerSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let shutdown: () -> Void = { [weak self] in
            log("Received termination signal; restoring disablesleep 0 and exiting")
            self?.batteryDebounceTimer?.invalidate()
            self?.cancelWakeRecheckTimers()
            self?.releasePreventSleepAssertion()
            _ = runSync("/usr/bin/pmset", ["-a", "disablesleep", "0"])
            exit(0)
        }

        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termSource.setEventHandler(handler: shutdown)
        termSource.resume()

        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intSource.setEventHandler(handler: shutdown)
        intSource.resume()

        signalSources.append(contentsOf: [termSource, intSource])
    }
}

// MARK: - CLI Argument Parsing

func printHelp() {
    print("""
    ac-keepawake v\(appVersion)
    Keep MacBooks awake (and auto-wake from clamshell sleep) on AC power, while sleeping normally on battery.

    USAGE:
      ac-keepawake [OPTIONS]

    OPTIONS:
      --status, --check      Print current power, lid, and SleepDisabled status and exit
      --debounce <seconds>   Debounce delay before restoring battery sleep (default: 5.0, range: 0..300)
      --log <path>           Append logs to file with 1 MiB auto-rotation (defaults to stdout)
      --version, -v          Print version and exit
      --help, -h             Show this help message and exit
    """)
}

func printStatus() {
    let snap = readPowerSnapshot()
    let wattsText = snap.adapterWatts.map { "\($0)W" } ?? "none"
    let battText = snap.batteryPercent.map { "\($0)%" } ?? "n/a"
    print("onAC=\(snap.onAC) adapter=\(wattsText) battery=\(battText) charging=\(snap.isCharging) lidClosed=\(snap.lidClosed) sleepDisabled=\(snap.kernelSleepDisabled)")
}

var debounceSeconds: TimeInterval = 5.0
var logPath: String? = nil

var idx = 1
let args = CommandLine.arguments
while idx < args.count {
    let arg = args[idx]
    switch arg {
    case "--help", "-h":
        printHelp()
        exit(0)
    case "--version", "-v":
        print("ac-keepawake v\(appVersion)")
        exit(0)
    case "--status", "--check":
        printStatus()
        exit(0)
    case "--debounce":
        guard idx + 1 < args.count, let val = Double(args[idx + 1]), val >= 0, val <= 300 else {
            FileHandle.standardError.write(Data("Error: --debounce requires a number between 0 and 300.\n".utf8))
            exit(2)
        }
        debounceSeconds = val
        idx += 1
    case "--log":
        guard idx + 1 < args.count, !args[idx + 1].isEmpty else {
            FileHandle.standardError.write(Data("Error: --log requires a file path.\n".utf8))
            exit(2)
        }
        logPath = args[idx + 1]
        idx += 1
    default:
        FileHandle.standardError.write(Data("Unknown argument: \(arg). Use --help for usage.\n".utf8))
        exit(2)
    }
    idx += 1
}

Logger.shared.configure(filePath: logPath)
let controller = PowerController(batteryDebounceSeconds: debounceSeconds)
controller.start()
CFRunLoopRun()
