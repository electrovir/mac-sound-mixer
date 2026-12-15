import Foundation

/// The "Alert volume" slider from System Settings → Sound, from 0 to 1. Core Audio has no
/// property for it; AppleScript's `volume settings` is the supported way to read and write it.
@MainActor
public enum AlertVolume {
    public static func get() -> Double? {
        run("alert volume of (get volume settings)").map {
            Double($0.int32Value) / 100
        }
    }

    public static func set(_ volume: Double) {
        run("set volume alert volume \(Int((min(max(volume, 0), 1) * 100).rounded()))")
    }

    @discardableResult private static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&error)
    }
}
