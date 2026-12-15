import Foundation
import Testing
@testable import MixerCore

struct EngineProcessTests {
    @Test func commandsSurviveThePipe() throws {
        let specs = [
            "music": EngineSpec(
                source: .processes([5, 7]),
                deviceUID: "headphones",
                name: "Music",
                gain: 0.25,
                equalizer: EqualizerSettings(isEnabled: true, bandGains: [3]),
                generation: 2
            ),
            EnginePlan.masterKey: EngineSpec(
                source: .deviceExcluding([5]),
                deviceUID: "speakers",
                name: "All audio",
                gain: 1,
                equalizer: .flat,
                generation: 0
            ),
        ]
        let decoded = try JSONDecoder().decode(EngineCommand.self, from: JSONEncoder().encode(EngineCommand.apply(specs)))
        guard case let .apply(decodedSpecs) = decoded else {
            Issue.record("Decoded \(decoded)")
            return
        }
        #expect(decodedSpecs == specs)

        let forget = try JSONDecoder().decode(EngineCommand.self, from: JSONEncoder().encode(EngineCommand.forgetAll))
        guard case .forgetAll = forget else {
            Issue.record("Decoded \(forget)")
            return
        }
    }
}
