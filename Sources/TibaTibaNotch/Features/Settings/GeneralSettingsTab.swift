import AppKit
import Carbon.HIToolbox
import SwiftUI

struct GeneralSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore

    @StateObject private var hotkeyRecorder = HotkeyRecorderController()
    @State private var connectedScreens: [(id: String, name: String)] = []
    @State private var showResetConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionCard("Startup & Display") {
                SettingsToggleRow(
                    title: "Launch at Login",
                    subtitle: "Automatically start Tiba Tiba Notch when you sign in to macOS.",
                    isOn: launchAtLoginBinding
                )

                SettingsCardDivider()

                SettingsRow(
                    title: "Notch Display",
                    subtitle: "Choose which monitor hosts the notch panel."
                ) {
                    Picker("", selection: $settingsStore.settings.displayPreference) {
                        Text("Built-in Display").tag(DisplayPreference.builtIn)
                        Text("Primary Display").tag(DisplayPreference.primary)
                        Text("Follow Cursor").tag(DisplayPreference.mouseScreen)

                        if !connectedScreens.isEmpty {
                            Divider()
                            ForEach(connectedScreens, id: \.id) { screen in
                                Text(screen.name).tag(DisplayPreference.specific(id: screen.id))
                            }
                        }

                        if case let .specific(currentID) = settingsStore.settings.displayPreference,
                           !connectedScreens.contains(where: { $0.id == currentID }) {
                            Text("Display (\(currentID))").tag(DisplayPreference.specific(id: currentID))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "Fullscreen Behavior",
                    subtitle: "Control visibility when another app enters fullscreen."
                ) {
                    Picker("", selection: $settingsStore.settings.fullscreenBehavior) {
                        ForEach(FullscreenBehavior.allCases) { behavior in
                            Text(behavior.displayName).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200)
                }
            }

            SettingsSectionCard("Notch Interaction") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRow(
                        title: "Hover Delay",
                        subtitle: "How long the pointer must rest on the notch before expanding."
                    ) {
                        Text("\(settingsStore.settings.hoverDelayMs) ms")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(NotchTheme.accentBlue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule()
                                    .fill(NotchTheme.accentBlue.opacity(0.14))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(NotchTheme.accentBlue.opacity(0.26), lineWidth: 0.75)
                            )
                            .frame(minWidth: 64, alignment: .trailing)
                    }

                    Slider(value: hoverDelayBinding, in: 0...800, step: 20)

                    HStack {
                        Text("0 ms · Instant")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.38))
                        Spacer()
                        Text("800 ms · Relaxed")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.38))
                    }
                }

                SettingsCardDivider()

                VStack(alignment: .leading, spacing: 6) {
                    SettingsRow(
                        title: "Global Toggle Hotkey",
                        subtitle: "Expand or collapse the notch from anywhere."
                    ) {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Button {
                                    hotkeyRecorder.startRecording { recorded in
                                        settingsStore.settings.globalHotkey = recorded
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        if hotkeyRecorder.isRecording {
                                            Circle()
                                                .fill(NotchTheme.accentBlue)
                                                .frame(width: 6, height: 6)

                                            Text(
                                                hotkeyRecorder.liveModifiersDisplay.isEmpty
                                                    ? "Press shortcut…"
                                                    : "\(hotkeyRecorder.liveModifiersDisplay)…"
                                            )
                                            .font(
                                                .system(
                                                    size: 11.5,
                                                    weight: .medium,
                                                    design: hotkeyRecorder.liveModifiersDisplay.isEmpty ? .default : .monospaced
                                                )
                                            )
                                            .foregroundColor(
                                                hotkeyRecorder.liveModifiersDisplay.isEmpty
                                                    ? Color.white.opacity(0.88)
                                                    : NotchTheme.accentBlue
                                            )
                                            .lineLimit(1)
                                        } else {
                                            Image(systemName: "keyboard")
                                                .font(.system(size: 11, weight: .medium))
                                                .foregroundColor(Color.white.opacity(0.55))

                                            Text(settingsStore.settings.globalHotkey.displayString)
                                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                                .foregroundColor(Color.white.opacity(0.92))
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(height: 28)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .pointingHandCursor(true)
                                .help(
                                    hotkeyRecorder.isRecording
                                        ? "Press your shortcut or Esc to cancel"
                                        : "Click to record a custom global shortcut"
                                )

                                if hotkeyRecorder.isRecording {
                                    Button {
                                        hotkeyRecorder.validationMessage = nil
                                        hotkeyRecorder.stopRecording()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundColor(Color.white.opacity(0.55))
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHandCursor(true)
                                    .help("Cancel recording (Esc)")
                                }
                            }
                            .padding(.horizontal, 10)
                            .frame(minWidth: 148, minHeight: 28, maxHeight: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        hotkeyRecorder.isRecording
                                            ? NotchTheme.accentBlue.opacity(0.14)
                                            : Color(hex: "#13161C")
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(
                                        hotkeyRecorder.isRecording
                                            ? NotchTheme.accentBlue.opacity(0.85)
                                            : Color.white.opacity(0.12),
                                        lineWidth: hotkeyRecorder.isRecording ? 1.25 : 0.75
                                    )
                            )
                            .shadow(
                                color: hotkeyRecorder.isRecording ? NotchTheme.accentBlue.opacity(0.28) : .clear,
                                radius: hotkeyRecorder.isRecording ? 6 : 0
                            )

                            if settingsStore.settings.globalHotkey != .defaultShortcut && !hotkeyRecorder.isRecording {
                                Button {
                                    hotkeyRecorder.validationMessage = nil
                                    settingsStore.settings.globalHotkey = .defaultShortcut
                                } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(Color.white.opacity(0.62))
                                        .frame(width: 26, height: 28)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(Color.white.opacity(0.06))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
                                        )
                                }
                                .buttonStyle(.plain)
                                .pointingHandCursor(true)
                                .help("Reset to default shortcut (\(HotkeyShortcut.defaultShortcut.displayString))")
                            }
                        }
                    }

                    if let message = hotkeyRecorder.validationMessage {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                            Text(message)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(NotchTheme.dangerRed)
                    } else if hotkeyRecorder.isRecording {
                        Text("Press a key combination with ⌘, ⌥, ⌃, or F1–F20. Press Esc to cancel.")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.55))
                    }
                }
            }

            SettingsSectionCard("Defaults") {
                SettingsRow(
                    title: "Reset Settings",
                    subtitle: "Restore all preferences to their factory default values."
                ) {
                    Button("Reset to Defaults…") {
                        showResetConfirmation = true
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .onAppear {
            refreshConnectedScreens()
        }
        .onDisappear {
            hotkeyRecorder.stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshConnectedScreens()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            hotkeyRecorder.stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            hotkeyRecorder.stopRecording()
        }
        .alert("Reset All Settings?", isPresented: $showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                hotkeyRecorder.validationMessage = nil
                hotkeyRecorder.stopRecording()
                settingsStore.resetToDefaults()
                settingsStore.applyLaunchAtLogin(settingsStore.settings.launchAtLogin)
            }
        } message: {
            Text("All preferences across General, Mascot, AI Agents, Media, Discord, Converter, and About will revert to defaults.")
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.launchAtLogin },
            set: { newValue in
                settingsStore.settings.launchAtLogin = newValue
                settingsStore.applyLaunchAtLogin(newValue)
            }
        )
    }

    private var hoverDelayBinding: Binding<Double> {
        Binding(
            get: { Double(settingsStore.settings.hoverDelayMs) },
            set: { newValue in
                settingsStore.settings.hoverDelayMs = Int(newValue.rounded())
            }
        )
    }

    private func refreshConnectedScreens() {
        var uniqueScreens: [(id: String, baseName: String, resolution: String)] = []
        var seen: Set<String> = []
        for screen in NSScreen.screens {
            let identifier = NotchGeometry.screenIdentifier(for: screen)
            guard seen.insert(identifier).inserted else { continue }
            let width = Int(screen.frame.width.rounded())
            let height = Int(screen.frame.height.rounded())
            uniqueScreens.append((
                id: identifier,
                baseName: screen.localizedName,
                resolution: "\(width)×\(height)"
            ))
        }

        let nameCounts = Dictionary(grouping: uniqueScreens, by: \.baseName).mapValues(\.count)
        let resNameCounts = Dictionary(grouping: uniqueScreens, by: { "\($0.baseName) (\($0.resolution))" }).mapValues(\.count)

        var seenLabels: [String: Int] = [:]
        var result: [(id: String, name: String)] = []
        for entry in uniqueScreens {
            let label: String
            if (nameCounts[entry.baseName] ?? 0) > 1 {
                let withResolution = "\(entry.baseName) (\(entry.resolution))"
                if (resNameCounts[withResolution] ?? 0) > 1 {
                    let index = (seenLabels[withResolution] ?? 0) + 1
                    seenLabels[withResolution] = index
                    label = "\(withResolution) #\(index)"
                } else {
                    label = withResolution
                }
            } else {
                label = entry.baseName
            }
            result.append((id: entry.id, name: label))
        }
        connectedScreens = result
    }
}

