import Darwin
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

let appVersion = "2.0.0"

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
func runSync(_ launchPath: String, _ arguments: [String], environment: [String: String] = safeEnvironment) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: launchPath)
    task.arguments = arguments
    task.environment = environment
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

func runBackground(_ launchPath: String, _ arguments: [String], environment: [String: String] = safeEnvironment) {
    DispatchQueue.global(qos: .userInitiated).async {
        _ = runSync(launchPath, arguments, environment: environment)
    }
}

func runCapture(_ launchPath: String, _ arguments: [String], environment: [String: String] = safeEnvironment) -> (status: Int32, output: String) {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: launchPath)
    task.arguments = arguments
    task.environment = environment
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    do {
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        return (task.terminationStatus, text)
    } catch {
        log("Failed to execute \(launchPath) \(arguments.joined(separator: " ")): \(error)")
        return (-1, "")
    }
}

/// Runs strictly allowlisted pmset operations (directly when root, or via non-interactive sudo when unprivileged).
@discardableResult
func runPmsetSync(_ arguments: [String]) -> Int32 {
    if geteuid() == 0 {
        return runSync("/usr/bin/pmset", arguments)
    }
    return runSync("/usr/bin/sudo", ["-n", "/usr/bin/pmset"] + arguments)
}

func runPmsetBackground(_ arguments: [String]) {
    if geteuid() == 0 {
        runBackground("/usr/bin/pmset", arguments)
    } else {
        runBackground("/usr/bin/sudo", ["-n", "/usr/bin/pmset"] + arguments)
    }
}

// MARK: - Startup Auto-Updater

struct AutoUpdateConfig {
    let enabled: Bool
    let repo: String
    let ref: String
    let stateDir: String
}

final class AutoUpdater {
    private let config: AutoUpdateConfig
    private let prepareForExec: () -> Void

    init(config: AutoUpdateConfig, prepareForExec: @escaping () -> Void) {
        self.config = config
        self.prepareForExec = prepareForExec
    }

