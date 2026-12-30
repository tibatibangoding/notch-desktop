import AppKit
import SwiftUI

struct AboutSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var updateChecker: UpdateCheckerService

    @State private var showAppcastEditor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionCard {
                HStack(spacing: 16) {
                    TibaNotchLogoEmblem(size: 64)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("Tiba Tiba ")
                                .font(.system(size: 21, weight: .bold))
                                .foregroundColor(.white)

                            VStack(spacing: 2) {
                                Text("Notch")
                                    .font(.system(size: 21, weight: .bold))
                                    .foregroundColor(.white)
                                Capsule()
                                    .fill(NotchTheme.accentBlue)
                                    .frame(width: 52, height: 2.5)
                            }
                        }

                        Text("Version \(updateChecker.currentVersion) (Build \(updateChecker.buildNumber))")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.60))

                        HStack(spacing: 6) {
                            Text("macOS 12.0+ Monterey · Universal")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(NotchTheme.accentBlue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(NotchTheme.accentBlue.opacity(0.14))
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(NotchTheme.accentBlue.opacity(0.28), lineWidth: 0.75)
                                )

                            Text(updateChecker.runtimeArchitecture)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.70))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(SettingsPalette.recessedFill)
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(SettingsPalette.cardBorder, lineWidth: 0.75)
                                )
                        }
                        .padding(.top, 2)
                    }

                    Spacer()
                }
                .padding(.vertical, 4)
            }

            SettingsSectionCard(
                "Software Updates",
                footer: "Compatible with Sparkle-style appcast XML feeds."
            ) {
                SettingsToggleRow(
                    title: "Automatically check for updates",
                    subtitle: "Periodically check the configured appcast feed for new releases.",
                    isOn: $settingsStore.settings.autoCheckUpdates
                )

                SettingsCardDivider()

                DisclosureGroup("Appcast Feed URL", isExpanded: $showAppcastEditor) {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField(
                            "https://tibatibangoding.dev/tibatibanotch/appcast.xml",
                            text: $settingsStore.settings.appcastURL
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))

                SettingsCardDivider()

                HStack(spacing: 10) {
                    Button {
                        let feedURL = settingsStore.settings.appcastURL
                        Task {
                            await updateChecker.checkForUpdates(appcastURLString: feedURL)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if updateChecker.isChecking {
                                ProgressView()
                                    .scaleEffect(0.65)
                                    .frame(width: 14, height: 14)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(updateChecker.isChecking ? "Checking…" : "Check for Updates")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(updateChecker.isChecking)

                    if let releaseURL = updateChecker.releaseURL {
                        Button("Open Download") {
                            NSWorkspace.shared.open(releaseURL)
                        }
                        .buttonStyle(.bordered)
                    }

                    Spacer()

                    if let lastChecked = updateChecker.lastCheckedAt {
                        Text("Checked \(Self.lastCheckedFormatter.string(from: lastChecked))")
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.48))
                    }
                }

                if let message = updateChecker.statusMessage, !message.isEmpty {
                    HStack(spacing: 6) {
                        if updateChecker.availableVersion != nil {
                            Image(systemName: "sparkles")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(NotchTheme.successGreen)
                        }
                        Text(message)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(updateChecker.availableVersion != nil ? NotchTheme.successGreen : Color.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                Spacer()
                Text("Tiba Tiba Notch · Crafted by Tiba Tiba Ngoding")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.44))
                Spacer()
            }
            .padding(.top, 6)
        }
    }

    private static let lastCheckedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()
}
