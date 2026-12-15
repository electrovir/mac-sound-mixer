/// A named equalizer curve. The built-in list matches the presets of Apple's Music app, which
/// uses the same ten bands.
public struct EqualizerPreset: Identifiable, Sendable {
    public let name: String
    /// Gain in dB for each of `EqualizerSettings.bandFrequencies`.
    public let bandGains: [Double]

    public var id: String {
        name
    }

    /// The preset whose gains these are, if any.
    public static func matching(_ bandGains: [Double]) -> EqualizerPreset? {
        all.first {
            $0.bandGains == bandGains
        }
    }

    public static let all: [EqualizerPreset] = [
        EqualizerPreset(name: "Acoustic", bandGains: [5.0, 4.9, 3.95, 1.05, 2.15, 1.75, 3.5, 4.1, 3.55, 2.15]),
        EqualizerPreset(name: "Classical", bandGains: [4.75, 3.75, 3.0, 2.5, -1.5, -1.5, 0.0, 2.25, 3.25, 3.75]),
        EqualizerPreset(name: "Dance", bandGains: [3.57, 6.55, 4.99, 0.0, 1.92, 3.65, 5.15, 4.54, 3.59, 0.0]),
        EqualizerPreset(name: "Deep", bandGains: [4.95, 3.55, 1.75, 1.0, 2.85, 2.5, 1.45, -2.15, -3.55, -4.6]),
        EqualizerPreset(name: "Electronic", bandGains: [4.25, 3.8, 1.2, 0.0, -2.15, 2.25, 0.85, 1.25, 3.95, 4.8]),
        EqualizerPreset(name: "Flat", bandGains: [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
        EqualizerPreset(name: "Hip-Hop", bandGains: [5.0, 4.25, 1.5, 3.0, -1.0, -1.0, 1.5, -0.5, 2.0, 3.0]),
        EqualizerPreset(name: "Increase Bass", bandGains: [5.5, 4.25, 3.5, 2.5, 1.25, 0.0, 0.0, 0.0, 0.0, 0.0]),
        EqualizerPreset(name: "Increase Treble", bandGains: [0.0, 0.0, 0.0, 0.0, 0.0, 1.25, 2.5, 3.5, 4.25, 5.5]),
        EqualizerPreset(name: "Increase Vocals", bandGains: [-1.5, -3.0, -3.0, 1.5, 3.75, 3.75, 3.0, 1.5, 0.0, -1.5]),
        EqualizerPreset(name: "Jazz", bandGains: [4.0, 3.0, 1.5, 2.25, -1.5, -1.5, 0.0, 1.5, 3.0, 3.75]),
        EqualizerPreset(name: "Latin", bandGains: [4.5, 3.0, 0.0, 0.0, -1.5, -1.5, -1.5, 0.0, 3.0, 4.5]),
        EqualizerPreset(name: "Loudness", bandGains: [6.0, 4.0, 0.0, 0.0, -2.0, 0.0, -1.0, -5.0, 5.0, 1.0]),
        EqualizerPreset(name: "Lounge", bandGains: [-3.0, -1.5, -0.5, 1.5, 4.0, 2.5, 0.0, -1.5, 2.0, 1.0]),
        EqualizerPreset(name: "Piano", bandGains: [3.0, 2.0, 0.0, 2.5, 3.0, 1.5, 3.5, 4.5, 3.0, 3.5]),
        EqualizerPreset(name: "Pop", bandGains: [-1.5, -1.0, 0.0, 2.0, 4.0, 4.0, 2.0, 0.0, -1.0, -1.5]),
        EqualizerPreset(name: "R&B", bandGains: [2.62, 6.92, 5.65, 1.33, -2.19, -1.5, 2.32, 2.65, 3.0, 3.75]),
        EqualizerPreset(name: "Reduce Bass", bandGains: [-5.5, -4.25, -3.5, -2.5, -1.25, 0.0, 0.0, 0.0, 0.0, 0.0]),
        EqualizerPreset(name: "Reduce Treble", bandGains: [0.0, 0.0, 0.0, 0.0, 0.0, -1.25, -2.5, -3.5, -4.25, -5.5]),
        EqualizerPreset(name: "Rock", bandGains: [5.0, 4.0, 3.0, 1.5, -0.5, -1.0, 0.5, 2.5, 3.5, 4.5]),
        EqualizerPreset(name: "Small Speakers", bandGains: [5.5, 4.25, 3.5, 2.5, 1.25, 0.0, -1.25, -2.5, -3.5, -4.25]),
        EqualizerPreset(name: "Spoken Word", bandGains: [-3.46, -0.47, 0.0, 0.69, 3.46, 4.61, 4.84, 4.28, 2.54, 0.0]),
    ]
}
