import Foundation
import Testing
@testable import MixerCore

struct UpdaterTests {
    @Test func versionsCompareNumerically() throws {
        #expect(try #require(ReleaseVersion("v0.10.0")) > #require(ReleaseVersion("0.9.9")))
        #expect(ReleaseVersion("v1.0") == ReleaseVersion("1.0.0"))
        #expect(try #require(ReleaseVersion("1.0.1")) > #require(ReleaseVersion("1")))
        #expect(ReleaseVersion("v0.3.1")?.description == "0.3.1")
        #expect(ReleaseVersion("v1.2-beta") == nil)
        #expect(ReleaseVersion("1..2") == nil)
        #expect(ReleaseVersion("v") == nil)
        #expect(ReleaseVersion("99999999999999999999.0") == nil)
    }

    @Test func onlyANewerReleaseWithTheZipIsAnUpdate() throws {
        func release(assets: String) throws -> GitHubRelease {
            try GitHubRelease(json: Data("""
                {
                    "tag_name": "v0.4.0",
                    "html_url": "https://github.com/electrovir/mac-sound-mixer/releases/tag/v0.4.0",
                    "assets": [\(assets)]
                }
                """.utf8))
        }
        let zipURL = "https://github.com/electrovir/mac-sound-mixer/releases/download/v0.4.0/Mac-Sound-Mixer.zip"
        let withZip = try release(assets: """
            {"name": "checksums.txt", "browser_download_url": "https://github.com/electrovir/mac-sound-mixer/releases/download/v0.4.0/checksums.txt"},
            {"name": "\(Updater.assetName)", "browser_download_url": "\(zipURL)"}
            """)
        let update = Updater.availableUpdate(from: withZip, currentVersion: try #require(ReleaseVersion("0.3.1")))
        #expect(update?.version.description == "0.4.0")
        #expect(update?.downloadURL == URL(string: zipURL))
        #expect(Updater.availableUpdate(from: withZip, currentVersion: try #require(ReleaseVersion("0.4.0"))) == nil)
        #expect(Updater.availableUpdate(from: withZip, currentVersion: try #require(ReleaseVersion("0.5.0"))) == nil)
        #expect(Updater.availableUpdate(from: try release(assets: ""), currentVersion: try #require(ReleaseVersion("0.3.1"))) == nil)
    }

    @Test func extractedAppMustMatchBundleIDAndVersion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: folder)
        }
        let contents = folder.appendingPathComponent("Mac Sound Mixer.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.electrovir.mac-sound-mixer",
                "CFBundleShortVersionString": "0.4.0",
            ],
            format: .xml,
            options: 0
        ).write(to: contents.appendingPathComponent("Info.plist"))
        let version = try #require(ReleaseVersion("0.4.0"))

        #expect(try Updater.extractedApp(in: folder, bundleID: "com.electrovir.mac-sound-mixer", version: version).lastPathComponent == "Mac Sound Mixer.app")
        #expect(throws: UpdateError.self) {
            try Updater.extractedApp(in: folder, bundleID: "com.example.other", version: version)
        }
        #expect(throws: UpdateError.self) {
            try Updater.extractedApp(in: folder, bundleID: "com.electrovir.mac-sound-mixer", version: try #require(ReleaseVersion("0.5.0")))
        }
    }
}
