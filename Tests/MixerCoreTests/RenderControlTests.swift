import CoreAudio
import Foundation
import Testing
@testable import MixerCore

struct RenderControlTests {
    /// Renders a stereo sine in callback-sized buffers and returns the left output channel.
    private func render(_ control: RenderControl, buffers: Int, frame: inout Int) -> [Float] {
        var rendered: [Float] = []
        let frames = 512
        var input = [Float](repeating: 0, count: frames * 2)
        var output = [Float](repeating: 0, count: frames * 2)
        var timeStamp = AudioTimeStamp()
        timeStamp.mFlags = .sampleTimeValid
        for _ in 0..<buffers {
            for index in 0..<frames {
                let sample = Float(0.5 * sin(2 * Double.pi * 64 * Double(frame + index) / 48000))
                input[index * 2] = sample
                input[index * 2 + 1] = sample
            }
            timeStamp.mSampleTime = Double(frame)
            input.withUnsafeMutableBytes { inputBytes in
                output.withUnsafeMutableBytes { outputBytes in
                    var inputList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(inputBytes.count), mData: inputBytes.baseAddress)
                    )
                    var outputList = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(outputBytes.count), mData: outputBytes.baseAddress)
                    )
                    control.render(input: &inputList, inputTime: &timeStamp, output: &outputList, skipInputBuffers: 0)
                }
            }
            frame += frames
            rendered += stride(from: 0, to: output.count, by: 2).map {
                output[$0]
            }
        }
        return rendered
    }

    /// The largest second difference: tiny for a low sine, large where the waveform kinks.
    private func maxKink(_ samples: [Float]) -> Float {
        (1..<(samples.count - 1)).map { index -> Float in
            let difference: Float = samples[index + 1] - 2 * samples[index] + samples[index - 1]
            return abs(difference)
        }.max() ?? 0
    }

    @Test func switchingEqualizerDoesNotJump() {
        let boost = EqualizerSettings(isEnabled: true, bandGains: [12, 12, 0, 0, 0, 0, 0, 0, 0, 0])
        let cut = EqualizerSettings(isEnabled: true, bandGains: [-12, -12, 0, 0, 0, 0, 0, 0, 0, 0])
        let control = RenderControl(gain: 1)
        var frame = 0
        control.update(gain: 1, coefficients: boost.coefficients(sampleRate: 48000))
        let steady = render(control, buffers: 100, frame: &frame)
        control.update(gain: 1, coefficients: cut.coefficients(sampleRate: 48000))
        let switched = render(control, buffers: 20, frame: &frame)
        let steadyKink = maxKink(Array(steady.suffix(4096)))
        let switchKink = maxKink(Array(steady.suffix(1)) + switched)
        /** An abrupt switch kinks the waveform far harder than the steady sine does. */
        #expect(switchKink < steadyKink * 10)
    }
}
