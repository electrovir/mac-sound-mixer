import AppKit
import CoreAudio
import Foundation
import MixerCore
import SwiftUI

/// Command-line probes for verifying the audio path on a real machine. Launch them through
/// `open` (see README) so macOS attributes the System Audio Recording permission to this app
/// rather than to the terminal.
enum SelfTest {
    static func run(_ arguments: [String]) -> Int32 {
        let options = parseOptions(arguments)
        do {
            switch options["command"] {
                case "tap":
                    try tap(options)
                case "devices":
                    devices()
                case "processes":
                    processes()
                case "permission":
                    permission()
                case "render":
                    try render(options)
                case "monitor":
                    try monitor(options)
                default:
                    print("Unknown self-test command.")
                    return 1
            }
            return 0
        } catch {
            print("FAILED: \(error)")
            return 1
        }
    }

    private static func parseOptions(_ arguments: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument.hasPrefix("--"), index + 1 < arguments.count {
                result[String(argument.dropFirst(2))] = arguments[index + 1]
                index += 2
            } else {
                index += 1
            }
        }
        return result
    }

    /// Draws the menu bar panel into a PNG, for checking the layout without clicking the menu bar.
    private static func render(_ options: [String: String]) throws {
        guard let path = options["out"] else {
            throw SelfTestError("--out is required")
        }
        try MainActor.assumeIsolated {
            let mixer = Mixer()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
            let view = NSHostingView(rootView: MixerView().environmentObject(mixer))
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw SelfTestError("Could not create a bitmap")
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            mixer.shutDown()
        }
        print("wrote \(path)")
    }

    /// Records what reaches an output device, without muting anything, into a raw mono Float32
    /// file. For hearing-free checks of gaps and clicks while engines start and stop.
    private static func monitor(_ options: [String: String]) throws {
        guard let path = options["out"] else {
            throw SelfTestError("--out is required")
        }
        let excludedPIDs = Set((options["exclude"] ?? "").split(separator: ",").compactMap {
            pid_t($0)
        })
        let excluded = HAL.processObjects().filter {
            HAL.pid(ofProcess: $0).map(excludedPIDs.contains) == true
        }
        let deviceUID = options["device"] ?? AudioDevices.defaultUID(.output) ?? ""
        let seconds = Double(options["seconds"] ?? "5") ?? 5
        let description = CATapDescription(excludingProcesses: excluded, deviceUID: deviceUID, stream: 0)
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tapID = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &tapID), "Create process tap")
        defer {
            AudioHardwareDestroyProcessTap(tapID)
        }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mac Sound Mixer: monitor",
            kAudioAggregateDeviceUIDKey: TapEngine.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: deviceUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "Create aggregate")
        defer {
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        let capacity = Int(seconds * 96000)
        nonisolated(unsafe) let samples = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        nonisolated(unsafe) let count = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        count.pointee = 0
        defer {
            samples.deallocate()
            count.deallocate()
        }
        var ioProcID: AudioDeviceIOProcID?
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, nil) { _, input, _, _, _ in
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard let buffer = buffers.last, buffer.mNumberChannels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                    return
                }
                let channels = Int(buffer.mNumberChannels)
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.stride * channels)
                for frame in 0..<frames where count.pointee < capacity {
                    samples[count.pointee] = data[frame * channels]
                    count.pointee += 1
                }
            },
            "Create IOProc"
        )
        try check(AudioDeviceStart(aggregateID, ioProcID), "Start")
        print("monitoring \(deviceUID) at \(HAL.nominalSampleRate(aggregateID) ?? 0) Hz, excluding \(excluded)")
        fflush(stdout)
        Thread.sleep(forTimeInterval: seconds)
        AudioDeviceStop(aggregateID, ioProcID)
        if let ioProcID {
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        try Data(bytes: samples, count: count.pointee * MemoryLayout<Float>.stride).write(to: URL(fileURLWithPath: path))
        print("wrote \(count.pointee) samples to \(path)")
    }

    private static func permission() {
        print("status before: \(AudioCapturePermission.status().rawValue)")
        fflush(stdout)
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            AudioCapturePermission.request { isGranted in
                print("granted: \(isGranted)")
                semaphore.signal()
            }
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        print("status after: \(AudioCapturePermission.status().rawValue)")
    }

    private static func devices() {
        for device in HAL.deviceIDs() {
            print(
                "\(device)\t\(HAL.uid(ofDevice: device) ?? "?")\t\(HAL.name(ofObject: device) ?? "?")\tout:\(HAL.streams(device, scope: kAudioObjectPropertyScopeOutput).count)\tin:\(HAL.streams(device, scope: kAudioObjectPropertyScopeInput).count)\trate:\(HAL.nominalSampleRate(device) ?? 0)"
            )
        }
    }

    private static func processes() {
        for object in HAL.processObjects() {
            let pid = HAL.pid(ofProcess: object) ?? -1
            print("\(object)\tpid \(pid)\tout:\(HAL.isRunningOutput(object))\tin:\(HAL.isRunningInput(object))\t\(HAL.readString(object, kAudioProcessPropertyBundleID) ?? "")")
        }
    }

    /// Taps the given pids at a gain (optionally with an EQ, optionally routed to another device),
    /// then prints the engine's counters once a second.
    private static func tap(_ options: [String: String]) throws {
        let pids = (options["pids"] ?? "").split(separator: ",").compactMap {
            pid_t($0)
        }
        guard pids.contains(where: { HAL.processObject(forPID: $0) != nil }) else {
            throw SelfTestError("No Core Audio process objects for pids \(pids).")
        }
        let deviceUID = options["device"] ?? AudioDevices.defaultUID(.output) ?? ""
        let gain = Float(options["gain"] ?? "1") ?? 1
        let seconds = Int(options["seconds"] ?? "5") ?? 5
        let eqGains = (options["eq"] ?? "").split(separator: ",").compactMap {
            Double($0)
        }
        let control = RenderControl(gain: gain)
        if let frequency = Double(options["sine"] ?? "") {
            control.setSineCheck(frequency: frequency, sampleRate: HAL.device(forUID: deviceUID).flatMap(HAL.nominalSampleRate) ?? 48000)
        }
        let start = Date()
        let engine = try TapEngine(
            source: .processes(pids),
            deviceUID: deviceUID,
            name: "self-test",
            control: control
        )
        let equalizer = EqualizerSettings(isEnabled: !eqGains.isEmpty, bandGains: eqGains)
        let sampleRate = engine.currentSampleRate()
        control.update(gain: gain, coefficients: equalizer.coefficients(sampleRate: sampleRate))
        print("engine started in \(Int(Date().timeIntervalSince(start) * 1000)) ms; device \(deviceUID) at \(sampleRate) Hz; pids \(pids)")
        for second in stride(from: 1, through: seconds, by: 1) {
            Thread.sleep(forTimeInterval: 1)
            let stats = control.takeStats()
            print(String(
                format: "t=%d running=%d callbacks=%d frames=%d inRMS=%.4f outRMS=%.4f inPeak=%.4f outPeak=%.4f gaps=%d maxStep=%.4f sineResidual=%.6f rate=%.0f",
                second,
                engine.isRunning ? 1 : 0,
                stats.callbacks,
                stats.frames,
                stats.inputRMS,
                stats.outputRMS,
                stats.inputPeak,
                stats.outputPeak,
                stats.inputTimeGaps,
                stats.maxOutputStep,
                stats.maxSineResidual,
                engine.currentSampleRate()
            ))
            fflush(stdout)
        }
        engine.stop()
        print("done")
    }
}

struct SelfTestError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
