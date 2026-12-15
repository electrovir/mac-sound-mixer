import CoreAudio
import Foundation
import os

/// Counters the IO thread updates for diagnostics and self-tests. Plain fields on purpose: the IO
/// thread must not lock, and a torn read only skews a number nobody acts on in real time.
public struct RenderStats: Sendable {
    public var callbacks = 0
    public var frames = 0
    public var inputSumSquares: Double = 0
    public var outputSumSquares: Double = 0
    public var inputPeak: Float = 0
    public var outputPeak: Float = 0
    /// Callbacks whose input sample time did not continue from the previous callback: the HAL
    /// skipped or repeated audio, which is audible as a click.
    public var inputTimeGaps = 0
    /// Largest difference between two consecutive output samples on one channel. For a test sine
    /// this bounds how much the waveform can jump, so a click shows up as an outlier.
    public var maxOutputStep: Float = 0
    /// Largest deviation of the left output channel from a pure sine at the frequency set with
    /// `RenderControl.setSineCheck`. A pure sine satisfies `x[n+1] = 2cos(ω)x[n] - x[n-1]`, so a
    /// dropped, repeated, or mangled sample leaves a residual even when it is too small to show up
    /// in `maxOutputStep`. Includes the start of the signal, so ignore the first second.
    public var maxSineResidual: Float = 0

    public var inputRMS: Double {
        frames > 0 ? (inputSumSquares / Double(frames * 2)).squareRoot() : 0
    }

    public var outputRMS: Double {
        frames > 0 ? (outputSumSquares / Double(frames * 2)).squareRoot() : 0
    }
}

/// The gain and equalizer one engine applies, shared between the control thread and the real-time
/// IO thread. The control thread writes under a lock; the IO thread only ever *tries* the lock and
/// keeps its previous parameters when the lock is busy, so it never blocks.
public final class RenderControl: @unchecked Sendable {
    static let bandCount = EqualizerSettings.bandFrequencies.count
    static let channelCount = 2
    /** Each band's biquad keeps two values per channel. */
    static let bandStateCount = channelCount * 2
    static let stateCount = bandCount * bandStateCount
    /** Switching filters abruptly clicks, so the old chain fades into the new one over this many frames. */
    static let crossfadeFrames = 1024

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let pendingCoefficients: UnsafeMutablePointer<BiquadCoefficients>
    private var pendingGain: Float
    private var pendingVersion: UInt64 = 1

    /** IO thread only. */
    private let activeCoefficients: UnsafeMutablePointer<BiquadCoefficients>
    private let activeBands: UnsafeMutablePointer<Bool>
    private let filterState: UnsafeMutablePointer<Float>
    /** The chain being faded out, with its own copy of the filter state. */
    private let previousCoefficients: UnsafeMutablePointer<BiquadCoefficients>
    private let previousBands: UnsafeMutablePointer<Bool>
    private let previousFilterState: UnsafeMutablePointer<Float>
    /** Frames left in the crossfade, 0 when there is none. */
    private var crossfadeRemaining = 0
    private var activeVersion: UInt64 = 0
    private var targetGain: Float
    private var currentGain: Float
    private var lastInputSampleTime: Double = -1
    private var lastOutput: (Float, Float) = (0, 0)
    private var isAnyBandActive = false

    private let statsPointer: UnsafeMutablePointer<RenderStats>
    private var sineCheckFactor: Float = 0
    private var sineHistory: (Float, Float) = (0, 0)

