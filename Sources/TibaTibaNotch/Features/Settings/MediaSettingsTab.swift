import AppKit
import SwiftUI

struct MediaSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var mediaManager: MediaControllerManager
    @ObservedObject private var youtubeMusic: YouTubeMusicProvider

    @State private var extensionNote: String? = nil

    init(settingsStore: SettingsStore, mediaManager: MediaControllerManager) {
        self.settingsStore = settingsStore
        self.mediaManager = mediaManager
        self._youtubeMusic = ObservedObject(wrappedValue: mediaManager.youtubeMusic)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSectionCard(
                "Player Priority",
                footer: "When multiple players are active, Tiba Tiba Notch prioritizes sources from top to bottom."
            ) {
                VStack(spacing: 6) {
                    let ordered = MediaSource.normalizedPriority(settingsStore.settings.mediaPriority)
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { index, source in
                        HStack(spacing: 10) {
                            Text("\(index + 1).")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: 20, alignment: .trailing)

                            MediaSourceIcon(source: source, size: 18)
                                .frame(width: 20, height: 20)

                            Text(source.displayName)
                                .font(.system(size: 13, weight: .medium))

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
                        .padding(.vertical, 3)

                        if index < ordered.count - 1 {
                            Divider()
                        }
                    }
                }
            }

            SettingsSectionCard("YouTube Music Web Bridge") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Companion Extension")
                            .font(.system(size: 13, weight: .medium))

                        SettingsStatusBadge(
                            text: mediaManager.isYTMusicBridgeConnected ? "Connected" : "Standby",
                            color: mediaManager.isYTMusicBridgeConnected ? NotchTheme.successGreen : NotchTheme.warningAmber
                        )

                        Spacer()
                    }

                    Text("All installed browsers are scanned automatically (Chrome, Arc, Brave, Edge, Vivaldi, Opera, Safari, Orion, Dia, Firefox, Zen, etc.). The companion extension adds live progress, artwork, and seek on Chromium and Firefox/Zen browsers.")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !youtubeMusic.detectedRunningBrowserNames.isEmpty {
                        Text("Detected running: \(youtubeMusic.detectedRunningBrowserNames.joined(separator: ", "))")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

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
                    } else if !youtubeMusic.jsDisabledBrowserNames.isEmpty && !mediaManager.isYTMusicBridgeConnected {
                        Text(Self.jsDisabledTipText(for: youtubeMusic.jsDisabledBrowserNames))
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(alignment: .center, spacing: 10) {
                        if let heartbeat = youtubeMusic.lastBridgeHeartbeat {
                            Text("Last heartbeat: \(Self.timestampFormatter.string(from: heartbeat))")
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundColor(.secondary)
                        } else {
                            Text("No bridge heartbeat received yet. Browser fallback remains active.")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer()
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

                    Text("Zen / Firefox: open about:debugging#/runtime/this-firefox → click Load Temporary Add-on…\nSelect manifest.json inside ytmusic-bridge-firefox (Manifest V2 auto-enables localhost access).")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let note = extensionNote, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsSectionCard("Display Behavior") {
                Toggle(isOn: $settingsStore.settings.autoHideMediaWhenPaused) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-hide indicator when paused")
                            .font(.system(size: 13, weight: .medium))
                        Text("Collapse the notch media indicator when playback is paused.")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(.secondary)
                    }
                }
                .toggleStyle(.switch)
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
        let relativePath = "CompanionExtension/\(folderName)"

        var candidateURLs: [URL] = []

        if let resourceURL = Bundle.main.resourceURL {
            candidateURLs.append(resourceURL.appendingPathComponent(folderName, isDirectory: true))
            candidateURLs.append(resourceURL.appendingPathComponent(relativePath, isDirectory: true))
        }

        var walkURL = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        for _ in 0..<5 {
            candidateURLs.append(walkURL.appendingPathComponent(relativePath, isDirectory: true))
            let parent = walkURL.deletingLastPathComponent()
            if parent.path == walkURL.path { break }
            walkURL = parent
        }

        var walkBundle = Bundle.main.bundleURL.deletingLastPathComponent()
        for _ in 0..<5 {
            candidateURLs.append(walkBundle.appendingPathComponent(relativePath, isDirectory: true))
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
            pasteboard.setString(relativePath, forType: .string)
            extensionNote = "Extension folder not found at default locations. Copied '\(relativePath)' to clipboard."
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
