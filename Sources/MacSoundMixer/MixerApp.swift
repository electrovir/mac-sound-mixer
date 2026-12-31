import AppKit
import MixerCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let mixer = Mixer()
    let updater = Updater()
    private var logTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        updater.start()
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
        MenuBarExtra {
            MixerView()
                .environmentObject(delegate.mixer)
                .environmentObject(delegate.updater)
        } label: {
            OutputVolumeIcon(mixer: delegate.mixer)
        }
        .menuBarExtraStyle(.window)
    }
}

/// A speaker with zero to three waves for the output device's volume, like the system's own volume icon.
private struct OutputVolumeIcon: View {
    @ObservedObject var mixer: Mixer

    private static let size = waveSymbol(1).size
    private static let muted = mutedImage()
    /** Zero to three waves. */
    private static let waves = [0, 0.2, 0.5, 0.8].map { wavesImage($0) }

    var body: some View {
        Image(nsImage: icon(mixer.volume(.output)))
            .accessibilityLabel("Mac Sound Mixer")
    }

    private func icon(_ volume: VolumeSetting?) -> NSImage {
        guard let volume else {
            return Self.waves[3]
        }
        return volume.isMuted ? Self.muted : Self.waves[min(Int((volume.level * 3).rounded(.up)), 3)]
    }

    private static func waveSymbol(_ level: Double) -> NSImage {
        NSImage(systemSymbolName: "speaker.wave.3.fill", variableValue: level, accessibilityDescription: nil)!
    }

    /// `speaker.wave.3.fill` at `level`, minus the waves the system draws dimmed for being above
    /// it. One symbol at every level keeps the speaker still: the separate `speaker.fill` and
    /// `speaker.wave.N.fill` symbols differ in width, and their speakers differ by half a pixel.
    private static func wavesImage(_ level: Double) -> NSImage {
        image { scale in
            let partial = pixels(waveSymbol(level), scale: scale)
            let full = pixels(waveSymbol(1), scale: scale)
            for x in 0..<full.pixelsWide {
                for y in 0..<full.pixelsHigh {
                    let alpha = full.colorAt(x: x, y: y)?.alphaComponent ?? 0
                    /** Dimmed waves are drawn at about a third of their full opacity. */
                    let isOn = (partial.colorAt(x: x, y: y)?.alphaComponent ?? 0) > alpha * 0.6
                    partial.setColor(NSColor(deviceRed: 0, green: 0, blue: 0, alpha: isOn ? alpha : 0), atX: x, y: y)
                }
            }
            return partial
        }
    }

    private static func mutedImage() -> NSImage {
        image { scale in
            let symbol = NSImage(systemSymbolName: "speaker.slash.fill", accessibilityDescription: nil)!
            /** Rounded so the symbol lands on whole pixels instead of blurring. */
            return pixels(symbol, scale: scale, y: ((size.height - symbol.size.height) / 2).rounded(.down))
        }
    }

    /** Has 1x and 2x pixels, so the icon stays sharp on every display. */
    private static func image(_ makePixels: (_ scale: CGFloat) -> NSBitmapImageRep) -> NSImage {
        let image = NSImage(size: size)
        [1.0, 2.0].forEach {
            image.addRepresentation(makePixels($0))
        }
        image.isTemplate = true
        return image
    }

    private static func pixels(_ symbol: NSImage, scale: CGFloat, y: CGFloat = 0) -> NSBitmapImageRep {
        let pixels = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        pixels.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
        symbol.draw(in: NSRect(origin: NSPoint(x: 0, y: y), size: symbol.size))
        NSGraphicsContext.restoreGraphicsState()
        return pixels
    }
}
