import AppKit
import Combine
import SwiftUI

public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case mascot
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
        case .mascot:
            return "Mascot"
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

    public var subtitle: String {
        switch self {
        case .general:
            return "Display, hover timing, shortcuts, and notch mascot."
        case .mascot:
            return "Customize mascot colors, presets, and live expressions."
        case .agents:
            return "Local hook server, one-click hook setup, and active coding agents."
        case .media:
            return "Playback source priority and YouTube Music browser bridge."
        case .discord:
            return "Embedded OLED Discord Web client and optional Desktop voice RPC."
        case .converter:
            return "Default output folder, quality preset, and local CLI tools."
        case .about:
            return "Version, system architecture, and software updates."
        }
    }

    public var iconName: String {
        switch self {
        case .general:
            return "gearshape.fill"
        case .mascot:
            return "paintpalette.fill"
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

    public var accentColor: Color {
        switch self {
        case .general:
            return NotchTheme.accentBlue
        case .mascot:
            return Color(hex: "#FFB81C")
        case .agents:
            return Color(hex: "#D97757")
        case .media:
            return Color(hex: "#FA233B")
        case .discord:
            return Color(hex: "#5865F2")
        case .converter:
            return NotchTheme.successGreen
        case .about:
            return NotchTheme.accentBlue
        }
    }
}

enum SettingsPalette {
    static let canvas = Color(hex: "#121419")
    static let cardFill = Color(hex: "#1A1D24")
    static let recessedFill = Color(hex: "#13161C")
    static let cardBorder = Color.white.opacity(0.085)
    static let divider = Color.white.opacity(0.07)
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
    private let settingsStore: SettingsStore
    private let queueManager: AgentQueueManager
    private let hookInstaller: HookInstallerService
    private let mediaManager: MediaControllerManager
    private let discordWebManager: DiscordWebViewManager
    private let discordManager: DiscordRPCManager
    private let converterManager: ConverterManager
    private let updateChecker: UpdateCheckerService

    @State private var hoveredTab: SettingsTab? = nil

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
            Rectangle()
                .fill(SettingsPalette.divider)
                .frame(width: 1)
            detailPane
        }
        .frame(minWidth: 700, minHeight: 500)
        .background(SettingsPalette.canvas)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                TibaNotchLogoEmblem(size: 32)

                VStack(alignment: .leading, spacing: 1) {
                    Text("Tiba Tiba Notch")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("Command Hub")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 36)
            .padding(.bottom, 10)

            SettingsCardDivider()
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

            VStack(spacing: 3) {
                ForEach(SettingsTab.allCases) { tab in
                    sidebarButton(for: tab)
                }
            }

            Spacer(minLength: 12)

            SettingsCardDivider()
                .padding(.horizontal, 12)
                .padding(.bottom, 10)

            Text("v\(updateChecker.currentVersion) · Build \(updateChecker.buildNumber)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.42))
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .frame(width: 210)
        .frame(maxHeight: .infinity)
        .background(SettingsSidebarMaterial())
    }

    private func sidebarButton(for tab: SettingsTab) -> some View {
        let isSelected = navigation.selectedTab == tab
        let isHovered = hoveredTab == tab

        return Button {
            navigation.selectedTab = tab
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? tab.accentColor.opacity(0.24) : tab.accentColor.opacity(0.14))
                        .frame(width: 22, height: 22)

                    if tab == .discord {
                        DiscordLogoIcon(size: 12.5)
                            .foregroundColor(isSelected ? .white : tab.accentColor)
                    } else {
                        Image(systemName: tab.iconName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(isSelected ? .white : tab.accentColor)
                    }
                }

                Text(tab.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .white : Color.white.opacity(isHovered ? 0.94 : 0.78))
                    .lineLimit(1)

                Spacer(minLength: 4)

                sidebarStatusDot(for: tab)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isSelected
                            ? NotchTheme.accentBlue.opacity(0.18)
                            : (isHovered ? Color.white.opacity(0.06) : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isSelected ? NotchTheme.accentBlue.opacity(0.35) : Color.clear,
                        lineWidth: 0.75
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .onHover { hovering in
            if hovering {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
    }

    @ViewBuilder
    private func sidebarStatusDot(for tab: SettingsTab) -> some View {
        switch tab {
        case .agents:
            SidebarAgentsStatusDot(queueManager: queueManager)
        case .media:
            SidebarMediaStatusDot(mediaManager: mediaManager)
        case .discord:
            SidebarDiscordStatusDot(discordWebManager: discordWebManager)
        case .general, .mascot, .converter, .about:
            EmptyView()
        }
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if navigation.selectedTab == .mascot {
            MascotSettingsTab(settingsStore: settingsStore)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(SettingsPalette.canvas)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SettingsDetailHeader(tab: navigation.selectedTab)

                    switch navigation.selectedTab {
                    case .general:
                        GeneralSettingsTab(
                            settingsStore: settingsStore,
                            onOpenMascotCustomization: {
                                navigation.selectedTab = .mascot
                            }
                        )
                    case .mascot:
                        EmptyView()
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
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsPalette.canvas)
        }
    }
}

struct SettingsDetailHeader: View {
    let tab: SettingsTab

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tab.accentColor.opacity(0.16))
                    .frame(width: 32, height: 32)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(tab.accentColor.opacity(0.30), lineWidth: 0.75)
                    )

                if tab == .discord {
                    DiscordLogoIcon(size: 16)
                        .foregroundColor(tab.accentColor)
                } else {
                    Image(systemName: tab.iconName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(tab.accentColor)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(.white)

                Text(tab.subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.56))
            }

            Spacer(minLength: 0)
        }
        .padding(.bottom, 2)
    }
}

