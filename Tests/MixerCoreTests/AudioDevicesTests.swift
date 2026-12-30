import CoreAudio
import Foundation
@testable import MixerCore
import Testing

struct AudioDevicesTests {
    @Test func soundEffectsFollowOutputOnlyWhenRequested() {
        var routing = SoundEffectsRouting()
        let now = Date()
        var scan = AudioScan(defaultUIDs: [.soundEffects: "speakers", .output: "headphones"])
        #expect(routing.nextTarget(for: scan, followOutput: false, now: now) == nil)
        #expect(routing.nextTarget(for: scan, followOutput: true, now: now) == "headphones")
        scan.defaultUIDs[.output] = "display"
        #expect(routing.nextTarget(for: scan, followOutput: true, now: now) == "display")
        scan.defaultUIDs[.output] = nil
        #expect(routing.nextTarget(for: scan, followOutput: true, now: now) == nil)
    }

    @Test func soundEffectsRetryUntilTheDevicesMatch() {
        var routing = SoundEffectsRouting()
        let now = Date()
        var scan = AudioScan(defaultUIDs: [.soundEffects: "speakers", .output: "headphones"])
        #expect(routing.nextTarget(for: scan, followOutput: true, now: now) == "headphones")
        #expect(routing.nextTarget(for: scan, followOutput: true, now: now) == nil)
        let later = now.addingTimeInterval(10)
        #expect(routing.nextTarget(for: scan, followOutput: true, now: later) == "headphones")
        scan.defaultUIDs[.soundEffects] = "headphones"
        #expect(routing.nextTarget(for: scan, followOutput: true, now: later) == nil)
        scan.defaultUIDs[.soundEffects] = "speakers"
        #expect(routing.nextTarget(for: scan, followOutput: true, now: later) == "headphones")
    }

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

    @Test func daemonTrackerSpotsCoreAudioRestarts() {
        var tracker = CoreAudioDaemonTracker()
        #expect(tracker.didRestart(pid: nil) == false)
        #expect(tracker.didRestart(pid: 100) == false)
        #expect(tracker.didRestart(pid: 100) == false)
        #expect(tracker.didRestart(pid: nil) == false)
        #expect(tracker.didRestart(pid: 200) == true)
        #expect(tracker.didRestart(pid: 200) == false)
    }

    @Test func coreAudioDaemonPIDFindsRunningDaemon() throws {
        #expect(try #require(HAL.coreAudioDaemonPID()) > 0)
    }
}
