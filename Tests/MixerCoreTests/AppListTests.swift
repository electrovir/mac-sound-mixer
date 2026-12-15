import Foundation
import Testing
@testable import MixerCore

struct AppListTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private static func app(_ key: String, isPlaying: Bool = false) -> AudioApp {
        AudioApp(
            identity: AppIdentity(key: key, name: key, bundlePath: nil),
            pids: [1],
            isPlaying: isPlaying,
            isRecording: false
        )
    }

    private static func visibleKeys(
        _ apps: [AudioApp],
        settings: MixerSettings = MixerSettings(),
        lastPlayed: [String: Date] = [:]
    ) -> [String] {
        AppList.visible(apps: apps, settings: settings, lastPlayed: lastPlayed, now: now).map(\.id)
    }

    @Test func quietAppsStayListedForAWhile() {
        let lastPlayed = [
            "recent": Self.now - AppList.recentWindow / 2,
            "old": Self.now - AppList.recentWindow * 2,
        ]
        let keys = Self.visibleKeys(
            [Self.app("playing", isPlaying: true), Self.app("recent"), Self.app("old"), Self.app("never")],
            lastPlayed: lastPlayed
        )
        #expect(keys == ["playing", "recent"])
    }

    @Test func changedAndPinnedAppsAreAlwaysListed() {
        let settings = MixerSettings(
            apps: ["changed": AppSettings(volume: 0.5)],
            pinnedApps: [AppIdentity(key: "pinned", name: "pinned", bundlePath: nil)]
        )
        #expect(Self.visibleKeys([Self.app("changed"), Self.app("pinned"), Self.app("other")], settings: settings) == ["pinned", "changed"])
    }

    @Test func pinnedAppsAreListedEvenWhenNotRunning() {
        let settings = MixerSettings(pinnedApps: [AppIdentity(key: "zebra", name: "zebra", bundlePath: nil)])
        let apps = AppList.visible(apps: [Self.app("apple", isPlaying: true)], settings: settings, lastPlayed: [:], now: Self.now)
        #expect(apps == [
            AudioApp(identity: settings.pinnedApps[0], pids: [], isPlaying: false, isRecording: false),
            Self.app("apple", isPlaying: true),
        ])
    }

    @Test func systemSoundsAreHidden() {
        #expect(Self.visibleKeys(AppList.hiddenAppKeys.map { Self.app($0, isPlaying: true) }).isEmpty)
    }
}