// MARK: - Leaf Live Status Dots (Isolated Observation)

private struct SidebarAgentsStatusDot: View {
    @ObservedObject var queueManager: AgentQueueManager

    var body: some View {
        if queueManager.serverIsRunning {
            Circle()
                .fill(NotchTheme.successGreen)
                .frame(width: 6, height: 6)
        }
    }
}

private struct SidebarMediaStatusDot: View {
    @ObservedObject var mediaManager: MediaControllerManager

    var body: some View {
        if mediaManager.isYTMusicBridgeConnected {
            Circle()
                .fill(NotchTheme.successGreen)
                .frame(width: 6, height: 6)
        }
    }
}

private struct SidebarDiscordStatusDot: View {
    @ObservedObject var discordWebManager: DiscordWebViewManager

    var body: some View {
        if discordWebManager.isWebViewActive {
            Circle()
                .fill(NotchTheme.successGreen)
                .frame(width: 6, height: 6)
        }
    }
}

// MARK: - Official Tiba Tiba Notch Emblem

struct TibaNotchLogoEmblem: View {
    let size: CGFloat

    var body: some View {
        let cornerRadius = (size * 0.24).rounded()
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white, Color(hex: "#F5F7FB"), Color(hex: "#E4E9F2")],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.45), lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(0.35), radius: size * 0.14, x: 0, y: 2)

            Canvas { context, canvasSize in
                let bw = canvasSize.width * 0.82
                let bh = bw / 2.34
                let cx = canvasSize.width * 0.5
                let cy = canvasSize.height * 0.5

                var bodyCtx = context
                bodyCtx.translateBy(x: cx, y: cy)

                let path = NotchMascotEngine.wingedNotchPath(width: bw, height: bh)
                bodyCtx.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [Color(hex: "#1B1F28"), Color(hex: "#0B0D12")]),
                        startPoint: CGPoint(x: 0, y: -bh * 0.5),
                        endPoint: CGPoint(x: 0, y: bh * 0.5)
                    )
                )
                bodyCtx.fill(
                    path,
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color.white.opacity(0.11), location: 0),
                            .init(color: .clear, location: 1)
                        ]),
                        startPoint: CGPoint(x: 0, y: -bh * 0.5),
                        endPoint: CGPoint(x: 0, y: -bh * 0.05)
                    )
                )
                bodyCtx.stroke(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [Color.white.opacity(0.20), NotchTheme.accentBlue.opacity(0.30)]),
                        startPoint: CGPoint(x: 0, y: -bh * 0.5),
                        endPoint: CGPoint(x: 0, y: bh * 0.5)
                    ),
                    style: StrokeStyle(lineWidth: max(0.65, bh * 0.045), lineJoin: .round)
                )

                var faceCtx = bodyCtx
                faceCtx.clip(to: path)

                let eyeY = bh * 0.02
                let leftX = -bw * 0.098
                let rightX = bw * 0.130

                // 3 golden sparks cleanly separated inside silhouette
                let sparkOrigin = CGPoint(x: leftX - bw * 0.030, y: eyeY - bh * 0.11)
                for degrees in [-96.0, -133.0, -170.0] {
                    let rad = CGFloat(degrees * .pi / 180.0)
                    let innerR = bh * 0.125
                    let outerR = bh * 0.232
                    var ray = Path()
                    ray.move(to: CGPoint(x: sparkOrigin.x + cos(rad) * innerR, y: sparkOrigin.y + sin(rad) * innerR))
                    ray.addLine(to: CGPoint(x: sparkOrigin.x + cos(rad) * outerR, y: sparkOrigin.y + sin(rad) * outerR))
                    faceCtx.stroke(
                        ray,
                        with: .color(Color(hex: "#FFB81C")),
                        style: StrokeStyle(lineWidth: max(0.7, bh * 0.060), lineCap: .round)
                    )
                }

                // White '>' wink chevron
                let cw = bh * 0.095
                let ch = bh * 0.105
                var chevron = Path()
                chevron.move(to: CGPoint(x: leftX - cw, y: eyeY - ch))
                chevron.addLine(to: CGPoint(x: leftX + cw, y: eyeY))
                chevron.addLine(to: CGPoint(x: leftX - cw, y: eyeY + ch))
                faceCtx.stroke(
                    chevron,
                    with: .color(.white),
                    style: StrokeStyle(lineWidth: max(0.9, bh * 0.092), lineCap: .round, lineJoin: .round)
                )

                // White smile arc
                let smileR = bh * 0.145
                var smile = Path()
                smile.addArc(
                    center: CGPoint(x: bw * 0.005, y: bh * 0.24 - smileR * 0.65),
                    radius: smileR,
                    startAngle: .degrees(28),
                    endAngle: .degrees(152),
                    clockwise: false
                )
                faceCtx.stroke(
                    smile,
                    with: .color(.white),
                    style: StrokeStyle(lineWidth: max(0.85, bh * 0.082), lineCap: .round)
                )

                // Electric blue eye dot
                let dotD = bh * 0.255
                var dot = Path()
                dot.addEllipse(in: CGRect(x: rightX - dotD / 2, y: eyeY - dotD / 2, width: dotD, height: dotD))
                faceCtx.fill(dot, with: .color(NotchTheme.accentBlue))
            }
            .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Shared Native macOS 12 Settings Components

struct SettingsSidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .withinWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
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
        VStack(alignment: .leading, spacing: 7) {
            if let title = title, !title.isEmpty {
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.52))
                    .padding(.horizontal, 4)
            }

            VStack(alignment: .leading, spacing: 11) {
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(SettingsPalette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(SettingsPalette.cardBorder, lineWidth: 0.75)
            )

            if let footer = footer, !footer.isEmpty {
                Text(footer)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.46))
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsCardDivider: View {
    var body: some View {
        Rectangle()
            .fill(SettingsPalette.divider)
            .frame(height: 1)
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.content = content
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)

                if let subtitle = subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.54))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 14)

            content()
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool

    init(
        title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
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
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(color.opacity(0.14))
        )
        .overlay(
            Capsule()
                .stroke(color.opacity(0.25), lineWidth: 0.75)
        )
    }
}
