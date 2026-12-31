import AppKit
import MixerCore
import ServiceManagement
import SwiftUI

/** Column widths shared by every row and header, so both sections line up. */
private enum Column {
    static let pin: CGFloat = 16
    static let icon: CGFloat = 20
    static let name: CGFloat = 130
    static let volume: CGFloat = 210
    static let device: CGFloat = 200
    static let spacing: CGFloat = 8
    static let nameStart = pin + icon + spacing * 2
}

struct MixerView: View {
    @EnvironmentObject private var mixer: Mixer
    @EnvironmentObject private var updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let update = updater.availableUpdate {
                UpdateBanner(update: update)
            }
            if mixer.permission != .authorized {
                PermissionBanner()
            }
            MixerSection(title: "System", deviceTitle: "Device") {
                ForEach(DefaultDeviceRole.allCases, id: \.self) { role in
                    DeviceRow(role: role)
                }
                EqualizerRow()
            }
            MixerSection(title: "Applications", deviceTitle: "Output") {
                if mixer.apps.isEmpty {
                    Text("No apps are playing audio.")
                        .foregroundStyle(.secondary)
                        .padding(.leading, Column.nameStart)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(mixer.apps) { app in
                            AppRow(app: app)
                        }
                    }
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                LaunchAtLoginToggle()
                Spacer()
                if let version = updater.currentVersion {
                    Text("v\(version)")
                        .foregroundStyle(.secondary)
                }
                Button("Quit") {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(12)
        .fixedSize()
        .onAppear {
            mixer.reloadAlertVolume()
        }
    }
}

private struct MixerSection<Content: View>: View {
    let title: String
    let deviceTitle: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Column.spacing) {
                Text(title)
                    .font(.headline)
                    .frame(width: Column.nameStart + Column.name, alignment: .leading)
                Text("Volume")
                    .frame(width: Column.volume)
                Text(deviceTitle)
                    .frame(width: Column.device)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            content
        }
    }
}

/// One table row: pin, icon, name, volume, and device columns.
private struct MixerTableRow<Pin: View, Icon: View, Name: View, Volume: View, Device: View>: View {
    @ViewBuilder let pin: Pin
    @ViewBuilder let icon: Icon
    @ViewBuilder let name: Name
    @ViewBuilder let volume: Volume
    @ViewBuilder let device: Device

    var body: some View {
        HStack(spacing: Column.spacing) {
            pin
                .frame(width: Column.pin)
            icon
                .frame(width: Column.icon)
            name
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Column.name, alignment: .leading)
            volume
                .frame(width: Column.volume, alignment: .leading)
            device
                .frame(width: Column.device, alignment: .leading)
        }
        .frame(minHeight: 24)
    }
}

/// A slider with a mute button. Moving the slider should also unmute.
private struct VolumeControl: View {
    let value: Double
    let isMuted: Bool
    var symbol = "speaker.wave.2.fill"
    var mutedSymbol = "speaker.slash.fill"
    let onChange: (Double) -> Void
    let onToggleMute: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button {
                onToggleMute()
            } label: {
                Image(systemName: isMuted ? mutedSymbol : symbol)
            }
            .buttonStyle(.borderless)
            .help(isMuted ? "Unmute" : "Mute")
            .frame(width: 18)
            Slider(value: Binding(
                get: {
                    value
                },
                set: {
                    onChange($0)
                }
            ), in: 0...1)
            .controlSize(.small)
            Text("\(Int((value * 100).rounded()))%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)
        }
        .opacity(isMuted ? 0.5 : 1)
    }
}