    func scheduleStartupCheck() {
        guard config.enabled else { return }
        if ProcessInfo.processInfo.environment["PLUGAWAKE_SKIP_UPDATE"] == "1" {
            log("Auto-update: skipped (just restarted after update)")
            return
        }
        // Delay briefly so networking/DNS is ready after boot without blocking power protection.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5.0) { [weak self] in
            self?.runCheck(attempt: 1)
        }
    }

    private func runCheck(attempt: Int) {
        let tempDir = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("plugawake.update.\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            log("Auto-update: failed to create temp directory: \(error)")
            return
        }

        var shouldCleanupTempDir = true
        defer {
            if shouldCleanupTempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        let stateURL = URL(fileURLWithPath: config.stateDir)
        let updateDirURL = stateURL.appendingPathComponent("update")
        let persistentCachePath = updateDirURL.appendingPathComponent("ModuleCache").path
        let fallbackCachePath = tempDir.appendingPathComponent("ModuleCache").path
        let moduleCachePath = (try? FileManager.default.createDirectory(atPath: persistentCachePath, withIntermediateDirectories: true)) != nil
            ? persistentCachePath
            : fallbackCachePath

        let isolatedEnv: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": tempDir.path,
            "TMPDIR": tempDir.path,
            "CLANG_MODULE_CACHE_PATH": moduleCachePath
        ]

        // Prefer prebuilt Universal binary from GitHub Releases on default branch (no swiftc required).
        if config.ref == "main" {
            let releaseResult = tryPrebuiltReleaseUpdate(
                tempDir: tempDir,
                updateDirURL: updateDirURL,
                isolatedEnv: isolatedEnv,
                shouldCleanupTempDir: &shouldCleanupTempDir
            )
            switch releaseResult {
            case .upToDate, .restarting:
                return
            case .networkFailed(let status):
                if attempt == 1 {
                    log("Auto-update: release check failed (exit=\(status)), retrying in 15s...")
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15.0) { [weak self] in
                        self?.runCheck(attempt: 2)
                    }
                    return
                }
                log("Auto-update: release check failed (exit=\(status)); continuing with current version")
                return
            case .unavailable:
                if !FileManager.default.isExecutableFile(atPath: "/usr/bin/swiftc") {
                    log("Auto-update: prebuilt release unavailable and swiftc not installed; keeping current version")
                    return
                }
                log("Auto-update: prebuilt release unavailable, falling back to source check...")
            }
        }

        runSourceFallbackUpdate(
            attempt: attempt,
            tempDir: tempDir,
            stateURL: stateURL,
            updateDirURL: updateDirURL,
            moduleCachePath: moduleCachePath,
            isolatedEnv: isolatedEnv,
            shouldCleanupTempDir: &shouldCleanupTempDir
        )
    }

    private enum ReleaseUpdateResult {
        case upToDate
        case restarting
        case unavailable
        case networkFailed(Int32)
    }

    private func tryPrebuiltReleaseUpdate(
        tempDir: URL,
        updateDirURL: URL,
        isolatedEnv: [String: String],
        shouldCleanupTempDir: inout Bool
    ) -> ReleaseUpdateResult {
        let baseURL = "https://github.com/\(config.repo)/releases/latest/download"
        let shaURL = "\(baseURL)/plugawake-macos-universal.sha256"
        let shaFilePath = tempDir.appendingPathComponent("release.sha256").path

        let shaStatus = runSync("/usr/bin/curl", [
            "-fsSL",
            "--connect-timeout", "8",
            "--max-time", "15",
            shaURL,
            "-o", shaFilePath
        ], environment: isolatedEnv)
        if shaStatus != 0 {
            // curl exit 22 indicates HTTP >= 400 (e.g., 404 when no release asset exists yet).
            return shaStatus == 22 ? .unavailable : .networkFailed(shaStatus)
        }

        guard let shaContent = try? String(contentsOfFile: shaFilePath, encoding: .utf8),
              let remoteHash = shaContent.split(whereSeparator: { $0.isWhitespace }).first.map(String.init),
              remoteHash.count == 64 else {
            log("Auto-update: invalid release SHA-256 format")
            return .unavailable
        }

        let localReleaseHashURL = updateDirURL.appendingPathComponent("release.sha256")
        let currentHash = (try? String(contentsOf: localReleaseHashURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if currentHash == remoteHash {
            log("Auto-update: already up to date (release \(String(remoteHash.prefix(12))))")
            return .upToDate
        }

        log("Auto-update: prebuilt release found (\(String(remoteHash.prefix(12)))), downloading...")
        let tarURL = "\(baseURL)/plugawake-macos-universal.tar.gz"
        let tarPath = tempDir.appendingPathComponent("plugawake-macos-universal.tar.gz").path
        let tarStatus = runSync("/usr/bin/curl", [
            "-fsSL",
            "--connect-timeout", "8",
            "--max-time", "30",
            tarURL,
            "-o", tarPath
        ], environment: isolatedEnv)
        guard tarStatus == 0 else {
            return .networkFailed(tarStatus)
        }

        let actualSha = runCapture("/usr/bin/shasum", ["-a", "256", tarPath], environment: isolatedEnv)
        guard actualSha.status == 0,
              let downloadedHash = actualSha.output.split(separator: " ").first.map(String.init),
              downloadedHash == remoteHash else {
            log("Auto-update: release SHA-256 mismatch; aborting update")
            return .upToDate
        }

        let extractDir = tempDir.appendingPathComponent("extract")
        try? FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        guard runSync("/usr/bin/tar", ["-xzf", tarPath, "-C", extractDir.path], environment: isolatedEnv) == 0 else {
            log("Auto-update: failed to extract release archive; keeping current version")
            return .upToDate
        }

        let extractedBin = extractDir.appendingPathComponent("plugawake").path
        let extractedIcon = extractDir.appendingPathComponent("AppIcon.icns").path
        guard FileManager.default.fileExists(atPath: extractedBin) else {
            log("Auto-update: release archive missing plugawake binary; keeping current version")
            return .upToDate
        }

        _ = runSync("/bin/chmod", ["755", extractedBin], environment: isolatedEnv)
        _ = runSync("/usr/bin/xattr", ["-d", "com.apple.quarantine", extractedBin], environment: isolatedEnv)
        _ = runSync("/usr/bin/codesign", ["--force", "--sign", "-", extractedBin], environment: isolatedEnv)

        let iconToInstall = FileManager.default.fileExists(atPath: extractedIcon) ? extractedIcon : nil
        if installAndRestart(
            candidateBinPath: extractedBin,
            candidateIconPath: iconToInstall,
            hashFileURL: localReleaseHashURL,
            newHash: remoteHash,
            updateDirURL: updateDirURL,
            tempDir: tempDir,
            isolatedEnv: isolatedEnv,
            shouldCleanupTempDir: &shouldCleanupTempDir
        ) {
            return .restarting
        }
        return .upToDate
    }

    private func runSourceFallbackUpdate(
        attempt: Int,
        tempDir: URL,
        stateURL: URL,
        updateDirURL: URL,
        moduleCachePath: String,
        isolatedEnv: [String: String],
        shouldCleanupTempDir: inout Bool
    ) {
        let url = "https://raw.githubusercontent.com/\(config.repo)/\(config.ref)/Sources/plugawake/main.swift"
        let srcPath = tempDir.appendingPathComponent("main.swift").path
        let dlStatus = runSync("/usr/bin/curl", [
            "-fsSL",
            "--connect-timeout", "8",
            "--max-time", "20",
            url,
            "-o", srcPath
        ], environment: isolatedEnv)
        if dlStatus != 0 {
            if attempt == 1 {
                log("Auto-update: source fetch failed (exit=\(dlStatus)), retrying in 15s...")
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15.0) { [weak self] in
                    self?.runCheck(attempt: 2)
                }
            } else {
                log("Auto-update: source fetch failed (exit=\(dlStatus)); continuing with current version")
            }
            return
        }

        let shaResult = runCapture("/usr/bin/shasum", ["-a", "256", srcPath], environment: isolatedEnv)
        guard shaResult.status == 0,
              let remoteHash = shaResult.output.split(separator: " ").first.map(String.init),
              remoteHash.count == 64 else {
            log("Auto-update: failed to compute SHA-256 of downloaded source")
            return
        }

        let hashFileURL = updateDirURL.appendingPathComponent("source.sha256")
        let legacyHashFileURL = stateURL.appendingPathComponent("source.sha256")
        let currentHash = ((try? String(contentsOf: hashFileURL, encoding: .utf8))
            ?? (try? String(contentsOf: legacyHashFileURL, encoding: .utf8)))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if currentHash == remoteHash {
            log("Auto-update: already up to date (source \(String(remoteHash.prefix(12))))")
            return
        }

        log("Auto-update: source update found (\(String(remoteHash.prefix(12)))), compiling...")
        let builtBinPath = tempDir.appendingPathComponent("plugawake").path
        let compileStatus = runSync("/usr/bin/swiftc", [
            "-O",
            "-module-cache-path", moduleCachePath,
            srcPath,
            "-framework", "IOKit",
            "-framework", "Foundation",
            "-o", builtBinPath
        ], environment: isolatedEnv)
        guard compileStatus == 0 else {
            log("Auto-update: compilation failed (exit=\(compileStatus)); keeping current version")
            return
        }

        _ = installAndRestart(
            candidateBinPath: builtBinPath,
            candidateIconPath: nil,
            hashFileURL: hashFileURL,
            newHash: remoteHash,
            updateDirURL: updateDirURL,
            tempDir: tempDir,
            isolatedEnv: isolatedEnv,
            shouldCleanupTempDir: &shouldCleanupTempDir
        )
    }

    private func installAndRestart(
        candidateBinPath: String,
        candidateIconPath: String?,
        hashFileURL: URL,
        newHash: String,
        updateDirURL: URL,
        tempDir: URL,
        isolatedEnv: [String: String],
        shouldCleanupTempDir: inout Bool
    ) -> Bool {
        let verify = runCapture(candidateBinPath, ["--version"], environment: isolatedEnv)
        let newVersion = verify.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard verify.status == 0, !newVersion.isEmpty else {
            log("Auto-update: candidate binary failed verification; aborting update")
            return false
        }

        let rawInstalledPath = Bundle.main.executablePath
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
        let installedPath = URL(fileURLWithPath: rawInstalledPath).resolvingSymlinksInPath().path
        let stagedPath = "\(installedPath).new"
        let installArgs: [String] = (geteuid() == 0)
            ? ["-o", "root", "-g", "wheel", "-m", "755", candidateBinPath, stagedPath]
            : ["-m", "755", candidateBinPath, stagedPath]
        let installStatus = runSync("/usr/bin/install", installArgs, environment: isolatedEnv)
        guard installStatus == 0,
              runSync("/bin/mv", ["-f", stagedPath, installedPath], environment: isolatedEnv) == 0 else {
            _ = runSync("/bin/rm", ["-f", stagedPath], environment: isolatedEnv)
            log("Auto-update: failed to replace \(installedPath); keeping current version")
            return false
        }

        if let appBundleURL = findEnclosingAppBundle(for: installedPath) {
            if let iconSrc = candidateIconPath {
                let iconDest = appBundleURL.appendingPathComponent("Contents/Resources/AppIcon.icns").path
                let iconArgs: [String] = (geteuid() == 0)
                    ? ["-o", "root", "-g", "wheel", "-m", "644", iconSrc, iconDest]
                    : ["-m", "644", iconSrc, iconDest]
                _ = runSync("/usr/bin/install", iconArgs, environment: isolatedEnv)
            }
            let versionNumber = newVersion.split(separator: " ").last.map {
                $0.hasPrefix("v") ? String($0.dropFirst()) : String($0)
            }
            let infoPlistPath = appBundleURL.appendingPathComponent("Contents/Info.plist").path
            if let v = versionNumber, !v.isEmpty, FileManager.default.fileExists(atPath: infoPlistPath) {
                _ = runSync("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleShortVersionString \(v)", infoPlistPath], environment: isolatedEnv)
                _ = runSync("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleVersion \(v)", infoPlistPath], environment: isolatedEnv)
            }
            _ = runSync("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", appBundleURL.path], environment: isolatedEnv)
            _ = runSync(
                "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                ["-f", appBundleURL.path],
                environment: isolatedEnv
            )
        }

        try? FileManager.default.createDirectory(at: updateDirURL, withIntermediateDirectories: true)
        try? "\(newHash)\n".write(to: hashFileURL, atomically: true, encoding: .utf8)
        if geteuid() == 0 {
            _ = runSync("/usr/sbin/chown", ["root:wheel", hashFileURL.path], environment: isolatedEnv)
        }
        _ = runSync("/bin/chmod", ["644", hashFileURL.path], environment: isolatedEnv)

        // Explicitly remove tempDir before execv since defer does not run when execv succeeds.
        shouldCleanupTempDir = false
        try? FileManager.default.removeItem(at: tempDir)

        log("Auto-update: updated to \(newVersion) (\(String(newHash.prefix(12)))), restarting in place...")
        DispatchQueue.main.async { [weak self] in
            self?.prepareForExec()
            _ = setenv("PLUGAWAKE_SKIP_UPDATE", "1", 1)
            let argv: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.map { strdup($0) } + [nil]
            execv(installedPath, argv)
            for ptr in argv {
                if let p = ptr { free(p) }
            }
            log("Auto-update: execv failed (errno=\(errno)); exiting for launchd restart")
            exit(0)
        }
        return true
    }

    private func findEnclosingAppBundle(for executablePath: String) -> URL? {
        let exeURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        let macosDir = exeURL.deletingLastPathComponent()
        guard macosDir.lastPathComponent == "MacOS" else { return nil }
        let contentsDir = macosDir.deletingLastPathComponent()
        guard contentsDir.lastPathComponent == "Contents" else { return nil }
        let appURL = contentsDir.deletingLastPathComponent()
        guard appURL.pathExtension == "app" else { return nil }
        return appURL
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

    private let batteryDebounceSeconds: TimeInterval = 5.0
    private let autoUpdateConfig: AutoUpdateConfig
    private var autoUpdater: AutoUpdater? = nil

    init(autoUpdateConfig: AutoUpdateConfig) {
        self.autoUpdateConfig = autoUpdateConfig
    }

    func start() {
        let snap = readPowerSnapshot()
        log("Starting plugawake v\(appVersion) (uid=\(geteuid()), onAC=\(snap.onAC), watts=\(snap.adapterWatts.map(String.init) ?? "n/a"), battery=\(snap.batteryPercent.map { "\($0)%" } ?? "n/a"), lidClosed=\(snap.lidClosed), debounce=\(batteryDebounceSeconds)s, autoUpdate=\(autoUpdateConfig.enabled))")
        if snap.shouldStayAwake {
            enableACKeepAwake(promoteWake: false, forceSync: true, reason: "startup")
        } else {
            releasePreventSleepAssertion()
            setSleepDisabled(false, forceSync: true, reason: "startup")
        }

        registerPowerSourceNotifications()
        registerSystemPowerNotifications()
        registerSignalHandlers()

        if autoUpdateConfig.enabled {
            let updater = AutoUpdater(config: autoUpdateConfig) { [weak self] in
                self?.prepareForUpdateRestart()
            }
            self.autoUpdater = updater
            updater.scheduleStartupCheck()
        }
    }

    private func prepareForUpdateRestart() {
        batteryDebounceTimer?.invalidate()
        batteryDebounceTimer = nil
        cancelWakeRecheckTimers()
    }

    // MARK: - IOKit Assertions & pmset

    private func acquirePreventSleepAssertion() {
        guard preventSleepAssertionID == 0 else { return }
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "plugawake: stay awake on AC power" as CFString,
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
            "plugawake: wake on AC power" as CFString,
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
        let status = runPmsetSync(["-a", "disablesleep", value])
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
                runPmsetBackground(["sleepnow"])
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
            _ = runPmsetSync(["-a", "disablesleep", "0"])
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

func isSafeRepo(_ value: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-/")
    let parts = value.split(separator: "/", omittingEmptySubsequences: false)
    return parts.count == 2
        && !parts[0].isEmpty
        && !parts[1].isEmpty
        && !value.contains("..")
        && value.unicodeScalars.allSatisfy { allowed.contains($0) }
}

func isSafeRef(_ value: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-/")
    return !value.isEmpty
        && !value.hasPrefix("/")
        && !value.contains("..")
        && value.unicodeScalars.allSatisfy { allowed.contains($0) }
}

func readAutoUpdateConfigState(stateDir: String) -> String? {
    let configURL = URL(fileURLWithPath: stateDir).appendingPathComponent("config")
    guard let content = try? String(contentsOf: configURL, encoding: .utf8) else { return nil }
    for rawLine in content.components(separatedBy: .newlines) {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line == "AUTO_UPDATE=1" { return "true" }
        if line == "AUTO_UPDATE=0" { return "false" }
    }
    return nil
}

func printHelp() {
    print("""
    plugawake v\(appVersion)
    Keep MacBooks awake (and auto-wake from clamshell sleep) on AC power, while sleeping normally on battery.

    USAGE:
      plugawake [OPTIONS]

    OPTIONS:
      --status, --check      Print current power, lid, and SleepDisabled status and exit
      --log <path>           Append logs to file with 1 MiB auto-rotation (defaults to stdout)
      --auto-update          Check and pull updates from GitHub automatically on startup
      --repo <owner/name>    GitHub repository for auto-update (default: tongjixyz/plugawake)
      --ref <branch/tag>     Git ref for auto-update (default: main)
      --state-dir <path>     State directory for config & source hash (default: /Library/Application Support/plugawake)
      --version, -v          Print version and exit
      --help, -h             Show this help message and exit
    """)
}

func printStatus(stateDir: String) {
    let snap = readPowerSnapshot()
    let wattsText = snap.adapterWatts.map { "\($0)W" } ?? "none"
    let battText = snap.batteryPercent.map { "\($0)%" } ?? "n/a"
    let autoUpdateSuffix = readAutoUpdateConfigState(stateDir: stateDir).map { " autoUpdate=\($0)" } ?? ""
    print("onAC=\(snap.onAC) adapter=\(wattsText) battery=\(battText) charging=\(snap.isCharging) lidClosed=\(snap.lidClosed) sleepDisabled=\(snap.kernelSleepDisabled)\(autoUpdateSuffix)")
}

var logPath: String? = nil
var autoUpdateEnabled = false
var updateRepo = "tongjixyz/plugawake"
var updateRef = "main"
var stateDir = "/Library/Application Support/plugawake"
var shouldPrintStatus = false

var idx = 1
let args = CommandLine.arguments
while idx < args.count {
    let arg = args[idx]
    switch arg {
    case "--help", "-h":
        printHelp()
        exit(0)
    case "--version", "-v":
        print("plugawake v\(appVersion)")
        exit(0)
    case "--status", "--check":
        shouldPrintStatus = true
    case "--log":
        guard idx + 1 < args.count, !args[idx + 1].isEmpty else {
            FileHandle.standardError.write(Data("Error: --log requires a file path.\n".utf8))
            exit(2)
        }
        logPath = args[idx + 1]
        idx += 1
    case "--auto-update":
        autoUpdateEnabled = true
    case "--repo":
        guard idx + 1 < args.count, isSafeRepo(args[idx + 1]) else {
            FileHandle.standardError.write(Data("Error: --repo requires a valid owner/name.\n".utf8))
            exit(2)
        }
        updateRepo = args[idx + 1]
        idx += 1
    case "--ref":
        guard idx + 1 < args.count, isSafeRef(args[idx + 1]) else {
            FileHandle.standardError.write(Data("Error: --ref requires a valid branch, tag, or commit.\n".utf8))
            exit(2)
        }
        updateRef = args[idx + 1]
        idx += 1
    case "--state-dir":
        guard idx + 1 < args.count, !args[idx + 1].isEmpty else {
            FileHandle.standardError.write(Data("Error: --state-dir requires a directory path.\n".utf8))
            exit(2)
        }
        stateDir = args[idx + 1]
        idx += 1
    default:
        FileHandle.standardError.write(Data("Unknown argument: \(arg). Use --help for usage.\n".utf8))
        exit(2)
    }
    idx += 1
}

if shouldPrintStatus {
    printStatus(stateDir: stateDir)
    exit(0)
}

Logger.shared.configure(filePath: logPath)
let updateConfig = AutoUpdateConfig(
    enabled: autoUpdateEnabled,
    repo: updateRepo,
    ref: updateRef,
    stateDir: stateDir
)
let controller = PowerController(autoUpdateConfig: updateConfig)
controller.start()
CFRunLoopRun()