    public init(gain: Float) {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        pendingCoefficients = .allocate(capacity: Self.bandCount)
        pendingCoefficients.initialize(repeating: .identity, count: Self.bandCount)
        activeCoefficients = .allocate(capacity: Self.bandCount)
        activeCoefficients.initialize(repeating: .identity, count: Self.bandCount)
        activeBands = .allocate(capacity: Self.bandCount)
        activeBands.initialize(repeating: false, count: Self.bandCount)
        filterState = .allocate(capacity: Self.stateCount)
        filterState.initialize(repeating: 0, count: Self.stateCount)
        previousCoefficients = .allocate(capacity: Self.bandCount)
        previousCoefficients.initialize(repeating: .identity, count: Self.bandCount)
        previousBands = .allocate(capacity: Self.bandCount)
        previousBands.initialize(repeating: false, count: Self.bandCount)
        previousFilterState = .allocate(capacity: Self.stateCount)
        previousFilterState.initialize(repeating: 0, count: Self.stateCount)
        statsPointer = .allocate(capacity: 1)
        statsPointer.initialize(to: RenderStats())
        pendingGain = gain
        targetGain = gain
        currentGain = gain
    }

    deinit {
        lock.deallocate()
        pendingCoefficients.deallocate()
        activeCoefficients.deallocate()
        activeBands.deallocate()
        filterState.deallocate()
        previousCoefficients.deallocate()
        previousBands.deallocate()
        previousFilterState.deallocate()
        statsPointer.deallocate()
    }

    /// Control thread: publish new parameters for the IO thread to pick up on its next callback.
    public func update(gain: Float, coefficients: [BiquadCoefficients]) {
        os_unfair_lock_lock(lock)
        pendingGain = gain
        for index in 0..<Self.bandCount {
            pendingCoefficients[index] = index < coefficients.count ? coefficients[index] : .identity
        }
        pendingVersion &+= 1
        os_unfair_lock_unlock(lock)
    }

    /// Enables `RenderStats.maxSineResidual` for a test sine. Call before the engine starts.
    public func setSineCheck(frequency: Double, sampleRate: Double) {
        sineCheckFactor = Float(2 * cos(2 * Double.pi * frequency / sampleRate))
    }

    /// A snapshot of the IO thread's counters, then resets them.
    public func takeStats() -> RenderStats {
        let stats = statsPointer.pointee
        statsPointer.pointee = RenderStats()
        return stats
    }

    private func pickUpParameters() {
        /**
         * Starting a new crossfade mid-way would drop the chain still fading out, a jump in the
         * output. A pending change waits for the current crossfade to finish instead.
         */
        guard crossfadeRemaining == 0, os_unfair_lock_trylock(lock) else {
            return
        }
        if pendingVersion != activeVersion {
            activeVersion = pendingVersion
            targetGain = pendingGain
            let wasAnyBandActive = isAnyBandActive
            previousCoefficients.update(from: activeCoefficients, count: Self.bandCount)
            previousBands.update(from: activeBands, count: Self.bandCount)
            previousFilterState.update(from: filterState, count: Self.stateCount)
            isAnyBandActive = false
            for index in 0..<Self.bandCount {
                let coefficients = pendingCoefficients[index]
                activeCoefficients[index] = coefficients
                activeBands[index] = coefficients != .identity
                if activeBands[index] {
                    isAnyBandActive = true
                } else {
                    /** A band that turns back on later starts from silence instead of a stale state. */
                    for stateIndex in 0..<Self.bandStateCount {
                        filterState[index * Self.bandStateCount + stateIndex] = 0
                    }
                }
            }
            if wasAnyBandActive || isAnyBandActive {
                crossfadeRemaining = Self.crossfadeFrames
            }
        }
        os_unfair_lock_unlock(lock)
    }

    /// Reads stereo audio from the tap's input streams, applies gain and EQ, and writes it to every
    /// output stream. `skipInputBuffers` is how many leading input buffers belong to the output
    /// device itself (a headset microphone) rather than the tap. Never allocates or blocks.
    public func render(
        input: UnsafePointer<AudioBufferList>,
        inputTime: UnsafePointer<AudioTimeStamp>,
        output: UnsafeMutablePointer<AudioBufferList>,
        skipInputBuffers: Int
    ) {
        pickUpParameters()
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)

