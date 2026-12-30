import CoreAudio
import Foundation
import os

/// Everything one engine should be doing. `EngineHost` makes the running engines match.
public struct EngineSpec: Codable, Equatable, Sendable {
    public var source: TapSource
    public var deviceUID: String
    public var name: String
    public var gain: Float
    /// The all-audio equalizer. An app with its own engine is left out of the all-audio tap, so its
    /// engine applies it instead.
    public var equalizer: EqualizerSettings
    /// Bumping this rebuilds the engine. The mixer does so after an app goes quiet: a fresh engine
    /// waits for audio before running the output device, while one that has already started keeps
    /// the device (and a sleep-preventing power assertion) running.
    public var generation: Int

    public init(
        source: TapSource,
        deviceUID: String,
        name: String,
        gain: Float,
        equalizer: EqualizerSettings,
        generation: Int
    ) {
        self.source = source
        self.deviceUID = deviceUID
        self.name = name
        self.gain = gain
        self.equalizer = equalizer
        self.generation = generation
    }

    func needsRebuild(from running: EngineSpec) -> Bool {
        deviceUID != running.deviceUID
            || generation != running.generation
            || source.isDeviceWide != running.source.isDeviceWide
    }
}

/// Owns the tap engines and changes them on its own serial queue, so a slow Core Audio call (the
/// first tap can wait seconds on the permission prompt) never stalls the menu bar UI. Callers hand
/// it the full desired state; it coalesces rapid updates and only acts on the latest one.
public final class EngineHost: @unchecked Sendable {
    private struct Running {
        let engine: TapEngine
        var spec: EngineSpec
        var appliedSampleRate: Double
    }

    struct FailedAttempt {
        let spec: EngineSpec
        let retryAt: Date
    }

    /** Transient failures (such as a device reconnecting after coreaudiod restarts) are retried. */
    static let retryDelay: TimeInterval = 5

    private let queue = DispatchQueue(label: "com.electrovir.mac-sound-mixer.engines", qos: .userInitiated)
    private let pending = OSAllocatedUnfairLock<[String: EngineSpec]?>(initialState: nil)
    /** Queue only. */
    private var running: [String: Running] = [:]
    /** Queue only. A spec that failed is retried after `retryDelay`, or right away if it changes. */
    private var failed: [String: FailedAttempt] = [:]
    private var maintenanceTimer: DispatchSourceTimer?

    /// Called on the main queue with an error message per engine key, `nil` once it works.
    private let onError: @MainActor @Sendable (String, String?) -> Void

    public init(onError: @escaping @MainActor @Sendable (String, String?) -> Void) {
        self.onError = onError
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            self?.followSampleRates()
            self?.retryFailed()
        }
        timer.resume()
        maintenanceTimer = timer
    }

    deinit {
        maintenanceTimer?.cancel()
    }

    public func apply(_ specs: [String: EngineSpec]) {
        let isScheduled = pending.withLock { state in
            let wasScheduled = state != nil
            state = specs
            return wasScheduled
        }
        if !isScheduled {
            queue.async { [weak self] in
                self?.reconcile()
            }
        }
    }

    /// Tears every engine down and waits for it, so the apps play normally before this returns.
    public func stopAll() {
        pending.withLock {
            $0 = nil
        }
        queue.sync {
            for (_, item) in running {
                item.engine.stop()
            }
            running.removeAll()
            failed.removeAll()
        }
    }

    /// After coreaudiod restarts, every tap and aggregate is already gone. Forget them without
    /// destroying, since their ids may now belong to other objects.
    public func forgetAll() {
        queue.async { [self] in
            for (_, item) in running {
                item.engine.abandon()
            }
            running.removeAll()
            failed.removeAll()
        }
    }

    /// Counters of each running engine, for diagnostics.
    public func takeStats() -> [String: RenderStats] {
        queue.sync {
            running.mapValues {
                $0.engine.control.takeStats()
            }
        }
    }

    private func reconcile() {
        guard let specs = pending.withLock({ state -> [String: EngineSpec]? in
            defer {
                state = nil
            }
            return state
        }) else {
            return
        }
        for key in running.keys where specs[key] == nil {
            running[key]?.engine.stop()
            running[key] = nil
        }
        for key in failed.keys where specs[key] == nil {
            failed[key] = nil
            report(key, nil)
        }
        for (key, spec) in Self.buildOrder(specs) {
            if var current = running[key], !spec.needsRebuild(from: current.spec) {
                do {
                    try current.engine.updateSource(spec.source)
                } catch {
                    rebuild(key, spec)
                    continue
                }
                if current.spec != spec {
                    current.spec = spec
                    current.appliedSampleRate = Self.applyParameters(spec, to: current.engine)
                    running[key] = current
                }
                if failed.removeValue(forKey: key) != nil {
                    report(key, nil)
                }
                continue
            }
            if failed[key]?.spec == spec {
                continue
            }
            rebuild(key, spec)
        }
    }

    /// Builds the new engine before stopping the old one, so the app never plays unprocessed (at
    /// full volume, or on the wrong device) in between.
    private func rebuild(_ key: String, _ spec: EngineSpec) {
        do {
            let engine = try TapEngine(
                source: spec.source,
                deviceUID: spec.deviceUID,
                name: spec.name,
                control: RenderControl(gain: spec.gain)
            )
            let sampleRate = Self.applyParameters(spec, to: engine)
            running[key]?.engine.stop()
            running[key] = Running(engine: engine, spec: spec, appliedSampleRate: sampleRate)
            if failed.removeValue(forKey: key) != nil {
                report(key, nil)
            }
        } catch {
            failed[key] = FailedAttempt(spec: spec, retryAt: Date(timeIntervalSinceNow: Self.retryDelay))
            /** An engine left on an old device would keep sending the app there. */
            if let old = running[key], old.spec.deviceUID != spec.deviceUID {
                old.engine.stop()
                running[key] = nil
            }
            report(key, "\(error)")
        }
    }

    private func retryFailed() {
        for (key, spec) in Self.dueRetries(failed, now: Date()) {
            rebuild(key, spec)
        }
    }

    /// An app's own engine has to tap it before the all-audio tap lets it go, or the app plays
    /// unprocessed in between.
    static func buildOrder(_ specs: [String: EngineSpec]) -> [(key: String, value: EngineSpec)] {
        specs.sorted {
            !$0.value.source.isDeviceWide && $1.value.source.isDeviceWide
        }
    }

    /// The failed specs whose retry time has come, in build order.
    static func dueRetries(_ failed: [String: FailedAttempt], now: Date) -> [(key: String, value: EngineSpec)] {
        buildOrder(failed.filter { now >= $0.value.retryAt }.mapValues(\.spec))
    }

    private static func applyParameters(_ spec: EngineSpec, to engine: TapEngine) -> Double {
        let sampleRate = engine.currentSampleRate()
        engine.control.update(
            gain: spec.gain,
            coefficients: spec.equalizer.coefficients(sampleRate: sampleRate)
        )
        return sampleRate
    }

    /**
     * EQ coefficients depend on the sample rate, and a Bluetooth headset drops to 16 or 24 kHz
     * when its microphone turns on.
     */
    private func followSampleRates() {
        for (key, item) in running {
            let sampleRate = item.engine.currentSampleRate()
            if sampleRate != item.appliedSampleRate {
                running[key]?.appliedSampleRate = Self.applyParameters(item.spec, to: item.engine)
            }
        }
    }

    private func report(_ key: String, _ message: String?) {
        let onError = onError
        DispatchQueue.main.async {
            onError(key, message)
        }
    }
}