private struct PermissionBanner: View {
    @EnvironmentObject private var mixer: Mixer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mac Sound Mixer needs the System Audio Recording permission to change app volumes.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                /** Once denied, macOS answers the request without asking, so only System Settings can grant it. */
                if mixer.permission != .denied {
                    Button("Allow") {
                        mixer.requestPermission()
                    }
                }
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.yellow.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct UpdateBanner: View {
    @EnvironmentObject private var updater: Updater
    let update: AvailableUpdate

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mac Sound Mixer \(update.version) is available.")
            HStack {
                if updater.canInstall {
                    Button(updater.isInstalling ? "Updating…" : "Update") {
                        Task {
                            if await updater.install() {
                                NSApp.terminate(nil)
                            }
                        }
                    }
                    .disabled(updater.isInstalling)
                } else {
                    /** Translocated or in a read-only folder, so the app can't replace itself. */
                    Button("Download") {
                        NSWorkspace.shared.open(update.pageURL)
                    }
                }
            }
            if let error = updater.installError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.blue.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct DeviceRow: View {
    @EnvironmentObject private var mixer: Mixer
    let role: DefaultDeviceRole

    var body: some View {
        let devices = mixer.devices.filter {
            role.usesOutput ? $0.hasOutput : $0.hasInput
        }
        MixerTableRow {
            Color.clear
        } icon: {
            Image(systemName: role.icon)
        } name: {
            Text(role.label)
        } volume: {
            /** Sound effects have their own volume, separate from their device's. */
            if role == .soundEffects {
                VolumeControl(
                    value: mixer.alertVolume,
                    isMuted: mixer.alertVolume == 0,
                    onChange: mixer.setAlertVolume,
                    onToggleMute: mixer.toggleAlertMute
                )
            } else if let volume = mixer.volume(role) {
                VolumeControl(
                    value: volume.level,
                    isMuted: volume.isMuted,
                    symbol: role.volumeSymbol,
                    mutedSymbol: role.mutedSymbol
                ) {
                    mixer.setDeviceVolume(role, $0)
                } onToggleMute: {
                    mixer.toggleDeviceMute(role)
                }
            }
        } device: {
            Picker(role.label, selection: Binding<String?>(
                get: {
                    if role == .soundEffects && mixer.settings.soundEffectsFollowOutput {
                        return ""
                    }
                    return mixer.defaultUIDs[role]
                },
                set: { uid in
                    if let uid {
                        mixer.setDefaultDevice(role, uid: uid.isEmpty ? nil : uid)
                    }
                }
            )) {
                if role == .soundEffects {
                    Text("System output").tag("")
                    Divider()
                }
                if mixer.defaultUIDs[role] == nil {
                    Text("None").tag(nil as String?).disabled(true)
                }
                ForEach(devices) { device in
                    DeviceLabel(device: device).tag(device.uid)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
        }
        ErrorRow(message: mixer.errors[role.rawValue])
        /** With the equalizer off, the all-audio engine runs only for the output's software volume. */
        if role == .output, !mixer.settings.masterEqualizer.isActive {
            ErrorRow(message: mixer.errors[EnginePlan.masterKey])
        }
    }
}

private extension DefaultDeviceRole {
    var label: String {
        switch self {
            case .output:
                "Output"
            case .input:
                "Input"
            case .soundEffects:
                "Sound Effects"
        }
    }

    var icon: String {
        switch self {
            case .output:
                "hifispeaker.fill"
            case .input:
                "mic.fill"
            case .soundEffects:
                "bell.fill"
        }
    }

    var volumeSymbol: String {
        switch self {
            case .output, .soundEffects:
                "speaker.wave.2.fill"
            case .input:
                "mic"
        }
    }

    var mutedSymbol: String {
        switch self {
            case .output, .soundEffects:
                "speaker.slash.fill"
            case .input:
                "mic.slash"
        }
    }
}

private struct EqualizerRow: View {
    @EnvironmentObject private var mixer: Mixer
    @State private var areBandsShown = false

    var body: some View {
        let settings = mixer.settings.masterEqualizer
        MixerTableRow {
            Color.clear
        } icon: {
            Image(systemName: "slider.vertical.3")
        } name: {
            Text("Equalizer")
        } volume: {
            HStack(spacing: 8) {
                Toggle("Equalizer", isOn: Binding(
                    get: {
                        settings.isEnabled
                    },
                    set: { isEnabled in
                        mixer.updateMasterEqualizer {
                            $0.isEnabled = isEnabled
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                Button {
                    areBandsShown.toggle()
                } label: {
                    Image(systemName: "slider.vertical.3")
                        .foregroundStyle(areBandsShown ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(areBandsShown ? "Hide the equalizer bands" : "Show the equalizer bands")
            }
            .padding(.leading, 24)
        } device: {
            Picker("Preset", selection: Binding(
                get: {
                    EqualizerPreset.matching(settings.bandGains)?.name ?? ""
                },
                set: { name in
                    guard let preset = EqualizerPreset.all.first(where: { $0.name == name }) else {
                        return
                    }
                    mixer.updateMasterEqualizer {
                        $0.bandGains = preset.bandGains
                        $0.isEnabled = true
                    }
                }
            )) {
                if EqualizerPreset.matching(settings.bandGains) == nil {
                    Text("Custom").tag("")
                }
                ForEach(EqualizerPreset.all) { preset in
                    Text(preset.name).tag(preset.name)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
        }
        if areBandsShown {
            EqualizerBands(settings: settings) { updated in
                mixer.updateMasterEqualizer {
                    $0 = updated
                }
            }
            .padding(.leading, Column.nameStart)
        }
        if settings.isActive {
            ErrorRow(message: mixer.errors[EnginePlan.masterKey])
        }
    }
}

private struct AppRow: View {
    @EnvironmentObject private var mixer: Mixer
    let app: AudioApp

    var body: some View {
        let settings = mixer.appSettings(app.id)
        let isPinned = mixer.isPinned(app.id)
        MixerTableRow {
            Button {
                mixer.togglePin(app.identity)
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(isPinned ? "Unpin" : "Pin, to keep it listed when it's not playing")
        } icon: {
            AppIcon(path: app.identity.bundlePath)
        } name: {
            Text(app.identity.name)
                .opacity(app.isPlaying ? 1 : 0.6)
                .help(app.identity.name)
        } volume: {
            VolumeControl(value: settings.volume, isMuted: settings.isMuted) { volume in
                mixer.updateApp(app.id) {
                    $0.volume = volume
                    $0.isMuted = false
                }
            } onToggleMute: {
                mixer.updateApp(app.id) {
                    $0.isMuted.toggle()
                }
            }
        } device: {
            OutputPicker(app: app, selectedUID: settings.outputDeviceUID)
        }
        ErrorRow(message: mixer.errors[app.id])
    }
}

private struct OutputPicker: View {
    @EnvironmentObject private var mixer: Mixer
    let app: AudioApp
    let selectedUID: String?

    var body: some View {
        let outputs = mixer.devices.filter(\.hasOutput)
        let isMissing = selectedUID.map { uid in
            !outputs.contains { $0.uid == uid }
        } ?? false
        Picker("Output", selection: Binding(
            get: {
                selectedUID ?? ""
            },
            set: { uid in
                mixer.updateApp(app.id) {
                    $0.outputDeviceUID = uid.isEmpty ? nil : uid
                }
            }
        )) {
            Text("System output").tag("")
            if isMissing, let selectedUID {
                Text("Disconnected device").tag(selectedUID)
            }
            Divider()
            ForEach(outputs) { device in
                DeviceLabel(device: device).tag(device.uid)
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .help(isMissing ? "Its device is disconnected, so it plays on the system output" : "Output device")
    }
}

private struct DeviceLabel: View {
    let device: AudioDevice

    var body: some View {
        switch device.icon {
            /** Menus on macOS draw only a label's title unless told otherwise. */
            case let .symbol(name):
                Label(device.name, systemImage: name)
                    .labelStyle(.titleAndIcon)
            case let .file(path):
                Label {
                    Text(device.name)
                } icon: {
                    Image(nsImage: Self.icon(path: path))
                }
                .labelStyle(.titleAndIcon)
            case nil:
                Text(device.name)
        }
    }

    /** Loaded once per file: `body` runs on every mixer change, such as each slider step. */
    private static var icons: [String: NSImage] = [:]

    /** Menus draw an image at its own size; a driver's icon file is usually far larger than a row. */
    private static func icon(path: String) -> NSImage {
        if let icon = icons[path] {
            return icon
        }
        let icon = NSImage(contentsOfFile: path) ?? NSImage()
        icon.size = NSSize(width: 16, height: 16)
        icons[path] = icon
        return icon
    }
}

private struct EqualizerBands: View {
    let settings: EqualizerSettings
    let onChange: (EqualizerSettings) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(EqualizerSettings.bandFrequencies.enumerated()), id: \.offset) { index, frequency in
                VStack(spacing: 2) {
                    VerticalSlider(
                        value: Binding(
                            get: {
                                settings.bandGains[index]
                            },
                            set: { gain in
                                var updated = settings
                                updated.bandGains[index] = (gain * 2).rounded() / 2
                                updated.isEnabled = true
                                onChange(updated)
                            }
                        ),
                        range: -EqualizerSettings.maxBandGain...EqualizerSettings.maxBandGain
                    )
                    .frame(height: 90)
                    Text(frequency >= 1000 ? "\(Int(frequency / 1000))k" : "\(Int(frequency))")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(width: Column.name + Column.volume + Column.device + Column.spacing * 2)
        .opacity(settings.isEnabled ? 1 : 0.5)
    }
}

private struct ErrorRow: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, Column.nameStart)
        }
    }
}

/// SwiftUI has no vertical slider, and a rotated `Slider` keeps its horizontal layout size.
private struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(.quaternary)
                    .frame(width: 4)
                Rectangle()
                    .fill(.secondary)
                    .frame(width: 10, height: 1)
                    .offset(y: -height / 2)
                Circle()
                    .fill(.white)
                    .shadow(radius: 1)
                    .frame(width: 12, height: 12)
                    .offset(y: -(height - 12) * fraction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let position = 1 - min(max((drag.location.y - 6) / (height - 12), 0), 1)
                value = range.lowerBound + position * (range.upperBound - range.lowerBound)
            })
            .onTapGesture(count: 2) {
                value = 0
            }
        }
    }
}

private struct AppIcon: View {
    let path: String?

    var body: some View {
        if let path {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "app.dashed")
                .frame(width: 20, height: 20)
        }
    }
}

private struct LaunchAtLoginToggle: View {
    @State private var isEnabled = SMAppService.mainApp.status == .enabled
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            Toggle("Launch at login", isOn: Binding(
                get: {
                    isEnabled
                },
                set: { shouldEnable in
                    do {
                        if shouldEnable {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                        error = nil
                    } catch {
                        self.error = error.localizedDescription
                    }
                    isEnabled = SMAppService.mainApp.status == .enabled
                }
            ))
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        /** The user can also change it in System Settings. */
        .onAppear {
            isEnabled = SMAppService.mainApp.status == .enabled
        }
    }
}
