import Combine
import CoreAudio
import Foundation

/// One look at Core Audio's processes and devices.
struct AudioScan: Sendable {
    /// How many `AudioScanner.write` calls had finished when this scan started.
    var writeCount = 0
    var apps: [AudioApp] = []
    var devices: [AudioDevice] = []
    var defaultUIDs: [DefaultDeviceRole: String] = [:]
    var volumes: [DefaultDeviceRole: VolumeSetting] = [:]
}

/// Spots a coreaudiod restart by watching its pid, since `kAudioHardwarePropertyServiceRestarted`
/// can be missed or delayed.
struct CoreAudioDaemonTracker {
    private var lastPID: pid_t?

    /// Returns `true` when `coreaudiod` is running under a new pid.
    mutating func didRestart(pid: pid_t?) -> Bool {
        guard let pid else {
            return false
        }
        defer {
            lastPID = pid
        }
        guard let lastPID else {
            return false
        }
        return pid != lastPID
    }
}

struct SoundEffectsRouting {
    private var lastAttempt: (uid: String, date: Date)?

    mutating func nextTarget(for scan: AudioScan, followOutput: Bool, now: Date) -> String? {
        guard followOutput, let output = scan.defaultUIDs[.output], output != scan.defaultUIDs[.soundEffects] else {
            lastAttempt = nil
            return nil
        }
        if let lastAttempt, lastAttempt.uid == output, now.timeIntervalSince(lastAttempt.date) < 5 {
            return nil
        }
        lastAttempt = (output, now)
        return output
    }
}

/// Reads Core Audio off the main thread. Every property read is a round trip to coreaudiod, which
/// slows down when many processes start and quit at once, so the UI must never wait on it.
final class AudioScanner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.electrovir.mac-sound-mixer.scan", qos: .utility)
    /** Queue only. A process object's pid never changes, so each object is resolved once. */
    private var identities: [AudioObjectID: (pid: pid_t, identity: AppIdentity?)] = [:]
    /** Queue only. */
    private var writeCount = 0
    private let ownPath = AppIdentityResolver.executablePath(pid: getpid())

    func scan(_ completion: @escaping @Sendable (AudioScan) -> Void) {
        queue.async { [self] in
            completion(scanNow())
        }
    }

    /// Runs a device change on the scan queue, so scans see it in order. Calls `completion` on the
    /// main queue with an error message, or `nil` once it worked.
    func write(
        _ change: @escaping @Sendable () throws -> Void,
        completion: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        queue.async { [self] in
            let message: String?
            do {
                try change()
                message = nil
            } catch {
                message = "\(error)"
            }
            writeCount += 1
            DispatchQueue.main.async {
                completion(message)
            }
        }
    }

    func forgetIdentities() {
        queue.async { [self] in
            identities.removeAll()
        }
    }

    private func scanNow() -> AudioScan {
        let objects = HAL.processObjects()
        let objectSet = Set(objects)
        identities = identities.filter {
            objectSet.contains($0.key)
        }

        var result = AudioScan(writeCount: writeCount)
        var grouped: [String: AudioApp] = [:]
        for object in objects {
            guard let resolved = resolve(object), let identity = resolved.identity else {
                continue
            }
            let isPlaying = HAL.isRunningOutput(object)
            /** Recording only matters for spotting calls, which play too. */
            let isRecording = isPlaying && HAL.isRunningInput(object)
            var app = grouped[identity.key] ?? AudioApp(identity: identity, pids: [], isPlaying: false, isRecording: false)
            app.pids.append(resolved.pid)
            app.isPlaying = app.isPlaying || isPlaying
            app.isRecording = app.isRecording || isRecording
            grouped[identity.key] = app
        }
        result.apps = Array(grouped.values)
        result.devices = AudioDevices.list()
        for role in DefaultDeviceRole.allCases {
            result.defaultUIDs[role] = AudioDevices.defaultUID(role)
        }
        for role in [DefaultDeviceRole.output, .input] {
            result.volumes[role] = AudioDevices.volume(role)
        }
        return result
    }

    private func resolve(_ object: AudioObjectID) -> (pid: pid_t, identity: AppIdentity?)? {
        if let cached = identities[object] {
            return cached
        }
        guard let pid = HAL.pid(ofProcess: object) else {
            return nil
        }
        /** The engine process runs this same executable. */
        let isOwn = AppIdentityResolver.executablePath(pid: pid) == ownPath
        let resolved = (pid: pid, identity: isOwn ? nil : AppIdentityResolver.resolve(pid: pid))
        identities[object] = resolved
        return resolved
    }
}

