import Foundation

/// Decides which apps the menu lists. Pure, so the rules can be tested without audio hardware.
enum AppList {
    /** An app stays listed this long after it goes quiet, so gaps between tracks don't hide it. */
    static let recentWindow: TimeInterval = 60
    /** Plays alert and interface sounds, which the sound-effects volume already controls. */
    static let hiddenAppKeys = ["process:systemsoundserverd"]

    /// Pinned apps first, even when they aren't running, then by name.
    static func visible(
        apps: [AudioApp],
        settings: MixerSettings,
        lastPlayed: [String: Date],
        now: Date
    ) -> [AudioApp] {
        let pinnedKeys = settings.pinnedApps.map(\.key)
        let listed = apps.filter { app in
            let key = app.identity.key
            return !hiddenAppKeys.contains(key)
                && (app.isPlaying
                    || playedWithin(recentWindow, key, lastPlayed: lastPlayed, now: now)
                    || settings.apps[key] != nil
                    || pinnedKeys.contains(key))
        }
        let absentPins = settings.pinnedApps.filter { pinned in
            !apps.contains { $0.identity.key == pinned.key }
        }.map {
            AudioApp(identity: $0, pids: [], isPlaying: false, isRecording: false)
        }
        return (listed + absentPins).sorted {
            let isFirstPinned = pinnedKeys.contains($0.identity.key)
            guard isFirstPinned == pinnedKeys.contains($1.identity.key) else {
                return isFirstPinned
            }
            return $0.identity.name.localizedStandardCompare($1.identity.name) == .orderedAscending
        }
    }

    static func playedWithin(_ window: TimeInterval, _ key: String, lastPlayed: [String: Date], now: Date) -> Bool {
        lastPlayed[key].map { now.timeIntervalSince($0) < window } == true
    }
}
