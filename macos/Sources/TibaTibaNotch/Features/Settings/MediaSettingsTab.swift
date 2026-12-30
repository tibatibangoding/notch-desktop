import AppKit
import SwiftUI

struct MediaSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var mediaManager: MediaControllerManager
    @ObservedObject private var youtubeMusic: YouTubeMusicProvider

    @State private var extensionNote: String? = nil
    @State private var showFirefoxGuide: Bool = false

    init(settingsStore: SettingsStore, mediaManager: MediaControllerManager) {
        self.settingsStore = settingsStore
        self.mediaManager = mediaManager
        self._youtubeMusic = ObservedObject(wrappedValue: mediaManager.youtubeMusic)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionCard(
                "Player Priority",
                footer: "When multiple players are active, Tiba Tiba Notch prioritizes sources from top to bottom."
            ) {
                VStack(spacing: 8) {
                    let ordered = MediaSource.normalizedPriority(settingsStore.settings.mediaPriority)
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { index, source in
                        HStack(spacing: 10) {
                            Text("\(index + 1)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.62))
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(SettingsPalette.recessedFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(SettingsPalette.cardBorder, lineWidth: 0.75)
                                )

                            ZStack {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color(hex: source.accentHex).opacity(0.12))
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                                    )

                                MediaSourceIcon(source: source, size: 18)
                            }

                            Text(source.displayName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(.white)

                            Spacer()

                            Button {
                                moveSource(at: index, direction: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(index == 0)
                            .help("Move up")

                            Button {
                                moveSource(at: index, direction: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(index == ordered.count - 1)
                            .help("Move down")
                        }
                        .padding(.vertical, 2)

                        if index < ordered.count - 1 {
                            SettingsCardDivider()
                        }
                    }
                }
            }

            SettingsSectionCard("YouTube Music Web Bridge") {
                SettingsRow(
                    title: "Companion Extension",
                    subtitle: "Adds live progress, artwork, and seek on Chromium & Firefox/Zen browsers."
                ) {
                    SettingsStatusBadge(
                        text: mediaManager.isYTMusicBridgeConnected ? "Connected" : "Standby",
                        color: mediaManager.isYTMusicBridgeConnected ? NotchTheme.successGreen : NotchTheme.warningAmber
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Detected running:")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.50))
                        Text(
                            youtubeMusic.detectedRunningBrowserNames.isEmpty
                                ? "None"
                                : youtubeMusic.detectedRunningBrowserNames.joined(separator: ", ")
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.84))
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 8) {
                        Text("Last heartbeat:")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.50))
                        if let heartbeat = youtubeMusic.lastBridgeHeartbeat {
                            Text(Self.timestampFormatter.string(from: heartbeat))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(NotchTheme.successGreen)
                        } else {
                            Text("Waiting (browser fallback active)")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(Color.white.opacity(0.62))
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SettingsPalette.recessedFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(SettingsPalette.cardBorder, lineWidth: 0.75)
                )

                if !youtubeMusic.automationDeniedBrowserNames.isEmpty {
                    let names = youtubeMusic.automationDeniedBrowserNames
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(NotchTheme.warningAmber)

                        Text("Automation permission denied for \(names.joined(separator: ", ")). Grant access in \(Self.automationPrivacyPath).")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(NotchTheme.warningAmber)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 4)

                        Button("Open Automation Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(NotchTheme.warningAmber.opacity(0.10))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(NotchTheme.warningAmber.opacity(0.28), lineWidth: 0.75)
                    )
                } else if !youtubeMusic.jsDisabledBrowserNames.isEmpty && !mediaManager.isYTMusicBridgeConnected {
                    Text(Self.jsDisabledTipText(for: youtubeMusic.jsDisabledBrowserNames))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.56))
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button("Reveal Chromium Extension") {
                        revealCompanionExtension(folderName: "ytmusic-bridge")
                    }
                    .buttonStyle(.bordered)

                    Button("Reveal Zen / Firefox Extension") {
                        revealCompanionExtension(folderName: "ytmusic-bridge-firefox")
                    }
                    .buttonStyle(.bordered)

                    Spacer()
                }

                SettingsCardDivider()

                DisclosureGroup("Firefox / Zen Setup Guide", isExpanded: $showFirefoxGuide) {
                    Text("Open about:debugging#/runtime/this-firefox → click Load Temporary Add-on…\nSelect manifest.json inside the revealed Firefox extension folder (Manifest V2 auto-enables localhost access).")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
                .font(.system(size: 12, weight: .medium))

                if let note = extensionNote, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsSectionCard("Display Behavior") {
                SettingsToggleRow(
                    title: "Auto-hide indicator when paused",
                    subtitle: "Collapse the notch media indicator when playback is paused.",
                    isOn: $settingsStore.settings.autoHideMediaWhenPaused
                )
            }
        }
        .onAppear {
            let normalized = MediaSource.normalizedPriority(settingsStore.settings.mediaPriority)
            if settingsStore.settings.mediaPriority != normalized {
                settingsStore.settings.mediaPriority = normalized
            }
        }
    }

    private func moveSource(at index: Int, direction: Int) {
        var list = MediaSource.normalizedPriority(settingsStore.settings.mediaPriority)
        let destination = index + direction
        guard list.indices.contains(index), list.indices.contains(destination) else { return }
        list.swapAt(index, destination)
        settingsStore.settings.mediaPriority = list
    }

    private func revealCompanionExtension(folderName: String) {
        let fm = FileManager.default
        let workspaceRelativePath: String
        switch folderName {
        case "ytmusic-bridge":
            workspaceRelativePath = "extensions/chrome"
        case "ytmusic-bridge-firefox":
            workspaceRelativePath = "extensions/firefox"
        default:
            workspaceRelativePath = "extensions/\(folderName)"
        }
        let legacyRelativePath = "CompanionExtension/\(folderName)"

        var candidateURLs: [URL] = []

        if let resourceURL = Bundle.main.resourceURL {
            candidateURLs.append(resourceURL.appendingPathComponent(folderName, isDirectory: true))
            candidateURLs.append(resourceURL.appendingPathComponent(legacyRelativePath, isDirectory: true))
        }

        var walkURL = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        for _ in 0..<6 {
            candidateURLs.append(walkURL.appendingPathComponent(workspaceRelativePath, isDirectory: true))
            candidateURLs.append(walkURL.appendingPathComponent(legacyRelativePath, isDirectory: true))
            let parent = walkURL.deletingLastPathComponent()
            if parent.path == walkURL.path { break }
            walkURL = parent
        }

        var walkBundle = Bundle.main.bundleURL.deletingLastPathComponent()
        for _ in 0..<7 {
            candidateURLs.append(walkBundle.appendingPathComponent(workspaceRelativePath, isDirectory: true))
            candidateURLs.append(walkBundle.appendingPathComponent(legacyRelativePath, isDirectory: true))
            let parent = walkBundle.deletingLastPathComponent()
            if parent.path == walkBundle.path { break }
            walkBundle = parent
        }

        if let found = candidateURLs.first(where: { fm.fileExists(atPath: $0.path) }) {
            NSWorkspace.shared.activateFileViewerSelecting([found])
            extensionNote = "Revealed \(found.path) in Finder."
        } else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(workspaceRelativePath, forType: .string)
            extensionNote = "Extension folder not found at default locations. Copied '\(workspaceRelativePath)' to clipboard."
        }
    }

    private static var automationPrivacyPath: String {
        if #available(macOS 13.0, *) {
            return "System Settings → Privacy & Security → Automation"
        } else {
            return "System Preferences → Security & Privacy → Privacy → Automation"
        }
    }

    private static func jsDisabledTipText(for names: [String]) -> String {
        let hasSafari = names.contains { $0.localizedCaseInsensitiveContains("safari") }
        if hasSafari && names.count == 1 {
            return "For instant playback & artwork in Safari: enable Develop → Allow JavaScript from Apple Events in Safari's menu bar."
        }
        if hasSafari {
            return "For full artwork & instant controls: enable Allow JavaScript from Apple Events (Safari: Develop menu; Chrome: View → Developer), or load the Chromium Extension below."
        }
        return "For full artwork & progress in \(names.joined(separator: ", ")): enable View → Developer → Allow JavaScript from Apple Events, or load the Chromium Extension below."
    }

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return formatter
    }()
}
