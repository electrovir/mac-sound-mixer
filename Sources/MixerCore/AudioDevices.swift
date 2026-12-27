import AudioToolbox
import CoreAudio
import Foundation

/// What to draw next to a device's name.
public enum DeviceIcon: Hashable, Sendable {
    /// An SF Symbol name.
    case symbol(String)
    /// An image file the device's driver provides.
    case file(String)
}

public struct AudioDevice: Identifiable, Hashable, Sendable {
    public let uid: String
    public let name: String
    public let hasOutput: Bool
    public let hasInput: Bool
    /// Whether the menu bar and the volume keys can change its output volume. Most displays can't.
    public let hasOutputVolume: Bool
    /// `nil` when nothing about the device says what kind it is.
    public let icon: DeviceIcon?

    public var id: String {
        uid
    }
}

/// The system's three default-device settings.
public enum DefaultDeviceRole: String, CaseIterable, Sendable {
    case output
    case input
    case soundEffects

    var selector: AudioObjectPropertySelector {
        switch self {
            case .output:
                kAudioHardwarePropertyDefaultOutputDevice
            case .input:
                kAudioHardwarePropertyDefaultInputDevice
            case .soundEffects:
                kAudioHardwarePropertyDefaultSystemOutputDevice
        }
    }

    public var usesOutput: Bool {
        self != .input
    }

    var scope: AudioObjectPropertyScope {
        usesOutput ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
    }
}

public enum AudioDevices {
    /** This app's own aggregates, and the one macOS makes behind the scenes for default-device apps. */
    static let hiddenUIDPrefixes = [
        TapEngine.aggregateUIDPrefix,
        "CADefaultDeviceAggregate",
    ]

    public static func list() -> [AudioDevice] {
        HAL.deviceIDs().compactMap { device in
            guard
                !HAL.isHidden(device),
                let uid = HAL.uid(ofDevice: device),
                !hiddenUIDPrefixes.contains(where: { uid.hasPrefix($0) })
            else {
                return nil
            }
            let hasOutput = !HAL.streams(device, scope: kAudioObjectPropertyScopeOutput).isEmpty
            let hasInput = !HAL.streams(device, scope: kAudioObjectPropertyScopeInput).isEmpty
            guard hasOutput || hasInput else {
                return nil
            }
            return AudioDevice(
                uid: uid,
                name: HAL.name(ofObject: device) ?? uid,
                hasOutput: hasOutput,
                hasInput: hasInput,
                hasOutputVolume: isVolumeSettable(device, scope: kAudioDevicePropertyScopeOutput),
                icon: HAL.iconPath(ofDevice: device).map(DeviceIcon.file)
                    ?? icon(
                        transportType: HAL.transportType(device),
                        modelUID: HAL.readString(device, kAudioDevicePropertyModelUID),
                        hasOutput: hasOutput
                    )
            )
        }
    }

    /**
     * Bluetooth model UIDs are the product id and vendor id in hex, such as `200a 4c` for AirPods
     * Max (vendor `4c` is Apple).
     */
    static let appleBluetoothSymbols = [
        "2002": "airpods",
        "200f": "airpods",
        "2013": "airpods.gen3",
        "2019": "airpods.gen4",
        "201b": "airpods.gen4",
        "200e": "airpods.pro",
        "2014": "airpods.pro",
        "2024": "airpods.pro",
        "2027": "airpods.pro",
        "200a": "airpods.max",
        "201f": "airpods.max",
    ]

    static func icon(transportType: UInt32, modelUID: String?, hasOutput: Bool) -> DeviceIcon? {
        switch transportType {
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
                let parts = modelUID?.lowercased().split(separator: " ") ?? []
                guard parts.count == 2, parts[1] == "4c" else {
                    return nil
                }
                /** Other Apple Bluetooth audio is Beats. */
                return .symbol(appleBluetoothSymbols[String(parts[0])] ?? "beats.headphones")
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
                return .symbol("display")
            case kAudioDeviceTransportTypeAirPlay:
                return .symbol("airplayaudio")
            case kAudioDeviceTransportTypeBuiltIn:
                guard hasOutput else {
                    return .symbol("mic")
                }
                /** The other built-in output is the headphone jack. */
                return .symbol(modelUID == "Speaker" ? "hifispeaker" : "headphones")
            default:
                return nil
        }
    }

    public static func defaultUID(_ role: DefaultDeviceRole) -> String? {
        HAL.defaultDevice(role.selector).flatMap(HAL.uid(ofDevice:))
    }

    /// The volume the menu bar and the volume keys change. `nil` when the device has no volume of
    /// its own, as with most displays.
    public static func volume(_ role: DefaultDeviceRole) -> VolumeSetting? {
        guard let device = HAL.defaultDevice(role.selector), isVolumeSettable(device, scope: role.scope),
              let level = HAL.read(
                  device,
                  kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                  scope: role.scope,
                  initial: Float32(0)
              )
        else {
            return nil
        }
        let mute = HAL.read(device, kAudioDevicePropertyMute, scope: role.scope, initial: UInt32(0))
        return VolumeSetting(level: Double(level), isMuted: (mute ?? 0) != 0)
    }

    public static func setVolume(_ role: DefaultDeviceRole, _ volume: Double) throws {
        try HAL.write(
            defaultDevice(role),
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: role.scope,
            Float32(min(max(volume, 0), 1))
        )
    }

    public static func setMuted(_ role: DefaultDeviceRole, _ isMuted: Bool) throws {
        try HAL.write(defaultDevice(role), kAudioDevicePropertyMute, scope: role.scope, UInt32(isMuted ? 1 : 0))
    }

    private static func defaultDevice(_ role: DefaultDeviceRole) throws -> AudioDeviceID {
        guard let device = HAL.defaultDevice(role.selector) else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, step: "Find the \(role.rawValue) device")
        }
        return device
    }

    private static func isVolumeSettable(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = HAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope)
        var isSettable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &isSettable) == noErr
            && isSettable.boolValue
    }

    public static func setDefault(_ role: DefaultDeviceRole, uid: String) throws {
        guard let device = HAL.device(forUID: uid) else {
            throw CoreAudioError(status: kAudioHardwareBadDeviceError, step: "Find device \(uid)")
        }
        try HAL.setDefaultDevice(role.selector, to: device)
    }
}
