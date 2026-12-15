import Foundation
import Testing
@testable import MixerCore

struct EnginePlanTests {
    private static let speakers = "speakers"
    private static let headphones = "headphones"

    private static func app(_ key: String, pids: [pid_t], isRecording: Bool = false) -> AudioApp {
        AudioApp(
            identity: AppIdentity(key: key, name: key, bundlePath: nil),
            pids: pids,
            isPlaying: true,
            isRecording: isRecording
        )
    }

    private static func input(_ apps: [AudioApp], _ settings: MixerSettings) -> EnginePlan.Input {
        EnginePlan.Input(
            apps: apps,
            settings: settings,
            defaultOutputUID: speakers,
            outputUIDs: [speakers, headphones],
            generations: [:]
        )
    }

    @Test func untouchedAppsAreNeverTapped() {
        let settings = MixerSettings(apps: ["music": AppSettings(volume: 1, outputDeviceUID: Self.speakers)])
        #expect(EnginePlan.specs(Self.input([Self.app("music", pids: [5])], settings)).isEmpty)
    }

    @Test func keptAppKeepsItsEngineAtDefaultSettings() {
        var input = Self.input([Self.app("music", pids: [5])], MixerSettings())
        input.keptKeys = ["music"]
        input.generations = ["music": 3]
        #expect(EnginePlan.specs(input) == [
            "music": EngineSpec(
                source: .processes([5]),
                deviceUID: Self.speakers,
                name: "music",
                gain: 1,
                equalizer: .flat,
                generation: 3
            ),
        ])
    }

    @Test func keptAppInACallIsLeftAlone() {
        var input = Self.input([Self.app("meet", pids: [5], isRecording: true)], MixerSettings())
        input.keptKeys = ["meet"]
        #expect(EnginePlan.specs(input).isEmpty)
    }

    @Test func mutedAppIsTappedAtZeroGain() {
        let settings = MixerSettings(apps: ["music": AppSettings(isMuted: true)])
        #expect(EnginePlan.specs(Self.input([Self.app("music", pids: [5])], settings))["music"]?.gain == 0)
    }

    @Test func nothingIsTappedWithoutPidsOrADefaultOutput() {
        let settings = MixerSettings(
            apps: ["music": AppSettings(volume: 0.5)],
            masterEqualizer: EqualizerSettings(isEnabled: true, bandGains: [3])
        )
        #expect(EnginePlan.specs(Self.input([Self.app("music", pids: [])], settings)).keys.sorted() == [EnginePlan.masterKey])

        var input = Self.input([Self.app("music", pids: [5])], settings)
        input.defaultOutputUID = nil
        #expect(EnginePlan.specs(input).isEmpty)
    }

    @Test func inactiveMasterEqualizerAddsNoEngine() {
        let flat = MixerSettings(masterEqualizer: EqualizerSettings(isEnabled: true))
        let disabled = MixerSettings(masterEqualizer: EqualizerSettings(isEnabled: false, bandGains: [3]))
        #expect(EnginePlan.specs(Self.input([Self.app("music", pids: [5])], flat)).isEmpty)
        #expect(EnginePlan.specs(Self.input([Self.app("music", pids: [5])], disabled)).isEmpty)
    }

    @Test func routedAppFallsBackToDefaultWhenItsDeviceIsGone() {
        let settings = MixerSettings(apps: ["music": AppSettings(outputDeviceUID: "unplugged")])
        #expect(EnginePlan.specs(Self.input([Self.app("music", pids: [5])], settings)).isEmpty)

        let routed = MixerSettings(apps: ["music": AppSettings(outputDeviceUID: Self.headphones)])
        let specs = EnginePlan.specs(Self.input([Self.app("music", pids: [7, 5])], routed))
        #expect(specs["music"]?.deviceUID == Self.headphones)
        #expect(specs["music"]?.source == .processes([5, 7]))
    }

    @Test func masterEqualizerSkipsOwnAudioTappedAppsAndCalls() {
        let settings = MixerSettings(
            apps: ["music": AppSettings(volume: 0.5)],
            masterEqualizer: EqualizerSettings(isEnabled: true, bandGains: [3])
        )
        let specs = EnginePlan.specs(Self.input(
            [
                Self.app("music", pids: [5]),
                Self.app("browser", pids: [6]),
                Self.app("meet", pids: [8, 9], isRecording: true),
            ],
            settings
        ))
        #expect(specs[EnginePlan.masterKey] == EngineSpec(
            source: .deviceExcluding([5, 8, 9]),
            deviceUID: Self.speakers,
            name: "All audio",
            gain: 1,
            equalizer: settings.masterEqualizer,
            generation: 0
        ))
        #expect(specs["music"]?.equalizer == settings.masterEqualizer)
        #expect(specs["browser"] == nil)
    }
}
