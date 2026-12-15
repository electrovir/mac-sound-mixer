import Foundation

/// The "System Audio Recording" permission (`kTCCServiceAudioCapture`). There is no public API to
/// check or request it up front, so this calls TCC.framework directly. Without the permission a
/// tap records silence while still muting the tapped app, so no tap is created until this reports
/// `authorized`.
///
/// Adapted from Fader (https://github.com/Pama-Lee/Fader, MIT License, Copyright (c) 2026 Fader
/// contributors).
public enum AudioCapturePermission {
    public enum Status: String, Sendable {
        case authorized
        case denied
        case unknown
    }

    private static let service = "kTCCServiceAudioCapture"
    private typealias PreflightFunction = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias RequestFunction = @convention(c) (
        CFString,
        CFDictionary?,
        @escaping @convention(block) (Bool) -> Void
    ) -> Void

    private nonisolated(unsafe) static let handle = dlopen(
        "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC",
        RTLD_NOW
    )
    private static let preflightFunction: PreflightFunction? = handle.flatMap {
        dlsym($0, "TCCAccessPreflight")
    }.map {
        unsafeBitCast($0, to: PreflightFunction.self)
    }
    private static let requestFunction: RequestFunction? = handle.flatMap {
        dlsym($0, "TCCAccessRequest")
    }.map {
        unsafeBitCast($0, to: RequestFunction.self)
    }

    public static func status() -> Status {
        guard let preflightFunction else {
            return .unknown
        }
        return switch preflightFunction(service as CFString, nil) {
            case 0:
                .authorized
            case 1:
                .denied
            default:
                .unknown
        }
    }

    /// Shows the system prompt if the user has not decided yet. `completion` runs on the main queue.
    public static func request(_ completion: @escaping @Sendable (Bool) -> Void) {
        guard let requestFunction else {
            DispatchQueue.main.async {
                completion(false)
            }
            return
        }
        requestFunction(service as CFString, nil) { isGranted in
            DispatchQueue.main.async {
                completion(isGranted)
            }
        }
    }
}
