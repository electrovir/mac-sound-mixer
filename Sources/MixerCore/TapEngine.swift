import CoreAudio
import Foundation

/// What a tap captures, by pid. The engine process looks up the process objects itself: its own
/// Core Audio connection learns of new processes seconds after the app's does, and a tap on a
/// process object it has not learned of yet fails with `'!obj'`.
public enum TapSource: Codable, Equatable, Sendable {
    /// The mixed output of these processes, on whichever device they play to.
    case processes([pid_t])
    /// Everything playing to the engine's output device except these processes.
    case deviceExcluding([pid_t])

    var processObjects: [AudioObjectID] {
        switch self {
            case let .processes(pids):
                pids.compactMap(HAL.processObject(forPID:))
            case let .deviceExcluding(pids):
                /** The engines play to the same device; tapping that would mute all of it. */
                (pids + [getpid()]).compactMap(HAL.processObject(forPID:))
        }
    }

    var isDeviceWide: Bool {
        switch self {
            case .processes:
                false
            case .deviceExcluding:
                true
        }
    }
}

/// One process tap, muted while tapped, inside a private aggregate device whose main sub-device is
/// the output device, plus an IOProc that writes the processed tap audio to that device.
///
/// Both the tap and the aggregate are private to this process, so coreaudiod destroys them when it
/// exits. That alone does not unmute the tapped apps: see `CrashStop`.
public final class TapEngine: @unchecked Sendable {
    /// Every aggregate this app creates has a UID starting with this, so the device list can hide them.
    public static let aggregateUIDPrefix = "com.electrovir.mac-sound-mixer.aggregate."

    public let control: RenderControl

    private let deviceUID: String
    /** The rate when the engine started, used while the device's own rate can't be read. */
    private var startSampleRate: Double = 48000

    private let tapDescription: CATapDescription
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    public init(source: TapSource, deviceUID: String, name: String, control: RenderControl) throws {
        self.deviceUID = deviceUID
        self.control = control
        tapDescription = Self.makeDescription(source: source, deviceUID: deviceUID)
        tapDescription.uuid = UUID()
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .mutedWhenTapped
        tapDescription.name = "Mac Sound Mixer: \(name)"
        do {
            try start(name: name)
        } catch {
            stop()
            throw error
        }
    }

    deinit {
        stop()
    }

    private static func makeDescription(source: TapSource, deviceUID: String) -> CATapDescription {
        switch source {
            case .processes:
                CATapDescription(stereoMixdownOfProcesses: source.processObjects)
            case .deviceExcluding:
                /**
                 * Stream 0 of the device, not a global tap: a global tap would also capture apps
                 * the user pointed at another device in their own settings and move them here.
                 */
                CATapDescription(excludingProcesses: source.processObjects, deviceUID: deviceUID, stream: 0)
        }
    }

    /// Changes which processes the tap includes or excludes without rebuilding the aggregate, so
    /// the audio does not drop out when an app starts another helper process.
    public func updateSource(_ newSource: TapSource) throws {
        /**
         * Compared by process object, not pid: a pid this process's Core Audio connection had not
         * learned of yet was left out, and is added once it is.
         */
        let processObjects = newSource.processObjects
        guard processObjects != tapDescription.processes else {
            return
        }
        tapDescription.processes = processObjects
        var description = tapDescription
        var address = HAL.address(kAudioTapPropertyDescription)
        try check(
            withUnsafeMutablePointer(to: &description) { pointer in
                AudioObjectSetPropertyData(
                    tapID,
                    &address,
                    0,
                    nil,
                    UInt32(MemoryLayout<CATapDescription>.size),
                    pointer
                )
            },
            "Update tap processes"
        )
    }

