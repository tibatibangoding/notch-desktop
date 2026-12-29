import AppKit
import Carbon.HIToolbox
import SwiftUI

struct GeneralSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore

    @State private var connectedScreens: [(id: String, name: String)] = []
    @State private var showResetConfirmation = false

    private static let hotkeyPresets: [HotkeyShortcut] = [
        HotkeyShortcut(
            keyCode: UInt32(kVK_ANSI_N),
            modifiers: UInt32(optionKey | shiftKey),
            displayString: "⌥⇧N"
        ),
        HotkeyShortcut(
            keyCode: UInt32(kVK_Space),
            modifiers: UInt32(controlKey | optionKey),
            displayString: "⌃⌥Space"
        ),
        HotkeyShortcut(
            keyCode: UInt32(kVK_ANSI_N),
            modifiers: UInt32(optionKey | cmdKey),
            displayString: "⌥⌘N"
        ),
        HotkeyShortcut(
            keyCode: UInt32(kVK_ANSI_N),
            modifiers: UInt32(controlKey | shiftKey),
            displayString: "⌃⇧N"
        ),
        HotkeyShortcut(
            keyCode: UInt32(kVK_ANSI_J),
            modifiers: UInt32(cmdKey | shiftKey),
            displayString: "⌘⇧J"
        )
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSectionCard("Startup & Display") {
                Toggle(isOn: launchAtLoginBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch at Login")
                            .font(.system(size: 13, weight: .medium))
                        Text("Automatically start Tiba Tiba Notch when you sign in to macOS.")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                }
                .toggleStyle(.switch)

                Divider()

                HStack {
                    Text("Notch Display")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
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
                    .frame(width: 210)
                }

                Divider()

                HStack {
                    Text("Fullscreen Behavior")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Picker("", selection: $settingsStore.settings.fullscreenBehavior) {
                        ForEach(FullscreenBehavior.allCases) { behavior in
                            Text(behavior.displayName).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 210)
                }
            }

            SettingsSectionCard(
                "Interaction",
                footer: "Hover delay controls how long the pointer must rest on the notch before expanding."
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Hover Delay")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text("\(settingsStore.settings.hoverDelayMs) ms")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundColor(.accentColor)
                            .frame(minWidth: 56, alignment: .trailing)
                    }

                    Slider(value: hoverDelayBinding, in: 0...800, step: 20)
                }

                Divider()

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Global Toggle Hotkey")
                            .font(.system(size: 13, weight: .medium))
                        Text("Current shortcut: \(settingsStore.settings.globalHotkey.displayString)")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    Text(settingsStore.settings.globalHotkey.displayString)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.25))
                        )

                    Picker("", selection: hotkeyPresetBinding) {
                        ForEach(Self.hotkeyPresets, id: \.displayString) { preset in
                            Text(preset.displayString).tag(preset.displayString)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 112)
                }
            }

            SettingsSectionCard("Defaults") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Settings")
                            .font(.system(size: 13, weight: .medium))
                        Text("Restore all tabs to their factory default values.")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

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
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshConnectedScreens()
        }
        .alert("Reset All Settings?", isPresented: $showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                settingsStore.resetToDefaults()
                settingsStore.applyLaunchAtLogin(settingsStore.settings.launchAtLogin)
            }
        } message: {
            Text("All preferences across General, AI Agents, Media, Discord, Converter, and About will revert to defaults.")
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

    private var hotkeyPresetBinding: Binding<String> {
        Binding(
            get: {
                if let match = Self.hotkeyPresets.first(where: { $0 == settingsStore.settings.globalHotkey }) {
                    return match.displayString
                }
                return settingsStore.settings.globalHotkey.displayString
            },
            set: { selectedDisplay in
                if let match = Self.hotkeyPresets.first(where: { $0.displayString == selectedDisplay }) {
                    settingsStore.settings.globalHotkey = match
                }
            }
        )
    }

    private func refreshConnectedScreens() {
        var result: [(id: String, name: String)] = []
        var seen: Set<String> = []
        for screen in NSScreen.screens {
            let identifier = NotchGeometry.screenIdentifier(for: screen)
            guard seen.insert(identifier).inserted else { continue }
            result.append((id: identifier, name: screen.localizedName))
        }
        connectedScreens = result
    }
}
