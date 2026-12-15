import Testing
@testable import MixerCore

struct EqualizerTests {
    @Test func peakingBandBoostsItsCenterFrequency() {
        let coefficients = BiquadCoefficients.peaking(frequency: 1000, gainDB: 6, q: 1.414, sampleRate: 48000)
        #expect(abs(coefficients.responseDB(at: 1000, sampleRate: 48000) - 6) < 0.01)
        #expect(abs(coefficients.responseDB(at: 100, sampleRate: 48000)) < 0.5)
    }

    @Test func bandAboveNyquistIsBypassed() {
        let settings = EqualizerSettings(isEnabled: true, bandGains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 6])
        #expect(settings.coefficients(sampleRate: 24000).last == .identity)
        #expect(settings.coefficients(sampleRate: 48000).last != .identity)
    }

    @Test func storedGainsAreNormalized() {
        let settings = EqualizerSettings(isEnabled: true, bandGains: [40, -40, .nan])
        #expect(settings.bandGains.count == EqualizerSettings.bandFrequencies.count)
        #expect(settings.bandGains.prefix(3) == [12, -12, 0])
    }
}
