import Foundation
import Testing
@testable import MixerCore

struct EngineHostTests {
    private static let spec = EngineSpec(
        source: .processes([5]),
        deviceUID: "speakers",
        name: "music",
        gain: 1,
        equalizer: .flat,
        generation: 0
    )

    @Test func parameterChangesUpdateTheRunningEngine() {
        var changed = Self.spec
        changed.gain = 0.5
        changed.equalizer = EqualizerSettings(isEnabled: true, bandGains: [3])
        changed.name = "renamed"
        changed.source = .processes([5, 6])
        #expect(!changed.needsRebuild(from: Self.spec))
    }

    @Test func deviceGenerationOrKindChangesRebuild() {
        var device = Self.spec
        device.deviceUID = "headphones"
        var generation = Self.spec
        generation.generation = 1
        var kind = Self.spec
        kind.source = .deviceExcluding([5])
        #expect([device, generation, kind].allSatisfy { $0.needsRebuild(from: Self.spec) })
    }

    @Test func dueRetriesBuildAppEnginesBeforeTheAllAudioEngine() {
        let now = Date()
        var allAudio = Self.spec
        allAudio.source = .deviceExcluding([5])
        let failed = [
            "all": EngineHost.FailedAttempt(spec: allAudio, retryAt: now),
            "music": EngineHost.FailedAttempt(spec: Self.spec, retryAt: now.addingTimeInterval(-1)),
            "later": EngineHost.FailedAttempt(spec: Self.spec, retryAt: now.addingTimeInterval(1)),
        ]
        #expect(EngineHost.dueRetries(failed, now: now).map(\.key) == ["music", "all"])
    }
}