/// The app's state: which apps are playing, what the user set for each, and the system devices.
/// Watches Core Audio and keeps the engines in line with it.
@MainActor
public final class Mixer: ObservableObject {
    @Published public private(set) var apps: [AudioApp] = []
    @Published public private(set) var settings: MixerSettings
    @Published public private(set) var devices: [AudioDevice] = []
    @Published public private(set) var defaultUIDs: [DefaultDeviceRole: String] = [:]
    /** Volume of the default output and input devices. Missing for a device without its own volume. */
    @Published private var deviceVolumes: [DefaultDeviceRole: VolumeSetting] = [:]
    @Published public private(set) var permission = AudioCapturePermission.status()
    /// Volume of alerts and other sound effects, from 0 to 1.
    @Published public private(set) var alertVolume = AlertVolume.get() ?? 1
    /// Error messages to show, keyed by app key, `EnginePlan.masterKey`, or `DefaultDeviceRole.rawValue`.
    @Published public private(set) var errors: [String: String] = [:]

    /** After this much silence, an app's engine is rebuilt so it stops running the output device. */
    static let idleRebuildDelay: TimeInterval = 30

    private lazy var engineProcess = EngineProcess { [weak self] key, message in
        self?.errors[key] = message
    }

    private let scanner = AudioScanner()
    private var lastScan = AudioScan()
    private var isScanning = false
    private var isRescanNeeded = false
    private var isRescanScheduled = false
    private var lastPlayed: [String: Date] = [:]
    private var generations: [String: Int] = [:]
    private var idleRebuilt: Set<String> = []
    /** Keys of the engines last handed to `engineProcess`. */
    private var engineKeys: Set<String> = []
    private var listeners: [ListenerToken] = []
    private var pollTimer: Timer?
    private var isRequestingPermission = false
    private var lastPermissionCheck = Date.distantPast
    private var saveWorkItem: DispatchWorkItem?
    /** A scan that started before the latest device change finished would move the slider back. */
    private var issuedWriteCount = 0
    private var soundEffectsRouting = SoundEffectsRouting()
    private var daemonTracker = CoreAudioDaemonTracker()
    /** Sound effects have no mute of their own, so muting sets their volume to 0. */
    private var alertVolumeBeforeMute: Double = 1

    public init() {
        settings = MixerSettings.load()
        installListeners()
        /**
         * `kAudioProcessPropertyIsRunningOutput` sends no notifications, so playing/stopped
         * changes are only seen by polling.
         */
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rescan()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        rescan()
        requestPermissionIfNeeded()
    }

