import Foundation

/// A 10-band graphic equalizer setting. Each band is a peaking filter one octave wide.
public struct EqualizerSettings: Codable, Equatable, Sendable {
    public static let bandFrequencies: [Double] = [
        32,
        64,
        125,
        250,
        500,
        1000,
        2000,
        4000,
        8000,
        16000,
    ]
    public static let maxBandGain: Double = 12

    public var isEnabled: Bool
    /// Gain in dB for each of `bandFrequencies`, clamped to ±`maxBandGain`.
    public var bandGains: [Double] {
        didSet {
            bandGains = Self.normalized(bandGains)
        }
    }

    public init(isEnabled: Bool = false, bandGains: [Double] = Self.flatGains) {
        self.isEnabled = isEnabled
        self.bandGains = Self.normalized(bandGains)
    }

    public static let flatGains = [Double](repeating: 0, count: bandFrequencies.count)
    public static let flat = EqualizerSettings()

    /// Whether the equalizer changes the sound at all.
    public var isActive: Bool {
        isEnabled && bandGains.contains { $0 != 0 }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            bandGains: try container.decodeIfPresent([Double].self, forKey: .bandGains) ?? Self.flatGains
        )
    }

    /// Pads or truncates to the band count and clamps each gain, so stored settings from any
    /// version decode into a usable value.
    static func normalized(_ gains: [Double]) -> [Double] {
        bandFrequencies.indices.map { index in
            let gain = index < gains.count ? gains[index] : 0
            return gain.isFinite ? min(max(gain, -maxBandGain), maxBandGain) : 0
        }
    }
}

/// Normalized biquad coefficients (a0 divided out).
public struct BiquadCoefficients: Equatable, Sendable {
    public var b0: Float
    public var b1: Float
    public var b2: Float
    public var a1: Float
    public var a2: Float

    public static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// Peaking EQ from Robert Bristow-Johnson's Audio EQ Cookbook.
    public static func peaking(frequency: Double, gainDB: Double, q: Double, sampleRate: Double) -> Self {
        /**
         * Bands at or close to Nyquist are bypassed: a low sample rate can't carry them (Bluetooth
         * hands-free runs at 16 or 24 kHz).
         */
        guard gainDB != 0, frequency < sampleRate * 0.45 else {
            return .identity
        }
        let amplitude = pow(10, gainDB / 40)
        let omega = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(omega) / (2 * q)
        let cosine = cos(omega)
        let a0 = 1 + alpha / amplitude
        return BiquadCoefficients(
            b0: Float((1 + alpha * amplitude) / a0),
            b1: Float(-2 * cosine / a0),
            b2: Float((1 - alpha * amplitude) / a0),
            a1: Float(-2 * cosine / a0),
            a2: Float((1 - alpha / amplitude) / a0)
        )
    }

    /// Magnitude response in dB at `frequency`.
    public func responseDB(at frequency: Double, sampleRate: Double) -> Double {
        let omega = 2 * Double.pi * frequency / sampleRate
        let real1 = cos(omega)
        let imaginary1 = -sin(omega)
        let real2 = cos(2 * omega)
        let imaginary2 = -sin(2 * omega)
        let numeratorReal = Double(b0) + Double(b1) * real1 + Double(b2) * real2
        let numeratorImaginary = Double(b1) * imaginary1 + Double(b2) * imaginary2
        let denominatorReal = 1 + Double(a1) * real1 + Double(a2) * real2
        let denominatorImaginary = Double(a1) * imaginary1 + Double(a2) * imaginary2
        let numerator = numeratorReal * numeratorReal + numeratorImaginary * numeratorImaginary
        let denominator = denominatorReal * denominatorReal + denominatorImaginary * denominatorImaginary
        return 10 * log10(numerator / denominator)
    }
}

extension EqualizerSettings {
    /** One-octave bandwidth. */
    static let bandQ = 1.414

    /// Coefficients for every band, with `identity` for bands that are off.
    public func coefficients(sampleRate: Double) -> [BiquadCoefficients] {
        guard isActive else {
            return Self.bandFrequencies.map { _ in
                .identity
            }
        }
        return Self.bandFrequencies.indices.map { index in
            BiquadCoefficients.peaking(
                frequency: Self.bandFrequencies[index],
                gainDB: bandGains[index],
                q: Self.bandQ,
                sampleRate: sampleRate
            )
        }
    }
}
