import Foundation

/// What the user set for one app. The defaults leave the app untouched.
public struct AppSettings: Codable, Equatable, Sendable {
    /// Slider position from 0 to 1.
    public var volume: Double
    public var isMuted: Bool
    /// Plays the app on this device instead of the system default output. `nil` follows the default.
    public var outputDeviceUID: String?

    public init(
        volume: Double = 1,
        isMuted: Bool = false,
        outputDeviceUID: String? = nil
    ) {
        self.volume = min(max(volume.isFinite ? volume : 1, 0), 1)
        self.isMuted = isMuted
        self.outputDeviceUID = outputDeviceUID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            volume: try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1,
            isMuted: try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false,
            outputDeviceUID: try container.decodeIfPresent(String.self, forKey: .outputDeviceUID)
        )
    }

    /// Linear gain. Squared so the lower half of the slider stays usable: loudness is closer to
    /// logarithmic than linear.
    public var gain: Float {
        isMuted ? 0 : Float(volume * volume)
    }

    public var changesVolume: Bool {
        isMuted || volume < 0.999
    }
}

public struct MixerSettings: Codable, Equatable, Sendable {
    /// Keyed by `AppIdentity.key`.
    public var apps: [String: AppSettings]
    /// Applied to all audio.
    public var masterEqualizer: EqualizerSettings
    /// Listed even while they play nothing or aren't running.
    public var pinnedApps: [AppIdentity]
    public var soundEffectsFollowOutput: Bool

    public init(
        apps: [String: AppSettings] = [:],
        masterEqualizer: EqualizerSettings = .flat,
        pinnedApps: [AppIdentity] = [],
        soundEffectsFollowOutput: Bool = false
    ) {
        self.apps = apps
        self.masterEqualizer = masterEqualizer
        self.pinnedApps = pinnedApps
        self.soundEffectsFollowOutput = soundEffectsFollowOutput
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            apps: try container.decodeIfPresent([String: AppSettings].self, forKey: .apps) ?? [:],
            masterEqualizer: try container.decodeIfPresent(EqualizerSettings.self, forKey: .masterEqualizer) ?? .flat,
            pinnedApps: try container.decodeIfPresent([AppIdentity].self, forKey: .pinnedApps) ?? [],
            soundEffectsFollowOutput: try container.decodeIfPresent(Bool.self, forKey: .soundEffectsFollowOutput) ?? false
        )
    }

    static let defaultsKey = "mixerSettings.v1"

    public static func load(from defaults: UserDefaults = .standard) -> MixerSettings {
        guard
            let data = defaults.data(forKey: defaultsKey),
            let settings = try? JSONDecoder().decode(MixerSettings.self, from: data)
        else {
            return MixerSettings()
        }
        return settings
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