    private func installListeners() {
        listeners.forEach {
            $0.remove()
        }
        let system = HAL.systemObject
        let rescan: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async {
                self?.scheduleRescan()
            }
        }
        listeners = [
            HAL.listen(system, kAudioHardwarePropertyProcessObjectList, queue: .main, handler: rescan),
            HAL.listen(system, kAudioHardwarePropertyDevices, queue: .main, handler: rescan),
            HAL.listen(system, kAudioHardwarePropertyDefaultOutputDevice, queue: .main, handler: rescan),
            HAL.listen(system, kAudioHardwarePropertyDefaultInputDevice, queue: .main, handler: rescan),
            HAL.listen(system, kAudioHardwarePropertyDefaultSystemOutputDevice, queue: .main, handler: rescan),
            HAL.listen(system, kAudioHardwarePropertyServiceRestarted, queue: .main, handler: rescan),
        ]
    }

    public func appSettings(_ key: String) -> AppSettings {
        settings.apps[key] ?? AppSettings()
    }

    public func updateApp(_ key: String, _ change: (inout AppSettings) -> Void) {
        var appSettings = appSettings(key)
        change(&appSettings)
        settings.apps[key] = appSettings == AppSettings() ? nil : appSettings
        settingsChanged()
    }

    public func isPinned(_ key: String) -> Bool {
        settings.pinnedApps.contains { $0.key == key }
    }

    public func togglePin(_ identity: AppIdentity) {
        if isPinned(identity.key) {
            settings.pinnedApps.removeAll { $0.key == identity.key }
        } else {
            settings.pinnedApps.append(identity)
        }
        settingsChanged()
    }

    public func updateMasterEqualizer(_ change: (inout EqualizerSettings) -> Void) {
        change(&settings.masterEqualizer)
        settingsChanged()
    }

    /// For sound effects, a nil UID follows the default output.
    public func setDefaultDevice(_ role: DefaultDeviceRole, uid: String?) {
        if role == .soundEffects, settings.soundEffectsFollowOutput != (uid == nil) {
            settings.soundEffectsFollowOutput = uid == nil
            soundEffectsRouting = SoundEffectsRouting()
            errors[role.rawValue] = nil
            settingsChanged()
        }
        guard let uid else {
            return
        }
        writeDevice(role) {
            try AudioDevices.setDefault(role, uid: uid)
        }
    }

    /// Volume of the default output or input device. An output with no volume of its own, such as
    /// most displays, gets a software volume that the mixer applies to the audio itself; it doesn't
    /// reach calls. `nil` for an input with no volume of its own.
    public func volume(_ role: DefaultDeviceRole) -> VolumeSetting? {
        if let uid = softwareVolumeUID(role) {
            return settings.softwareVolumes[uid] ?? VolumeSetting()
        }
        return deviceVolumes[role]
    }

    private func softwareVolumeUID(_ role: DefaultDeviceRole) -> String? {
        guard role == .output,
              let uid = defaultUIDs[role],
              devices.first(where: { $0.uid == uid })?.hasOutputVolume == false
        else {
            return nil
        }
        return uid
    }

    /// Also unmutes the device.
    public func setDeviceVolume(_ role: DefaultDeviceRole, _ level: Double) {
        if let uid = softwareVolumeUID(role) {
            settings.softwareVolumes[uid] = VolumeSetting(level: level)
            settingsChanged()
            return
        }
        let wasMuted = deviceVolumes[role]?.isMuted ?? false
        deviceVolumes[role] = VolumeSetting(level: level, isMuted: false)
        writeDevice(role) {
            try AudioDevices.setVolume(role, level)
            if wasMuted {
                try AudioDevices.setMuted(role, false)
            }
        }
    }

    public func toggleDeviceMute(_ role: DefaultDeviceRole) {
        if let uid = softwareVolumeUID(role) {
            settings.softwareVolumes[uid, default: VolumeSetting()].isMuted.toggle()
            settingsChanged()
            return
        }
        guard let isMuted = deviceVolumes[role]?.isMuted else {
            return
        }
        deviceVolumes[role]?.isMuted = !isMuted
        writeDevice(role) {
            try AudioDevices.setMuted(role, !isMuted)
        }
    }

    private func writeDevice(_ role: DefaultDeviceRole, _ change: @escaping @Sendable () throws -> Void) {
        issuedWriteCount += 1
        scanner.write(change) { [weak self] message in
            self?.errors[role.rawValue] = message
            self?.scheduleRescan()
        }
    }

    public func setAlertVolume(_ volume: Double) {
        alertVolume = volume
        AlertVolume.set(volume)
    }

    public func toggleAlertMute() {
        if alertVolume > 0 {
            alertVolumeBeforeMute = alertVolume
            setAlertVolume(0)
        } else {
            setAlertVolume(alertVolumeBeforeMute)
        }
    }

    /// Picks up changes made in System Settings. Reading it is slow, so it isn't polled.
    public func reloadAlertVolume() {
        if let volume = AlertVolume.get(), volume != alertVolume {
            alertVolume = volume
        }
    }

    public func requestPermission() {
        requestPermissionIfNeeded(force: true)
    }

    /// Removes every tap so all apps play normally again. Call before quitting.
    public func shutDown() {
        pollTimer?.invalidate()
        listeners.forEach {
            $0.remove()
        }
        saveWorkItem?.cancel()
        settings.save()
        engineProcess.stopAll()
    }

    private func settingsChanged() {
        saveWorkItem?.cancel()
        let settings = settings
        let item = DispatchWorkItem {
            settings.save()
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
        /** A slider drag sends many changes; none of them needs a fresh look at Core Audio. */
        apply(lastScan)
    }

    /** Coalesces bursts, such as a test suite starting and quitting many processes at once. */
    private func scheduleRescan() {
        guard !isRescanScheduled else {
            return
        }
        isRescanScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.isRescanScheduled = false
            self?.rescan()
        }
    }

    private func rescan() {
        if daemonTracker.didRestart(pid: HAL.coreAudioDaemonPID()) {
            handleServiceRestart()
            return
        }
        guard !isScanning else {
            isRescanNeeded = true
            return
        }
        isScanning = true
        scanner.scan { scan in
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }
                isScanning = false
                apply(scan)
                if isRescanNeeded {
                    isRescanNeeded = false
                    rescan()
                }
            }
        }
    }

    private func handleServiceRestart() {
        installListeners()
        engineProcess.restartAfterServiceRestart()
        scanner.forgetIdentities()
        errors = errors.filter {
            DefaultDeviceRole(rawValue: $0.key) != nil
        }
        rescan()
    }

    private func apply(_ scan: AudioScan) {
        lastScan = scan
        let now = Date()
        for app in scan.apps where app.isPlaying {
            lastPlayed[app.identity.key] = now
        }
        if scan.apps.contains(where: { $0.isPlaying && !EnginePlan.isCall($0) }) {
            lastPlayed[EnginePlan.masterKey] = now
        }
        bumpIdleGenerations(now: now)

        if scan.devices != devices {
            devices = scan.devices
        }
        if scan.defaultUIDs != defaultUIDs {
            defaultUIDs = scan.defaultUIDs
        }
        if scan.writeCount == issuedWriteCount {
            if scan.volumes != deviceVolumes {
                deviceVolumes = scan.volumes
            }
            if let target = soundEffectsRouting.nextTarget(for: scan, followOutput: settings.soundEffectsFollowOutput, now: now) {
                writeDevice(.soundEffects) {
                    try AudioDevices.setDefault(.soundEffects, uid: target)
                }
            } else if settings.soundEffectsFollowOutput,
                      let output = scan.defaultUIDs[.output],
                      output == scan.defaultUIDs[.soundEffects],
                      errors[DefaultDeviceRole.soundEffects.rawValue] != nil {
                errors[DefaultDeviceRole.soundEffects.rawValue] = nil
            }
        }
        let visible = AppList.visible(apps: scan.apps, settings: settings, lastPlayed: lastPlayed, now: now)
        if visible != apps {
            apps = visible
        }

        checkPermission(now: now)
        guard permission == .authorized else {
            /** Without the permission a tap mutes the app and records silence. */
            engineKeys = []
            engineProcess.apply([:])
            return
        }
        let specs = EnginePlan.specs(EnginePlan.Input(
            apps: scan.apps,
            settings: settings,
            defaultOutputUID: scan.defaultUIDs[.output],
            outputUIDs: Set(scan.devices.filter(\.hasOutput).map(\.uid)),
            softwareVolumeUIDs: Set(scan.devices.filter { $0.hasOutput && !$0.hasOutputVolume }.map(\.uid)),
            generations: generations,
            keptKeys: engineKeys.filter { key in
                AppList.playedWithin(Self.idleRebuildDelay, key, lastPlayed: lastPlayed, now: now)
            }
        ))
        engineKeys = Set(specs.keys)
        engineProcess.apply(specs)
    }

    private func bumpIdleGenerations(now: Date) {
        for (key, date) in lastPlayed {
            let isIdle = now.timeIntervalSince(date) > Self.idleRebuildDelay
            if isIdle, !idleRebuilt.contains(key) {
                idleRebuilt.insert(key)
                generations[key, default: 0] += 1
            } else if !isIdle {
                idleRebuilt.remove(key)
            }
        }
    }

    private func checkPermission(now: Date) {
        let interval: TimeInterval = permission == .authorized ? 30 : 2
        guard now.timeIntervalSince(lastPermissionCheck) > interval else {
            return
        }
        lastPermissionCheck = now
        let status = AudioCapturePermission.status()
        if status != permission {
            permission = status
        }
    }

    private func requestPermissionIfNeeded(force: Bool = false) {
        guard !isRequestingPermission, force || permission == .unknown else {
            return
        }
        isRequestingPermission = true
        AudioCapturePermission.request { isGranted in
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }
                isRequestingPermission = false
                permission = isGranted ? .authorized : AudioCapturePermission.status()
                lastPermissionCheck = Date()
                rescan()
            }
        }
    }
}
