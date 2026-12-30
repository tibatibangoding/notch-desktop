import AppKit
import Carbon.HIToolbox
import SwiftUI

struct GeneralSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    var onOpenMascotCustomization: (() -> Void)? = nil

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

                SettingsRow(
                    title: "Global Toggle Hotkey",
                    subtitle: "Expand or collapse the notch from anywhere."
                ) {
                    Picker("", selection: hotkeyPresetBinding) {
                        ForEach(availableHotkeyOptions, id: \.displayString) { preset in
                            Text(preset.displayString).tag(preset.displayString)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 120)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "Show Tiba Notch Mascot",
                    subtitle: "Display the animated Tiba mascot in the idle notch and media player."
                ) {
                    HStack(spacing: 10) {
                        if let onOpenMascotCustomization = onOpenMascotCustomization {
                            Button("Customize…") {
                                onOpenMascotCustomization()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Toggle("", isOn: $settingsStore.settings.showIdleMascot)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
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

    private var availableHotkeyOptions: [HotkeyShortcut] {
        let current = settingsStore.settings.globalHotkey
        if Self.hotkeyPresets.contains(current) {
            return Self.hotkeyPresets
        }
        return [current] + Self.hotkeyPresets
    }

    private var hotkeyPresetBinding: Binding<String> {
        Binding(
            get: {
                let options = availableHotkeyOptions
                if let match = options.first(where: { $0 == settingsStore.settings.globalHotkey }) {
                    return match.displayString
                }
                return settingsStore.settings.globalHotkey.displayString
            },
            set: { selectedDisplay in
                if let match = availableHotkeyOptions.first(where: { $0.displayString == selectedDisplay }) {
                    settingsStore.settings.globalHotkey = match
                }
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
