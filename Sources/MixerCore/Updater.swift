import Combine
import Foundation

/// A dotted numeric version such as `0.3.1`, with or without a leading `v`. Trailing zeros don't
/// matter, so `1.0` equals `1.0.0`.
public struct ReleaseVersion: Comparable, Sendable, CustomStringConvertible {
    public let description: String
    private let parts: [UInt]

    public init?(_ text: String) {
        let name = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let pieces = name.split(separator: ".", omittingEmptySubsequences: false)
        let parts = pieces.compactMap { UInt($0) }
        guard parts.count == pieces.count else {
            return nil
        }
        self.description = name
        self.parts = Array(parts.reversed().drop(while: { $0 == 0 }).reversed())
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.parts == rhs.parts
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

/// The fields of GitHub's release JSON that the updater reads.
struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadUrl: URL
    }

    let tagName: String
    let htmlUrl: URL
    let assets: [Asset]

    init(json: Data) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        self = try decoder.decode(Self.self, from: json)
    }
}

public struct AvailableUpdate: Equatable, Sendable {
    public let version: ReleaseVersion
    public let downloadURL: URL
    /// The release's GitHub page, for when the app can't replace itself.
    public let pageURL: URL
}

enum UpdateError: LocalizedError {
    case httpStatus(Int)
    case commandFailed(String, Int32)
    case wrongApp

    var errorDescription: String? {
        switch self {
        case .httpStatus(let status):
            "GitHub answered with HTTP \(status)."
        case .commandFailed(let command, let status):
            "\(command) failed with exit code \(status)."
        case .wrongApp:
            "The download doesn't contain the expected version of Mac Sound Mixer."
        }
    }
}

/// Checks GitHub for a newer release and installs it over the running app. Only HTTPS to GitHub
/// vouches for the download: builds are ad-hoc signed, so there's no signer to check.
@MainActor
public final class Updater: ObservableObject {
    @Published public private(set) var availableUpdate: AvailableUpdate?
    @Published public private(set) var isInstalling = false
    @Published public private(set) var installError: String?
    /// `false` when macOS runs the app from a read-only translocated copy or the app's folder isn't
    /// writable, so the user has to download the update themselves.
    public let canInstall: Bool
    /// `nil` outside a versioned app bundle, such as `swift run`.
    public let currentVersion: ReleaseVersion?

    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/electrovir/mac-sound-mixer/releases/latest")!
    /** The zip `.github/workflows/build.yml` attaches to each release. */
    nonisolated static let assetName = "Mac-Sound-Mixer.zip"
    private static let checkInterval: TimeInterval = 24 * 60 * 60
    /** Shorter than `checkInterval` because a `Timer` doesn't count time the Mac spends asleep. */
    private static let timerInterval: TimeInterval = 60 * 60

    private let appURL: URL
    private let bundleID: String?
    private var checkTimer: Timer?
    private var lastCheck: Date?

    public init(bundle: Bundle = .main) {
        appURL = bundle.bundleURL
        bundleID = bundle.bundleIdentifier
        currentVersion = bundle.releaseVersion
        canInstall = !appURL.path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: appURL.path)
            && FileManager.default.isWritableFile(atPath: appURL.deletingLastPathComponent().path)
    }

    /// Checks now and periodically after. Does nothing outside a versioned app bundle, such as `swift run`.
    public func start() {
        guard currentVersion != nil, checkTimer == nil else {
            return
        }
        Task {
            await check()
        }
        checkTimer = Timer.scheduledTimer(withTimeInterval: Self.timerInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let lastCheck = self.lastCheck, -lastCheck.timeIntervalSinceNow >= Self.checkInterval else {
                    return
                }
                await self.check()
            }
        }
    }

    private func check() async {
        guard let currentVersion, !isInstalling else {
            return
        }
        lastCheck = Date()
        /** A failed check stays silent, since the next one tries again. */
        guard let release = try? await Self.fetchLatestRelease() else {
            return
        }
        availableUpdate = Self.availableUpdate(from: release, currentVersion: currentVersion)
    }

    nonisolated static func availableUpdate(from release: GitHubRelease, currentVersion: ReleaseVersion) -> AvailableUpdate? {
        guard let version = ReleaseVersion(release.tagName),
              version > currentVersion,
              let asset = release.assets.first(where: { $0.name == assetName })
        else {
            return nil
        }
        return AvailableUpdate(version: version, downloadURL: asset.browserDownloadUrl, pageURL: release.htmlUrl)
    }

    private static func fetchLatestRelease() async throws -> GitHubRelease {
        var request = URLRequest(url: latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response)
        return try GitHubRelease(json: data)
    }

    private nonisolated static func requireSuccess(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw UpdateError.httpStatus(status)
        }
    }

    /// Replaces the app with the available update and starts a helper that opens it once this
    /// process exits. Returns `true` when the caller should quit.
    public func install() async -> Bool {
        guard let availableUpdate, canInstall, !isInstalling else {
            return false
        }
        isInstalling = true
        installError = nil
        do {
            try await Self.replaceApp(at: appURL, bundleID: bundleID, with: availableUpdate)
            try Self.openAfterExit(appURL)
            return true
        } catch {
            installError = error.localizedDescription
            isInstalling = false
            return false
        }
    }

    private nonisolated static func replaceApp(at appURL: URL, bundleID: String?, with update: AvailableUpdate) async throws {
        /** On the app's volume, so `replaceItemAt` can swap the bundles with a rename. */
        let workURL = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: appURL,
            create: true
        )
        defer {
            try? FileManager.default.removeItem(at: workURL)
        }
        let (zipURL, response) = try await URLSession.shared.download(from: update.downloadURL)
        defer {
            try? FileManager.default.removeItem(at: zipURL)
        }
        try requireSuccess(response)
        let extractedURL = workURL.appendingPathComponent("extracted")
        try await run("/usr/bin/ditto", ["-x", "-k", zipURL.path, extractedURL.path])
        let newAppURL = try extractedApp(in: extractedURL, bundleID: bundleID, version: update.version)
        _ = try FileManager.default.replaceItemAt(appURL, withItemAt: newAppURL)
    }

    /// The `.app` directly inside `folder`, if it has the given bundle id and version.
    nonisolated static func extractedApp(in folder: URL, bundleID: String?, version: ReleaseVersion) throws -> URL {
        guard let appURL = try FileManager.default
            .contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }),
            let bundle = Bundle(url: appURL),
            bundle.bundleIdentifier == bundleID,
            bundle.releaseVersion == version
        else {
            throw UpdateError.wrongApp
        }
        return appURL
    }

    /** `Process` starts the helper in its own process group, so it keeps running after this app exits. */
    private static func openAfterExit(_ appURL: URL) throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c",
            "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
            "sh",
            "\(getpid())",
            appURL.path,
        ]
        try helper.run()
    }

    private nonisolated static func run(_ path: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
            process.terminationHandler = {
                continuation.resume(returning: $0.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
        guard status == 0 else {
            throw UpdateError.commandFailed(URL(fileURLWithPath: path).lastPathComponent, status)
        }
    }
}

extension Bundle {
    /// `CFBundleShortVersionString`, or `nil` when it's missing or not a `ReleaseVersion`.
    var releaseVersion: ReleaseVersion? {
        (infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(ReleaseVersion.init)
    }
}