        /** Locate up to two tap channels (left, right), interleaved or not. */
        var left: UnsafeMutablePointer<Float>?
        var right: UnsafeMutablePointer<Float>?
        var leftStride = 1
        var rightStride = 1
        var found = 0
        var inputFrames = Int.max
        var bufferIndex = skipInputBuffers
        while bufferIndex < inputs.count, found < 2 {
            let buffer = inputs[bufferIndex]
            bufferIndex += 1
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                continue
            }
            inputFrames = min(inputFrames, Int(buffer.mDataByteSize) / (MemoryLayout<Float>.stride * channels))
            var channel = 0
            while channel < channels, found < 2 {
                if found == 0 {
                    left = data + channel
                    leftStride = channels
                } else {
                    right = data + channel
                    rightStride = channels
                }
                found += 1
                channel += 1
            }
        }
        if found == 1 {
            right = left
            rightStride = leftStride
        }
        if found == 0 {
            inputFrames = 0
        }

        var outputFrames = 0
        for buffer in outputs where buffer.mNumberChannels > 0 {
            outputFrames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.stride * Int(buffer.mNumberChannels))
            break
        }
        let frames = min(inputFrames, outputFrames)

        let stats = statsPointer
        stats.pointee.callbacks &+= 1
        if inputTime.pointee.mFlags.contains(.sampleTimeValid) {
            let sampleTime = inputTime.pointee.mSampleTime
            if lastInputSampleTime >= 0, abs(sampleTime - lastInputSampleTime) > 0.5 {
                stats.pointee.inputTimeGaps &+= 1
            }
            lastInputSampleTime = sampleTime + Double(inputFrames == Int.max ? 0 : inputFrames)
        }

        /** Process into the first output buffer's first two channels, then copy where needed. */
        let startGain = currentGain
        let endGain = targetGain
        let gainStep = frames > 0 ? (endGain - startGain) / Float(frames) : 0
        var inputSum: Double = 0
        var outputSum: Double = 0
        var inputPeak = stats.pointee.inputPeak
        var outputPeak = stats.pointee.outputPeak
        var maxStep = stats.pointee.maxOutputStep
        var previous = lastOutput

        var outputChannelTotal = 0
        for buffer in outputs {
            outputChannelTotal += Int(buffer.mNumberChannels)
        }

        if let left, let right, frames > 0 {
            var frame = 0
            while frame < frames {
                var sampleLeft = left[frame * leftStride]
                var sampleRight = right[frame * rightStride]
                let magnitude = max(abs(sampleLeft), abs(sampleRight))
                inputPeak = max(inputPeak, magnitude)
                inputSum += Double(sampleLeft * sampleLeft + sampleRight * sampleRight)

                let gain = startGain + gainStep * Float(frame + 1)
                sampleLeft *= gain
                sampleRight *= gain
                if crossfadeRemaining > 0 {
                    let newWeight = 1 - Float(crossfadeRemaining) / Float(Self.crossfadeFrames)
                    let oldLeft = filter(sampleLeft, channel: 0, coefficients: previousCoefficients, bands: previousBands, state: previousFilterState)
                    let oldRight = filter(sampleRight, channel: 1, coefficients: previousCoefficients, bands: previousBands, state: previousFilterState)
                    let newLeft = filter(sampleLeft, channel: 0, coefficients: activeCoefficients, bands: activeBands, state: filterState)
                    let newRight = filter(sampleRight, channel: 1, coefficients: activeCoefficients, bands: activeBands, state: filterState)
                    sampleLeft = oldLeft + (newLeft - oldLeft) * newWeight
                    sampleRight = oldRight + (newRight - oldRight) * newWeight
                    crossfadeRemaining -= 1
                } else if isAnyBandActive {
                    sampleLeft = filter(sampleLeft, channel: 0, coefficients: activeCoefficients, bands: activeBands, state: filterState)
                    sampleRight = filter(sampleRight, channel: 1, coefficients: activeCoefficients, bands: activeBands, state: filterState)
                }

                maxStep = max(maxStep, abs(sampleLeft - previous.0), abs(sampleRight - previous.1))
                if sineCheckFactor != 0 {
                    let residual = abs(sampleLeft - sineCheckFactor * sineHistory.1 + sineHistory.0)
                    stats.pointee.maxSineResidual = max(stats.pointee.maxSineResidual, residual)
                    sineHistory = (sineHistory.1, sampleLeft)
                }
                previous = (sampleLeft, sampleRight)
                outputPeak = max(outputPeak, abs(sampleLeft), abs(sampleRight))
                outputSum += Double(sampleLeft * sampleLeft + sampleRight * sampleRight)

                write(
                    left: sampleLeft,
                    right: sampleRight,
                    frame: frame,
                    outputs: outputs,
                    outputChannelTotal: outputChannelTotal
                )
                frame += 1
            }
        }
        currentGain = endGain
        lastOutput = previous
        if isAnyBandActive {
            flushDenormals()
        }

        /** Zero whatever was not written: silence past the input, and channels beyond stereo. */
        var channelBase = 0
        for buffer in outputs {
            let channels = Int(buffer.mNumberChannels)
            defer {
                channelBase += channels
            }
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else {
                continue
            }
            let bufferFrames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.stride * channels)
            for channel in 0..<channels {
                let isWritten = channelBase + channel < 2 || outputChannelTotal == 1
                let start = isWritten ? frames : 0
                var frame = start
                while frame < bufferFrames {
                    data[frame * channels + channel] = 0
                    frame += 1
                }
            }
        }

        stats.pointee.frames &+= frames
        stats.pointee.inputSumSquares += inputSum
        stats.pointee.outputSumSquares += outputSum
        stats.pointee.inputPeak = inputPeak
        stats.pointee.outputPeak = outputPeak
        stats.pointee.maxOutputStep = maxStep
    }

    @inline(__always)
    private func write(
        left: Float,
        right: Float,
        frame: Int,
        outputs: UnsafeMutableAudioBufferListPointer,
        outputChannelTotal: Int
    ) {
        if outputChannelTotal == 1 {
            if let data = outputs[0].mData?.assumingMemoryBound(to: Float.self) {
                data[frame] = 0.5 * (left + right)
            }
            return
        }
        var channelBase = 0
        for buffer in outputs {
            let channels = Int(buffer.mNumberChannels)
            if channelBase >= 2 {
                return
            }
            if channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) {
                var channel = 0
                while channel < channels, channelBase + channel < 2 {
                    data[frame * channels + channel] = channelBase + channel == 0 ? left : right
                    channel += 1
                }
            }
            channelBase += channels
        }
    }

    @inline(__always)
    private func filter(
        _ sample: Float,
        channel: Int,
        coefficients bandCoefficients: UnsafeMutablePointer<BiquadCoefficients>,
        bands: UnsafeMutablePointer<Bool>,
        state filterState: UnsafeMutablePointer<Float>
    ) -> Float {
        var value = sample
        var band = 0
        while band < Self.bandCount {
            if bands[band] {
                let coefficients = bandCoefficients[band]
                let state = filterState + band * Self.bandStateCount + channel * 2
                let result = coefficients.b0 * value + state[0]
                state[0] = coefficients.b1 * value - coefficients.a1 * result + state[1]
                state[1] = coefficients.b2 * value - coefficients.a2 * result
                value = result
            }
            band += 1
        }
        return value
    }

    /**
     * A decaying filter tail reaches denormal values, which are very slow on the CPU. A NaN or
     * infinite input sample would stay in the feedback state forever, silencing the app.
     */
    private func flushDenormals() {
        for index in 0..<Self.stateCount where !(abs(filterState[index]) >= 1e-15 && filterState[index].isFinite) {
            filterState[index] = 0
        }
    }
}
