import Foundation
import Testing
@testable import MixerCore

struct EqualizerPresetTests {
    @Test func presetsSurviveSettingsNormalizationAndSaving() throws {
        for preset in EqualizerPreset.all {
            let settings = EqualizerSettings(isEnabled: true, bandGains: preset.bandGains)
            let decoded = try JSONDecoder().decode(EqualizerSettings.self, from: JSONEncoder().encode(settings))
            #expect(EqualizerPreset.matching(decoded.bandGains)?.name == preset.name)
        }
    }
}
