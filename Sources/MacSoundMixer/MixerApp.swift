import AppKit
import MixerCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let mixer = Mixer()
    private var logTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard CommandLine.arguments.contains(EngineProcess.logArgument) else {
            return
        }
        /** Diagnostics for running the full app from a terminal. */
        logTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.logState()
            }
        }
    }

    private func logState() {
        let apps = mixer.apps.map {
            "\($0.identity.name)(\($0.pids.count)\($0.isPlaying ? ",playing" : ""))"
        }
        print("[\(Date())] permission=\(mixer.permission.rawValue) apps=\(apps) errors=\(mixer.errors)")
        fflush(stdout)
    }

    func applicationWillTerminate(_ notification: Notification) {
        mixer.shutDown()
    }
}

struct MixerApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MenuBarExtra("Mac Sound Mixer", systemImage: "slider.vertical.3") {
            MixerView()
                .environmentObject(delegate.mixer)
        }
        .menuBarExtraStyle(.window)
    }
}