    private func start(name: String) throws {
        try check(AudioHardwareCreateProcessTap(tapDescription, &tapID), "Create process tap")

        guard let device = HAL.device(forUID: deviceUID) else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, step: "Find output device \(deviceUID)")
        }
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mac Sound Mixer: \(name)",
            kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            /**
             * The device starts when the tapped processes first produce audio, so building an
             * engine for a silent app never blocks or runs the output device for nothing.
             */
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [
                    kAudioSubDeviceUIDKey: deviceUID,
                ],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
                    /**
                     * The tapped app runs on its own device's clock and the output device has
                     * another; the aggregate resamples the tap to absorb the difference.
                     */
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
        ]
        try check(
            AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID),
            "Create aggregate device"
        )
        startSampleRate = HAL.nominalSampleRate(aggregateID) ?? startSampleRate

        let deviceInputStreams = HAL.streams(device, scope: kAudioObjectPropertyScopeInput).count
        let control = control
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, input, inputTime, output, _ in
                control.render(
                    input: input,
                    inputTime: inputTime,
                    output: output,
                    skipInputBuffers: deviceInputStreams
                )
            },
            "Create IOProc"
        )
        if let ioProcID {
            CrashStop.add(aggregateID, ioProcID)
        }
        if deviceInputStreams > 0, let ioProcID {
            disableInputStreams(count: deviceInputStreams, ioProc: ioProcID)
        }
        try check(AudioDeviceStart(aggregateID, ioProcID), "Start aggregate device")
        exemptFromDucking()
    }

    public func stop() {
        if aggregateID != kAudioObjectUnknown {
            CrashStop.remove(aggregateID)
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    /// Drops the engine's Core Audio objects without destroying them, for after coreaudiod restarts:
    /// they are already gone, and their ids may now belong to other objects.
    public func abandon() {
        CrashStop.remove(aggregateID)
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    public var isRunning: Bool {
        aggregateID != kAudioObjectUnknown
            && (HAL.read(aggregateID, kAudioDevicePropertyDeviceIsRunning, initial: UInt32(0)) ?? 0) != 0
    }

    public func currentSampleRate() -> Double {
        HAL.nominalSampleRate(aggregateID) ?? startSampleRate
    }

    /**
     * An aggregate sharing a sub-device's microphone would open that microphone; a Bluetooth
     * headset would then switch to its low-quality hands-free profile. Turn those streams off for
     * this IOProc. The layout is `struct AudioHardwareIOProcStreamUsage { void *mIOProc; UInt32
     * mNumberStreams; UInt32 mStreamIsOn[]; }`.
     */
    private func disableInputStreams(count: Int, ioProc: AudioDeviceIOProcID) {
        var address = HAL.address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(aggregateID, &address, 0, nil, &size) == noErr, size >= 16 else {
            return
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer {
            raw.deallocate()
        }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
        raw.storeBytes(of: unsafeBitCast(ioProc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        guard AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, raw) == noErr else {
            return
        }
        let streamCount = Int(raw.load(fromByteOffset: 8, as: UInt32.self))
        for index in 0..<min(streamCount, count) {
            raw.storeBytes(of: UInt32(0), toByteOffset: 12 + 4 * index, as: UInt32.self)
        }
        AudioObjectSetPropertyData(aggregateID, &address, 0, nil, size, raw)
    }

    private typealias DuckFunction = @convention(c) (AudioObjectID, Float32, UnsafePointer<AudioTimeStamp>?, Float32) -> OSStatus
    private static let audioDeviceDuck: DuckFunction? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2),
        "AudioDeviceDuck"
    ).map {
        unsafeBitCast($0, to: DuckFunction.self)
    }

    /**
     * During a call, the calling app's voice processing makes coreaudiod duck every other client of
     * the output device to about 18%, and this aggregate counts as a client that is "not present",
     * so every app played through it nearly vanishes (FineTune issue #113). coreaudiod exempts a
     * client that holds its own duck request, so hold one at an inaudible level. A level of 1.0
     * counts as "not ducking" and gives no exemption.
     */
    private func exemptFromDucking() {
        _ = Self.audioDeviceDuck?(aggregateID, 0.9999, nil, 0)
    }
}

/// Stops every engine's IOProc when the process is about to die from a crash or a termination
/// signal. A process that dies while its IOProc runs on a muting tap leaves the tapped app muted
/// until that app restarts its own audio, even after coreaudiod removes the tap and aggregate.
/// Stopping the IOProc first is enough to avoid that.
enum CrashStop {
    private struct Slot {
        var aggregate = AudioObjectID(kAudioObjectUnknown)
        var ioProc: AudioDeviceIOProcID?
    }

    private static let capacity = 256
    /** Fixed storage, so the signal handler reads it without locks or allocations. */
    private nonisolated(unsafe) static let slots: UnsafeMutablePointer<Slot> = {
        let slots = UnsafeMutablePointer<Slot>.allocate(capacity: capacity)
        slots.initialize(repeating: Slot(), count: capacity)
        return slots
    }()

    static func add(_ aggregate: AudioObjectID, _ ioProc: AudioDeviceIOProcID) {
        for index in 0..<capacity where slots[index].ioProc == nil {
            slots[index] = Slot(aggregate: aggregate, ioProc: ioProc)
            return
        }
    }

    static func remove(_ aggregate: AudioObjectID) {
        for index in 0..<capacity where slots[index].aggregate == aggregate {
            slots[index] = Slot()
        }
    }

    static func install() {
        _ = slots
        for signalNumber in [SIGABRT, SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGTRAP, SIGHUP, SIGINT, SIGTERM] {
            signal(signalNumber) { signalNumber in
                for index in 0..<CrashStop.capacity {
                    let slot = CrashStop.slots[index]
                    if let ioProc = slot.ioProc {
                        AudioDeviceStop(slot.aggregate, ioProc)
                    }
                }
                signal(signalNumber, SIG_DFL)
                raise(signalNumber)
            }
        }
    }
}
