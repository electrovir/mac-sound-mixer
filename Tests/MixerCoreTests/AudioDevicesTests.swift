import CoreAudio
@testable import MixerCore
import Testing

struct AudioDevicesTests {
    @Test func bluetoothIconComesFromAppleProductID() {
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeBluetooth, modelUID: "200a 4c", hasOutput: true) == .symbol("airpods.max"))
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeBluetooth, modelUID: "0f12 a3", hasOutput: true) == nil)
    }

    @Test func otherAppleBluetoothAudioIsBeats() {
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeBluetoothLE, modelUID: "ffff 4c", hasOutput: true) == .symbol("beats.headphones"))
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeBluetooth, modelUID: nil, hasOutput: true) == nil)
    }

    @Test func builtInIconsFollowTheDeviceKind() {
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeBuiltIn, modelUID: "Speaker", hasOutput: true) == .symbol("hifispeaker"))
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeBuiltIn, modelUID: "Headphones", hasOutput: true) == .symbol("headphones"))
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeBuiltIn, modelUID: nil, hasOutput: false) == .symbol("mic"))
    }

    @Test func displaysAndAirPlayHaveTheirOwnIcons() {
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeHDMI, modelUID: nil, hasOutput: true) == .symbol("display"))
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeDisplayPort, modelUID: nil, hasOutput: true) == .symbol("display"))
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeAirPlay, modelUID: nil, hasOutput: true) == .symbol("airplayaudio"))
        #expect(AudioDevices.icon(transportType: kAudioDeviceTransportTypeUSB, modelUID: nil, hasOutput: true) == nil)
    }
}
