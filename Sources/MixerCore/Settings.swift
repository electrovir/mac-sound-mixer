import Foundation

/// A volume slider's position and mute.
public struct VolumeSetting: Codable, Equatable, Sendable {
    /// From 0 to 1.
    public var level: Double
    public var isMuted: Bool

    public init(level: Double = 1, isMuted: Bool = false) {
        self.level = min(max(level.isFinite ? level : 1, 0), 1)
        self.isMuted = isMuted
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            level: try container.decodeIfPresent(Double.self, forKey: .level) ?? 1,
            isMuted: try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        )
    }

    /// Linear gain. Squared so the lower half of the slider stays usable: loudness is closer to
    /// logarithmic than linear.
    public var gain: Float {
        isMuted ? 0 : Float(level * level)
    }

    public var changesVolume: Bool {
        isMuted || level < 0.999
    }
}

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

    public var gain: Float {
        VolumeSetting(level: volume, isMuted: isMuted).gain
    }

    public var changesVolume: Bool {
        VolumeSetting(level: volume, isMuted: isMuted).changesVolume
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
    /// Keyed by output device UID. Applies only to a device with no volume of its own, such as most
    /// displays: the mixer scales the audio played to it instead.
    public var softwareVolumes: [String: VolumeSetting]

    public init(
        apps: [String: AppSettings] = [:],
        masterEqualizer: EqualizerSettings = .flat,
        pinnedApps: [AppIdentity] = [],
        soundEffectsFollowOutput: Bool = false,
        softwareVolumes: [String: VolumeSetting] = [:]
    ) {
        self.apps = apps
        self.masterEqualizer = masterEqualizer
        self.pinnedApps = pinnedApps
        self.soundEffectsFollowOutput = soundEffectsFollowOutput
        self.softwareVolumes = softwareVolumes
    }


    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            apps: try container.decodeIfPresent([String: AppSettings].self, forKey: .apps) ?? [:],
            masterEqualizer: try container.decodeIfPresent(EqualizerSettings.self, forKey: .masterEqualizer) ?? .flat,
            pinnedApps: try container.decodeIfPresent([AppIdentity].self, forKey: .pinnedApps) ?? [],
            soundEffectsFollowOutput: try container.decodeIfPresent(Bool.self, forKey: .soundEffectsFollowOutput) ?? false,
            softwareVolumes: try container.decodeIfPresent([String: VolumeSetting].self, forKey: .softwareVolumes) ?? [:]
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