@MainActor
private final class HotkeyRecorderController: ObservableObject {
    @Published var isRecording: Bool = false
    @Published var liveModifiersDisplay: String = ""
    @Published var validationMessage: String? = nil

    private nonisolated(unsafe) var eventMonitor: Any?

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func startRecording(onRecorded: @escaping (HotkeyShortcut) -> Void) {
        if isRecording {
            stopRecording()
            return
        }

        validationMessage = nil
        liveModifiersDisplay = ""
        isRecording = true

        NotificationCenter.default.post(
            name: GlobalHotkeyManager.recordingStateDidChangeNotification,
            object: nil,
            userInfo: ["isRecording": true]
        )

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self = self else { return event }
            let shouldConsume = self.handleEvent(
                type: event.type,
                keyCode: event.keyCode,
                modifierFlags: event.modifierFlags,
                onRecorded: onRecorded
            )
            return shouldConsume ? nil : event
        }
    }

    func stopRecording() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }

        guard isRecording else { return }
        isRecording = false
        liveModifiersDisplay = ""

        NotificationCenter.default.post(
            name: GlobalHotkeyManager.recordingStateDidChangeNotification,
            object: nil,
            userInfo: ["isRecording": false]
        )
    }

    private func handleEvent(
        type: NSEvent.EventType,
        keyCode rawKeyCode: UInt16,
        modifierFlags: NSEvent.ModifierFlags,
        onRecorded: @escaping (HotkeyShortcut) -> Void
    ) -> Bool {
        guard isRecording else { return false }

        if type == .flagsChanged {
            let carbonMods = Self.carbonModifiers(from: modifierFlags)
            liveModifiersDisplay = HotkeyShortcut.modifierDisplayString(for: carbonMods)
            if !liveModifiersDisplay.isEmpty {
                validationMessage = nil
            }
            return false
        }

        let keyCode = UInt32(rawKeyCode)
        let carbonMods = Self.carbonModifiers(from: modifierFlags)

        if keyCode == UInt32(kVK_Escape) && carbonMods == 0 {
            validationMessage = nil
            stopRecording()
            return true
        }

        if HotkeyShortcut.isModifierOnlyKeyCode(keyCode) {
            return true
        }

        if let error = HotkeyShortcut.validate(keyCode: keyCode, carbonModifiers: carbonMods) {
            validationMessage = error
            return true
        }

        if let shortcut = HotkeyShortcut.make(keyCode: keyCode, carbonModifiers: carbonMods) {
            validationMessage = nil
            onRecorded(shortcut)
            stopRecording()
            return true
        }

        validationMessage = "That key can't be used as a global shortcut."
        return true
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        let masked = flags.intersection(.deviceIndependentFlagsMask)
        if masked.contains(.control) { carbon |= UInt32(controlKey) }
        if masked.contains(.option) { carbon |= UInt32(optionKey) }
        if masked.contains(.shift) { carbon |= UInt32(shiftKey) }
        if masked.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon
    }
}
