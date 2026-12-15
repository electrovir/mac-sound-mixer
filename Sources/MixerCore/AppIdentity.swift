import Darwin
import Foundation

/// The app a Core Audio process belongs to. Helper processes (Chrome Helper, Electron helpers,
/// WebKit's GPU process) share their parent app's identity, so the app gets one row and one tap.
public struct AppIdentity: Codable, Hashable, Sendable {
    /// Bundle identifier, or `process:<executable name>` for a process outside any app bundle.
    public let key: String
    public let name: String
    /// The outermost `.app` bundle, for its icon.
    public let bundlePath: String?

    public init(key: String, name: String, bundlePath: String?) {
        self.key = key
        self.name = name
        self.bundlePath = bundlePath
    }
}

/// Resolves processes to `AppIdentity` using only the process's executable path and the kernel's
/// "responsible process". It deliberately avoids `NSWorkspace.runningApplications` and
/// `NSRunningApplication`: their bookkeeping of launching and quitting apps is where SoundSource
/// crashes when many processes quit together.
public enum AppIdentityResolver {
    /** The call audio of FaceTime and the Phone app is played by this daemon, not by the app. */
    static let callDaemonName = "avconferenced"
    static let faceTime = AppIdentity(
        key: "com.apple.FaceTime",
        name: "FaceTime",
        bundlePath: "/System/Applications/FaceTime.app"
    )

    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t
    /**
     * libsystem's `responsibility_get_pid_responsible_for_pid`: maps an XPC service (WebKit's GPU
     * process, a call-audio service) to the app that launched it.
     */
    private static let responsibleFunction: ResponsibleFunction? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2),
        "responsibility_get_pid_responsible_for_pid"
    ).map {
        unsafeBitCast($0, to: ResponsibleFunction.self)
    }

    public static func executablePath(pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else {
            return nil
        }
        return String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
    }

    /// Returns `nil` when the process is already gone.
    public static func resolve(pid: pid_t) -> AppIdentity? {
        guard let path = executablePath(pid: pid) else {
            return nil
        }
        return resolve(path: path, responsiblePath: responsiblePath(pid: pid))
    }

    /// The pure part of `resolve(pid:)`, separate so it can be tested without real processes.
    public static func resolve(path: String, responsiblePath: String?) -> AppIdentity {
        let executableName = URL(fileURLWithPath: path).lastPathComponent
        if executableName == callDaemonName {
            return faceTime
        }
        if let bundle = outermostAppBundle(of: path) {
            return identity(ofAppBundle: bundle)
        }
        /**
         * An XPC service or app extension outside any app (WebKit's GPU process plays Safari's
         * audio) belongs to the app that launched it. A plain command-line tool keeps its own
         * name instead: its responsible process is the terminal that started it.
         */
        let isService = path.contains(".xpc/") || path.contains(".appex/")
        if isService, let responsiblePath, let bundle = outermostAppBundle(of: responsiblePath) {
            return identity(ofAppBundle: bundle)
        }
        return AppIdentity(key: "process:\(executableName)", name: executableName, bundlePath: nil)
    }

    private static func responsiblePath(pid: pid_t) -> String? {
        guard let responsibleFunction else {
            return nil
        }
        let owner = responsibleFunction(pid)
        guard owner > 0, owner != pid else {
            return nil
        }
        return executablePath(pid: owner)
    }

    /// `/Applications/Google Chrome.app/Contents/Frameworks/…/Google Chrome Helper.app/…` →
    /// `/Applications/Google Chrome.app`.
    static func outermostAppBundle(of path: String) -> String? {
        guard let range = path.range(of: ".app/") else {
            return nil
        }
        return String(path[path.startIndex..<range.lowerBound]) + ".app"
    }

    private static func identity(ofAppBundle bundlePath: String) -> AppIdentity {
        let bundle = Bundle(path: bundlePath)
        let fileName = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
        let displayName = bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String
            ?? bundle?.infoDictionary?["CFBundleDisplayName"] as? String
            ?? bundle?.infoDictionary?["CFBundleName"] as? String
            ?? fileName
        return AppIdentity(
            key: bundle?.bundleIdentifier ?? "app:\(bundlePath)",
            name: cleaned(displayName.isEmpty ? fileName : displayName),
            bundlePath: bundlePath
        )
    }

    /** Some apps ship names with invisible direction marks (WhatsApp has U+200E). */
    private static func cleaned(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.filter {
            !$0.properties.isDefaultIgnorableCodePoint
        })).trimmingCharacters(in: .whitespaces)
    }
}
