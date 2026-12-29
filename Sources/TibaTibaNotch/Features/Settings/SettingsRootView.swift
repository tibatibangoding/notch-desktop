import AppKit
import Combine
import SwiftUI

public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case agents
    case media
    case discord
    case converter
    case about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general:
            return "General"
        case .agents:
            return "AI Agents"
        case .media:
            return "Media"
        case .discord:
            return "Discord"
        case .converter:
            return "Converter"
        case .about:
            return "About"
        }
    }

    public var iconName: String {
        switch self {
        case .general:
            return "gearshape.fill"
        case .agents:
            return "terminal.fill"
        case .media:
            return "music.note"
        case .discord:
            return "bubble.left.and.bubble.right.fill"
        case .converter:
            return "arrow.triangle.2.circlepath"
        case .about:
            return "info.circle.fill"
        }
    }
}

@MainActor
public final class SettingsNavigationModel: ObservableObject {
    @Published public var selectedTab: SettingsTab

    public init(selectedTab: SettingsTab = .general) {
        self.selectedTab = selectedTab
    }
}

public struct SettingsRootView: View {
    @ObservedObject private var navigation: SettingsNavigationModel
    @ObservedObject private var settingsStore: SettingsStore
    @ObservedObject private var queueManager: AgentQueueManager
    @ObservedObject private var hookInstaller: HookInstallerService
    @ObservedObject private var mediaManager: MediaControllerManager
    @ObservedObject private var discordWebManager: DiscordWebViewManager
    @ObservedObject private var discordManager: DiscordRPCManager
    @ObservedObject private var converterManager: ConverterManager
    @ObservedObject private var updateChecker: UpdateCheckerService

    public init(
        navigation: SettingsNavigationModel,
        settingsStore: SettingsStore,
        queueManager: AgentQueueManager,
        hookInstaller: HookInstallerService,
        mediaManager: MediaControllerManager,
        discordWebManager: DiscordWebViewManager,
        discordManager: DiscordRPCManager,
        converterManager: ConverterManager,
        updateChecker: UpdateCheckerService
    ) {
        self.navigation = navigation
        self.settingsStore = settingsStore
        self.queueManager = queueManager
        self.hookInstaller = hookInstaller
        self.mediaManager = mediaManager
        self.discordWebManager = discordWebManager
        self.discordManager = discordManager
        self.converterManager = converterManager
        self.updateChecker = updateChecker
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detailPane
        }
        .frame(minWidth: 620, minHeight: 440)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(NotchTheme.accentBlue)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(NotchTheme.accentBlue.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("Tiba Tiba Notch")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("Settings")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 10)

            ForEach(SettingsTab.allCases) { tab in
                sidebarButton(for: tab)
            }

            Spacer()

            Text("v\(updateChecker.currentVersion) (\(updateChecker.buildNumber))")
                .font(.system(size: 10, weight: .regular, design: .monospaced))
                .foregroundColor(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .frame(width: 172)
        .frame(maxHeight: .infinity)
        .background(SettingsSidebarMaterial())
    }

    private func sidebarButton(for tab: SettingsTab) -> some View {
        let isSelected = navigation.selectedTab == tab
        return Button {
            navigation.selectedTab = tab
        } label: {
            HStack(spacing: 8) {
                if tab == .discord {
                    DiscordLogoIcon(size: 14)
                        .foregroundColor(isSelected ? .white : .secondary)
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: tab.iconName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(isSelected ? .white : .secondary)
                        .frame(width: 18, height: 18)
                }

                Text(tab.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .white : .primary)

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    private var detailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    if navigation.selectedTab == .discord {
                        DiscordLogoIcon(size: 17)
                            .foregroundColor(.accentColor)
                    } else {
                        Image(systemName: navigation.selectedTab.iconName)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.accentColor)
                    }
                    Text(navigation.selectedTab.title)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.primary)
                    Spacer()
                }
                .padding(.bottom, 2)

                switch navigation.selectedTab {
                case .general:
                    GeneralSettingsTab(settingsStore: settingsStore)
                case .agents:
                    AgentsSettingsTab(
                        settingsStore: settingsStore,
                        queueManager: queueManager,
                        hookInstaller: hookInstaller
                    )
                case .media:
                    MediaSettingsTab(
                        settingsStore: settingsStore,
                        mediaManager: mediaManager
                    )
                case .discord:
                    DiscordSettingsTab(
                        settingsStore: settingsStore,
                        discordWebManager: discordWebManager,
                        discordManager: discordManager
                    )
                case .converter:
                    ConverterSettingsTab(
                        settingsStore: settingsStore,
                        converterManager: converterManager
                    )
                case .about:
                    AboutSettingsTab(
                        settingsStore: settingsStore,
                        updateChecker: updateChecker
                    )
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

// MARK: - Shared Native macOS 12 Settings Components

struct SettingsSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct SettingsSectionCard<Content: View>: View {
    let title: String?
    let footer: String?
    @ViewBuilder let content: () -> Content

    init(
        _ title: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title = title, !title.isEmpty {
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 1)
            )

            if let footer = footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsStatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(color.opacity(0.14))
        )
    }
}
