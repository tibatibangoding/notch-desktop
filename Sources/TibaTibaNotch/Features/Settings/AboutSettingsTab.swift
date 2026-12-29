import AppKit
import SwiftUI

struct AboutSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var updateChecker: UpdateCheckerService

    @State private var showAppcastEditor = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSectionCard {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [NotchTheme.accentBlue, Color(hex: "#5856D6")],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 56, height: 56)

                        Image(systemName: "macwindow.on.rectangle")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundColor(.white)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Tiba Tiba Notch")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.primary)

                        Text("Version \(updateChecker.currentVersion) (Build \(updateChecker.buildNumber))")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("macOS 12.0+ Monterey · Universal (Apple Silicon & Intel)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(NotchTheme.accentBlue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(NotchTheme.accentBlue.opacity(0.12))
                                )

                            Text(updateChecker.runtimeArchitecture)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    Capsule()
                                        .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                                )
                        }
                        .padding(.top, 2)
                    }

                    Spacer()
                }
            }

            SettingsSectionCard(
                "Software Updates",
                footer: "Compatible with Sparkle-style appcast XML feeds."
            ) {
                Toggle(isOn: $settingsStore.settings.autoCheckUpdates) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatically check for updates")
                            .font(.system(size: 13, weight: .medium))
                        Text("Periodically check the configured appcast feed for new releases.")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                }
                .toggleStyle(.switch)

                Divider()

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

                Divider()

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
                            .foregroundColor(.secondary)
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
                            .foregroundColor(updateChecker.availableVersion != nil ? NotchTheme.successGreen : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack {
                Spacer()
                Text("Tiba Tiba Notch by Tiba Tiba Ngoding")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.top, 8)
        }
    }

    private static let lastCheckedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()
}
