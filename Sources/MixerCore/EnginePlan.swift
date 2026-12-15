import CoreAudio
import Foundation

/// One app's Core Audio processes right now.
public struct AudioApp: Identifiable, Equatable, Sendable {
    public let identity: AppIdentity
    public var pids: [pid_t]
    public var isPlaying: Bool
    /// Any of its processes is recording. Together with `isPlaying`, that is almost always a call.
    public var isRecording: Bool

    public var id: String {
        identity.key
    }
}

/// Decides which engines should exist. Pure, so the rules can be tested without audio hardware.
public enum EnginePlan {
    public static let masterKey = "*master*"

    public struct Input: Sendable {
        public var apps: [AudioApp]
        public var settings: MixerSettings
        public var defaultOutputUID: String?
        public var outputUIDs: Set<String>
        /// Per engine key; see `EngineSpec.generation`.
        public var generations: [String: Int]
        /// Apps that keep their engine even with default settings, unless they are in a call.
        /// Starting or stopping an engine moves the app's audio between its own path and the
        /// tap's, which differ in latency, so each switch clicks; keeping the engine while the app
        /// plays makes dragging a slider back to 100% click-free.
        public var keptKeys: Set<String>

        public init(
            apps: [AudioApp],
            settings: MixerSettings,
            defaultOutputUID: String?,
            outputUIDs: Set<String>,
            generations: [String: Int],
            keptKeys: Set<String> = []
        ) {
            self.apps = apps
            self.settings = settings
            self.defaultOutputUID = defaultOutputUID
            self.outputUIDs = outputUIDs
            self.generations = generations
            self.keptKeys = keptKeys
        }
    }

    /// The device an app should play on: its chosen device while that is connected, else the default.
    public static func targetDeviceUID(for settings: AppSettings, input: Input) -> String? {
        if let chosen = settings.outputDeviceUID, input.outputUIDs.contains(chosen) {
            return chosen
        }
        return input.defaultOutputUID
    }

    /// Whether an app's settings need a tap. An app the user has not changed is not tapped (apart
    /// from `Input.keptKeys`), so it plays exactly as it would without this app (calls included).
    public static func needsEngine(_ settings: AppSettings, input: Input) -> Bool {
        settings.changesVolume
            || targetDeviceUID(for: settings, input: input) != input.defaultOutputUID
    }

    public static func specs(_ input: Input) -> [String: EngineSpec] {
        var result: [String: EngineSpec] = [:]
        let masterEqualizer = input.settings.masterEqualizer.isActive ? input.settings.masterEqualizer : .flat
        for app in input.apps where !app.pids.isEmpty {
            let settings = input.settings.apps[app.identity.key] ?? AppSettings()
            guard
                needsEngine(settings, input: input) || (input.keptKeys.contains(app.identity.key) && !isCall(app)),
                let deviceUID = targetDeviceUID(for: settings, input: input)
            else {
                continue
            }
            result[app.identity.key] = EngineSpec(
                source: .processes(app.pids.sorted()),
                deviceUID: deviceUID,
                name: app.identity.name,
                gain: settings.gain,
                equalizer: masterEqualizer,
                generation: input.generations[app.identity.key] ?? 0
            )
        }
        if masterEqualizer.isActive, let defaultOutputUID = input.defaultOutputUID {
            /**
             * Apps with their own engine are muted at the source and already get the master EQ
             * in that engine. Calls are left alone: tapping call audio has silenced calls in
             * other tap-based mixers (FineTune issue #113).
             */
            let excluded = input.apps.filter {
                result[$0.identity.key] != nil || isCall($0)
            }.flatMap(\.pids)
            result[masterKey] = EngineSpec(
                source: .deviceExcluding(Array(Set(excluded)).sorted()),
                deviceUID: defaultOutputUID,
                name: "All audio",
                gain: 1,
                equalizer: masterEqualizer,
                generation: input.generations[masterKey] ?? 0
            )
        }
        return result
    }

    public static func isCall(_ app: AudioApp) -> Bool {
        app.isRecording || app.identity == AppIdentityResolver.faceTime
    }
}
