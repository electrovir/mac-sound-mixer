import Foundation
import Testing
@testable import MixerCore

struct SettingsTests {
    @Test func missingFieldsDecodeToDefaults() throws {
        let empty = Data("{}".utf8)
        #expect(try JSONDecoder().decode(AppSettings.self, from: empty) == AppSettings())
        #expect(try JSONDecoder().decode(MixerSettings.self, from: empty) == MixerSettings())
        #expect(try JSONDecoder().decode(EqualizerSettings.self, from: empty) == .flat)
        #expect(try JSONDecoder().decode(VolumeSetting.self, from: empty) == VolumeSetting())
    }

    @Test func volumeIsClampedToTheSlider() {
        #expect(AppSettings(volume: 7).volume == 1)
        #expect(AppSettings(volume: -1).volume == 0)
        #expect(AppSettings(volume: .nan).volume == 1)
        #expect(VolumeSetting(level: 7).level == 1)
    }

    @Test func gainFollowsTheSliderSquared() {
        #expect(AppSettings(volume: 0.5).gain == 0.25)
        #expect(AppSettings(volume: 0.5, isMuted: true).gain == 0)
        #expect(!AppSettings().changesVolume)
        #expect(AppSettings(volume: 0.9).changesVolume)
        #expect(AppSettings(isMuted: true).changesVolume)
    }

    @Test func everyFieldSurvivesSaving() throws {
        let suiteName = "SettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let settings = MixerSettings(
            apps: ["music": AppSettings(volume: 0.5, isMuted: true, outputDeviceUID: "headphones")],
            masterEqualizer: EqualizerSettings(isEnabled: true, bandGains: [3, -2]),
            pinnedApps: [AppIdentity(key: "music", name: "Music", bundlePath: "/System/Applications/Music.app")],
            soundEffectsFollowOutput: true,
            softwareVolumes: ["display": VolumeSetting(level: 0.5, isMuted: true)]
        )
        settings.save(to: defaults)
        #expect(MixerSettings.load(from: defaults) == settings)
    }

    @Test func unreadableSettingsLoadAsDefaults() throws {
        let suiteName = "SettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        defaults.set(Data("not json".utf8), forKey: MixerSettings.defaultsKey)
        #expect(MixerSettings.load(from: defaults) == MixerSettings())
    }
}
