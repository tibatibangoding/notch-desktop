import AppKit
import SwiftUI

struct MascotSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore

    @StateObject private var anchorTracker = MascotAnchorTracker()
    @State private var previewMode: PreviewMode = .idle
    @State private var previewMediaSource: MediaSource = .appleMusic
    @State private var isHoveringPreview: Bool = false
    @State private var slapPulse: Int = 0
    @State private var winkPulse: Int = 0
    @State private var dizzyPulse: Int = 0
    @State private var interactionGlowHex: String? = nil
    @State private var interactionLabel: String? = nil
    @State private var linkEyes: Bool = true
    @State private var hoveredPreset: MascotColorPreset? = nil

    private enum PreviewMode: String, CaseIterable, Identifiable {
        case idle
        case dancing
        case pending

        var id: String { rawValue }

        var title: String {
            switch self {
            case .idle: return "Idle"
            case .dancing: return "Dancing"
            case .pending: return "Pending"
            }
        }

        var mood: NotchMascotMood {
            switch self {
            case .idle: return .calm
            case .dancing: return .dancing
            case .pending: return .agentPending
            }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let isWide = proxy.size.width >= 760
            if isWide {
                let usableWidth = min(1120, max(0, proxy.size.width - 48))
                let leftWidth = min(350, max(300, proxy.size.width * 0.34))
                let rightWidth = max(360, usableWidth - leftWidth - 20)

                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        SettingsDetailHeader(tab: .mascot)
                        livePreviewCard(stageHeight: 184, compactControls: true)
                        visibilityCard
                        Spacer(minLength: 0)
                    }
                    .frame(width: leftWidth)
                    .padding(.top, 24)
                    .padding(.bottom, 24)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            presetsCard(availableWidth: rightWidth)
                            bodyAndFrameCard
                            faceAndExpressionCard
                            effectsAndAccentsCard
                        }
                        .padding(.top, 24)
                        .padding(.bottom, 28)
                        .padding(.trailing, 2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: 1120, maxHeight: .infinity, alignment: .top)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            } else {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsDetailHeader(tab: .mascot)
                        livePreviewCard(stageHeight: 126, compactControls: false)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 14)

                    SettingsCardDivider()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            visibilityCard
                            presetsCard(availableWidth: max(320, proxy.size.width - 48))
                            bodyAndFrameCard
                            faceAndExpressionCard
                            effectsAndAccentsCard
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onAppear {
            syncLinkEyesFromCurrentAppearance()
        }
    }

    // MARK: - Live Preview

    private func livePreviewCard(stageHeight: CGFloat, compactControls: Bool) -> some View {
        let appearance = settingsStore.settings.mascotAppearance
        let activeMood = previewMode.mood
        let previewMediaHex = (previewMode == .dancing) ? previewMediaSource.accentHex : nil
        let glow = resolvedPreviewGlow(appearance: appearance)
        let canvasH: CGFloat = compactControls ? 70 : 58
        let canvasW: CGFloat = compactControls ? 148 : 126

        return SettingsSectionCard("Live Preview") {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.black)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.09), lineWidth: 0.75)
                    )

                VStack {
                    HStack {
                        statePill(appearance: appearance)
                        Spacer()
                        realScaleNotchBadge(
                            appearance: appearance,
                            mood: activeMood,
                            mediaHex: previewMediaHex
                        )
                    }
                    .padding(10)
                    Spacer()
                    Text("Click mascot to wink · Click 3× for dizzy")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.42))
                        .padding(.bottom, 9)
                }

                Button {
                    slapPulse &+= 1
                } label: {
                    NotchMascotView(
                        mood: activeMood,
                        mediaAccentHex: previewMediaHex,
                        appearance: appearance,
                        isActive: true,
                        isHovered: isHoveringPreview,
                        anchorScreenPointProvider: {
                            anchorTracker.screenCenter()
                        },
                        canvasSize: canvasH,
                        canvasWidth: canvasW,
                        slapPulse: slapPulse,
                        winkPulse: winkPulse,
                        dizzyPulse: dizzyPulse,
                        targetFPS: NotchMascotClock.expandedFPS,
                        onInteractionGlowHexChanged: { hex in
                            Task { @MainActor in
                                interactionGlowHex = hex
                                if let hex = hex {
                                    let normalized = MascotAppearance.normalizedHex(hex, fallback: "")
                                    let dizzyNorm = MascotAppearance.normalizedHex(appearance.dizzyAccentHex, fallback: "")
                                    interactionLabel = (normalized == dizzyNorm && normalized != MascotAppearance.normalizedHex(appearance.sparkHex, fallback: ""))
                                        ? "Dizzy"
                                        : (interactionLabel == "Dizzy" ? "Dizzy" : "Winking")
                                } else {
                                    interactionLabel = nil
                                }
                            }
                        }
                    )
                    .background(MascotAnchorProbe(tracker: anchorTracker))
                    .shadow(
                        color: glow.color.opacity(glow.opacity),
                        radius: 16,
                        x: 0,
                        y: 3
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointingHandCursor(true)
                .onHover { hovering in
                    isHoveringPreview = hovering
                }
            }
            .frame(height: stageHeight)

            if compactControls {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        modePickerButtons(expand: true)
                    }

                    if previewMode == .dancing {
                        mediaSourcePreviewRow(appearance: appearance)
                    }

                    HStack(spacing: 8) {
                        testWinkButton(appearance: appearance, expand: true)
                        testDizzyButton(appearance: appearance, expand: true)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        modePickerButtons(expand: false)
                    }

                    if previewMode == .dancing {
                        mediaSourcePreviewChips
                    }

                    Spacer(minLength: 6)

                    testWinkButton(appearance: appearance, expand: false)
                    testDizzyButton(appearance: appearance, expand: false)
                }
            }
        }
    }

    private func modePickerButtons(expand: Bool) -> some View {
        ForEach(PreviewMode.allCases) { mode in
            let isSelected = previewMode == mode
            Button {
                previewMode = mode
            } label: {
                Text(mode.title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .white : Color.white.opacity(0.62))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: expand ? .infinity : nil)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? NotchTheme.accentBlue.opacity(0.24) : Color.white.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(
                                isSelected ? NotchTheme.accentBlue.opacity(0.45) : Color.white.opacity(0.08),
                                lineWidth: 0.75
                            )
                    )
            }
            .buttonStyle(.plain)
            .pointingHandCursor(true)
        }
    }

    private func mediaSourcePreviewRow(appearance: MascotAppearance) -> some View {
        HStack(spacing: 6) {
            Text("Media Tint")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(Color.white.opacity(0.50))

            Spacer(minLength: 4)

            mediaSourcePreviewChips
        }
        .opacity(appearance.useMediaAccentWhenPlaying ? 1.0 : 0.45)
    }

    private var mediaSourcePreviewChips: some View {
        HStack(spacing: 5) {
            ForEach(MediaSource.allCases) { source in
                let selected = previewMediaSource == source
                Button {
                    previewMediaSource = source
                } label: {
                    MediaSourceIcon(source: source, size: 13)
                        .padding(3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? Color.white.opacity(0.14) : Color.white.opacity(0.04))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(
                                    selected ? Color.white.opacity(0.52) : Color.white.opacity(0.09),
                                    lineWidth: selected ? 1.0 : 0.75
                                )
                        )
                }
                .buttonStyle(.plain)
                .pointingHandCursor(true)
                .help("Preview \(source.displayName) dancing tint")
            }
        }
    }

    private func testWinkButton(appearance: MascotAppearance, expand: Bool) -> some View {
        let accent = accessibleBadgeColor(fromHex: appearance.sparkHex)
        return Button {
            interactionLabel = "Winking"
            winkPulse &+= 1
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                Text("Test Wink")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundColor(accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: expand ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(accent.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(accent.opacity(0.32), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
    }

    private func testDizzyButton(appearance: MascotAppearance, expand: Bool) -> some View {
        let accent = accessibleBadgeColor(fromHex: appearance.dizzyAccentHex)
        return Button {
            interactionLabel = "Dizzy"
            dizzyPulse &+= 1
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .semibold))
                Text("Test Dizzy")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundColor(accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: expand ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(accent.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(accent.opacity(0.32), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
    }

    private func statePill(appearance: MascotAppearance) -> some View {
        let label: String
        let dotColor: Color
        if let activeInteraction = interactionLabel, interactionGlowHex != nil {
            label = activeInteraction
            dotColor = Color(hex: interactionGlowHex ?? appearance.sparkHex)
        } else {
            switch previewMode {
            case .idle:
                label = "Idle"
                dotColor = accessibleBadgeColor(fromHex: appearance.leftEyeHex)
            case .dancing:
                label = "Dancing"
                let dancing = NotchMascotEngine.resolveDancingColors(
                    appearance: appearance,
                    mediaAccentHex: previewMediaSource.accentHex
                )
                dotColor = Color(hex: dancing.glowHex)
            case .pending:
                label = "Pending"
                dotColor = accessibleBadgeColor(fromHex: appearance.pendingBadgeHex)
            }
        }

        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.86))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(Color.white.opacity(0.08))
        )
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.12), lineWidth: 0.75)
        )
    }

    private func realScaleNotchBadge(
        appearance: MascotAppearance,
        mood: NotchMascotMood,
        mediaHex: String?
    ) -> some View {
        HStack(spacing: 6) {
            Text("1× Notch")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundColor(Color.white.opacity(0.45))

            NotchMascotView(
                mood: mood,
                mediaAccentHex: mediaHex,
                appearance: appearance,
                isActive: true,
                canvasSize: 22,
                canvasWidth: 38,
                targetFPS: NotchMascotClock.idleFPS
            )
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(Color.black)
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
            )
        }
    }

    private func resolvedPreviewGlow(appearance: MascotAppearance) -> (color: Color, opacity: Double) {
        if let overrideHex = interactionGlowHex {
            return (Color(hex: overrideHex), 0.56)
        }
        if previewMode == .dancing {
            let dancing = NotchMascotEngine.resolveDancingColors(
                appearance: appearance,
                mediaAccentHex: previewMediaSource.accentHex
            )
            return (Color(hex: dancing.glowHex), appearance.useMediaAccentWhenPlaying ? 0.42 : 0.32)
        }
        if previewMode == .pending {
            return (Color(hex: appearance.pendingBadgeHex), 0.40)
        }
        return (Color(hex: appearance.glowHex), 0.32)
    }

    // MARK: - Visibility & Reactivity

    private var visibilityCard: some View {
        SettingsSectionCard("Visibility & Reactivity") {
            SettingsToggleRow(
                title: "Show Tiba Notch Mascot",
                subtitle: "Display the animated Tiba mascot in the idle notch and media player.",
                isOn: $settingsStore.settings.showIdleMascot
            )

            SettingsCardDivider()

            SettingsToggleRow(
                title: "Sync Tint with Playing Media",
                subtitle: "Blend refined non-red media glow while dancing.",
                isOn: $settingsStore.settings.mascotAppearance.useMediaAccentWhenPlaying
            )
        }
    }

    // MARK: - Color Presets

    private func presetsCard(availableWidth: CGFloat) -> some View {
        let current = settingsStore.settings.mascotAppearance
        let matchedPreset = MascotColorPreset.matching(current)
        let isDefault = current == MascotAppearance.default
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 8),
            count: availableWidth >= 480 ? 5 : 4
        )
        let badgeColor = activePresetBadgeColor(for: current)

        return SettingsSectionCard("Color Presets") {
            HStack(spacing: 8) {
                SettingsStatusBadge(
                    text: matchedPreset?.displayName ?? "Custom Palette",
                    color: badgeColor
                )

                Spacer(minLength: 8)

                Button {
                    let randomized = MascotAppearance.randomized(
                        preservingMediaSync: current.useMediaAccentWhenPlaying
                    )
                    settingsStore.settings.mascotAppearance = randomized
                    linkEyes = randomized.leftEyeHex.uppercased() == randomized.rightEyeHex.uppercased()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Randomize")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    settingsStore.settings.mascotAppearance = .default
                    linkEyes = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Reset")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isDefault)
            }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(MascotColorPreset.allCases) { preset in
                    presetCard(preset, isSelected: matchedPreset == preset)
                }
            }
        }
    }

    private func activePresetBadgeColor(for appearance: MascotAppearance) -> Color {
        let eyeRGB = parseRGB(appearance.leftEyeHex)
        let sourceHex: String
        if NotchMascotEngine.relativeLuminance(eyeRGB) >= 0.22 {
            sourceHex = appearance.leftEyeHex
        } else if NotchMascotEngine.relativeLuminance(parseRGB(appearance.glowHex)) >= 0.16 {
            sourceHex = appearance.glowHex
        } else {
            sourceHex = appearance.rimHex
        }
        return accessibleBadgeColor(fromHex: sourceHex)
    }

    private func accessibleBadgeColor(fromHex hex: String) -> Color {
        let cardBG = NotchMascotRGB(r: 0.102, g: 0.114, b: 0.141) // #1A1D24
        return NotchMascotEngine.ensureContrast(
            foreground: parseRGB(hex),
            against: cardBG,
            minRatio: 4.5
        ).color
    }

    private func parseRGB(_ hex: String) -> NotchMascotRGB {
        guard let srgb = NSColor(Color(hex: hex)).usingColorSpace(.sRGB) else {
            return NotchMascotRGB(r: 0.039, g: 0.518, b: 1.0)
        }
        return NotchMascotRGB(r: srgb.redComponent, g: srgb.greenComponent, b: srgb.blueComponent)
    }

    private func presetCard(_ preset: MascotColorPreset, isSelected: Bool) -> some View {
        let isHovered = hoveredPreset == preset
        let appearance = preset.appearance
        let highlight = activePresetBadgeColor(for: appearance)

        return Button {
            let updated = settingsStore.settings.mascotAppearance.applyingColors(from: appearance)
            settingsStore.settings.mascotAppearance = updated
            linkEyes = updated.leftEyeHex.uppercased() == updated.rightEyeHex.uppercased()
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black)
                        .frame(height: 44)

                    MascotPresetThumbnail(appearance: appearance)
                        .frame(width: 58, height: 30)

                    if isSelected {
                        VStack {
                            HStack {
                                Spacer()
                                ZStack {
                                    Circle()
                                        .fill(highlight)
                                        .frame(width: 14, height: 14)
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundColor(contrastInk(for: highlight))
                                }
                                .padding(4)
                            }
                            Spacer()
                        }
                    }
                }

                Text(preset.displayName)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .white : Color.white.opacity(0.76))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.08) : (isHovered ? Color.white.opacity(0.05) : SettingsPalette.recessedFill))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isSelected ? highlight.opacity(0.85) : (isHovered ? Color.white.opacity(0.22) : Color.white.opacity(0.08)),
                        lineWidth: isSelected ? 1.25 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointingHandCursor(true)
        .onHover { hovering in
            if hovering {
                hoveredPreset = preset
            } else if hoveredPreset == preset {
                hoveredPreset = nil
            }
        }
    }

    // MARK: - Color Editor Cards

    private var bodyAndFrameCard: some View {
        SettingsSectionCard("Body & Frame") {
            MascotColorRow(
                title: "Body Top",
                subtitle: "Upper gradient tone of the mascot silhouette.",
                hex: $settingsStore.settings.mascotAppearance.bodyTopHex,
                swatches: ["#2A2E38", "#191B2E", "#172A26", "#2F1D2C", "#241B36", "#E5EAF2"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Body Bottom",
                subtitle: "Lower gradient tone for depth on OLED black.",
                hex: $settingsStore.settings.mascotAppearance.bodyBottomHex,
                swatches: ["#15171D", "#0B0C16", "#0B1513", "#170E16", "#110C1B", "#BAC4D4"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Outline Rim",
                subtitle: "Hairline edge stroke separating the body from the notch.",
                hex: $settingsStore.settings.mascotAppearance.rimHex,
                swatches: ["#0A84FF", "#00E5FF", "#2DD4BF", "#F472B6", "#F59E0B", "#E5E7EB"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Ambient Glow",
                subtitle: "Subtle shadow glow behind the mascot in calm state.",
                hex: $settingsStore.settings.mascotAppearance.glowHex,
                swatches: ["#0A84FF", "#00E5FF", "#34D399", "#A855F7", "#F59E0B", "#9CA3AF"]
            )
        }
    }

    private var faceAndExpressionCard: some View {
        SettingsSectionCard("Face & Expression") {
            SettingsRow(
                title: "Link Both Eyes",
                subtitle: "Turn off to set independent heterochromia eye colors."
            ) {
                HStack(spacing: 6) {
                    Image(systemName: "link")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(linkEyes ? NotchTheme.accentBlue : Color.white.opacity(0.4))
                    Toggle("", isOn: linkEyesBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            SettingsCardDivider()
            MascotColorRow(
                title: "Left Eye",
                subtitle: "Open circle and dancing arch color for the left eye.",
                hex: leftEyeBinding,
                swatches: ["#0A84FF", "#00E5FF", "#34D399", "#F472B6", "#FBBF24", "#141821"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Right Eye",
                subtitle: "Open circle, wink companion, and dancing arch color.",
                hex: rightEyeBinding,
                swatches: ["#0A84FF", "#FF2E93", "#34D399", "#C084FC", "#FBBF24", "#141821"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Wink Chevron (>)",
                subtitle: "Color of the left winking chevron on click 1–2.",
                hex: $settingsStore.settings.mascotAppearance.winkEyeHex,
                swatches: ["#FFFFFF", "#FFF176", "#ECFDF5", "#FFF1F2", "#0A84FF", "#E5E7EB"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Smile & Mouth",
                subtitle: "Color of the smile, wide mouth, and dizzy wave.",
                hex: $settingsStore.settings.mascotAppearance.mouthHex,
                swatches: ["#FFFFFF", "#E2F1FF", "#FFF1F2", "#FFFBEB", "#D1D5DB", "#141821"]
            )
        }
    }

    private var effectsAndAccentsCard: some View {
        SettingsSectionCard("Effects & Interactive Accents") {
            MascotColorRow(
                title: "Wink Sparks",
                subtitle: "Shown only during click-triggered wink (clicks 1–2).",
                hex: $settingsStore.settings.mascotAppearance.sparkHex,
                swatches: ["#FFB81C", "#FFEA00", "#FF6B00", "#38BDF8", "#FDE047", "#FFFFFF"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Dizzy Accent",
                subtitle: "Tint, glow, and right spiral eye color on 3× rapid clicks.",
                hex: $settingsStore.settings.mascotAppearance.dizzyAccentHex,
                swatches: ["#F472B6", "#FF2E93", "#A78BFA", "#FB7185", "#C084FC", "#38BDF8"]
            )
            SettingsCardDivider()
            MascotColorRow(
                title: "Agent Pending Badge",
                subtitle: "Exclamation badge and alert glow when an agent needs input.",
                hex: $settingsStore.settings.mascotAppearance.pendingBadgeHex,
                swatches: ["#FFB81C", "#F59E0B", "#00E5FF", "#30D158", "#FF453A", "#F3F4F6"]
            )
        }
    }

    // MARK: - Bindings & Helpers

    private var linkEyesBinding: Binding<Bool> {
        Binding(
            get: { linkEyes },
            set: { newValue in
                linkEyes = newValue
                if newValue {
                    settingsStore.settings.mascotAppearance.rightEyeHex = settingsStore.settings.mascotAppearance.leftEyeHex
                }
            }
        )
    }

    private var leftEyeBinding: Binding<String> {
        Binding(
            get: { settingsStore.settings.mascotAppearance.leftEyeHex },
            set: { newValue in
                settingsStore.settings.mascotAppearance.leftEyeHex = newValue
                if linkEyes {
                    settingsStore.settings.mascotAppearance.rightEyeHex = newValue
                }
            }
        )
    }

    private var rightEyeBinding: Binding<String> {
        Binding(
            get: { settingsStore.settings.mascotAppearance.rightEyeHex },
            set: { newValue in
                settingsStore.settings.mascotAppearance.rightEyeHex = newValue
                if linkEyes {
                    settingsStore.settings.mascotAppearance.leftEyeHex = newValue
                }
            }
        )
    }

    private func syncLinkEyesFromCurrentAppearance() {
        let appearance = settingsStore.settings.mascotAppearance
        linkEyes = appearance.leftEyeHex.uppercased() == appearance.rightEyeHex.uppercased()
    }

    private func contrastInk(for color: Color) -> Color {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return .black }
        let lum = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return lum > 0.45 ? .black : .white
    }
}

// MARK: - Color Row Control

private struct MascotColorRow: View {
    let title: String
    let subtitle: String
    @Binding var hex: String
    let swatches: [String]

    @State private var hexDraft: String = ""

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.white)

                Text(subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(Color.white.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                ForEach(swatches, id: \.self) { swatch in
                    let isSelected = hex.uppercased() == swatch.uppercased()
                    Button {
                        if hex.uppercased() != swatch.uppercased() {
                            hex = swatch.uppercased()
                        }
                    } label: {
                        Circle()
                            .fill(Color(hex: swatch))
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle()
                                    .stroke(
                                        isSelected ? Color.white : Color.white.opacity(0.20),
                                        lineWidth: isSelected ? 1.6 : 0.75
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor(true)
                    .help(swatch.uppercased())
                }
            }

            TextField("#000000", text: $hexDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .frame(width: 68)
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(SettingsPalette.recessedFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            MascotAppearance.isValidHex(hexDraft) ? Color.white.opacity(0.12) : NotchTheme.dangerRed.opacity(0.65),
                            lineWidth: 0.75
                        )
                )
                .onSubmit {
                    commitDraft()
                }
                .onChange(of: hexDraft) { draft in
                    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
                    if stripped.count == 6, MascotAppearance.isValidHex(trimmed) {
                        let normalized = MascotAppearance.normalizedHex(trimmed, fallback: hex)
                        if normalized != hex {
                            hex = normalized
                        }
                    }
                }

            ColorPicker("", selection: colorBinding, supportsOpacity: false)
                .labelsHidden()
                .frame(width: 28, height: 22)
        }
        .onAppear {
            hexDraft = hex.uppercased()
        }
        .onChange(of: hex) { newValue in
            let upper = newValue.uppercased()
            if hexDraft.uppercased() != upper {
                hexDraft = upper
            }
        }
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: { Color(hex: hex) },
            set: { newColor in
                let converted = newColor.toHexString(fallback: hex)
                if converted != hex {
                    hex = converted
                }
            }
        )
    }

    private func commitDraft() {
        if MascotAppearance.isValidHex(hexDraft) {
            let normalized = MascotAppearance.normalizedHex(hexDraft, fallback: hex)
            if normalized != hex {
                hex = normalized
            }
            hexDraft = normalized
        } else {
            hexDraft = hex.uppercased()
        }
    }
}

// MARK: - Preset Thumbnail

private struct MascotPresetThumbnail: View {
    let appearance: MascotAppearance

    var body: some View {
        Canvas { context, size in
            let bw = size.width * 0.88
            let bh = bw / 2.25
            var bodyCtx = context
            bodyCtx.translateBy(x: size.width * 0.5, y: size.height * 0.5)

            let bodyPath = NotchMascotEngine.wingedNotchPath(width: bw, height: bh)
            bodyCtx.fill(
                bodyPath,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: appearance.bodyTopHex), Color(hex: appearance.bodyBottomHex)]),
                    startPoint: CGPoint(x: 0, y: -bh * 0.5),
                    endPoint: CGPoint(x: 0, y: bh * 0.5)
                )
            )
            bodyCtx.stroke(
                bodyPath,
                with: .color(Color(hex: appearance.rimHex).opacity(0.65)),
                style: StrokeStyle(lineWidth: 0.9, lineJoin: .round)
            )

            var faceCtx = bodyCtx
            faceCtx.clip(to: bodyPath)

            let eyeY = -bh * 0.04
            let eyeD = bh * 0.24
            var leftEye = Path()
            leftEye.addEllipse(in: CGRect(x: -bw * 0.12 - eyeD / 2, y: eyeY - eyeD / 2, width: eyeD, height: eyeD))
            faceCtx.fill(leftEye, with: .color(Color(hex: appearance.leftEyeHex)))

            var rightEye = Path()
            rightEye.addEllipse(in: CGRect(x: bw * 0.12 - eyeD / 2, y: eyeY - eyeD / 2, width: eyeD, height: eyeD))
            faceCtx.fill(rightEye, with: .color(Color(hex: appearance.rightEyeHex)))

            let smileR = bh * 0.145
            var smile = Path()
            smile.addArc(
                center: CGPoint(x: 0, y: bh * 0.25 - smileR * 0.65),
                radius: smileR,
                startAngle: .degrees(28),
                endAngle: .degrees(152),
                clockwise: false
            )
            faceCtx.stroke(
                smile,
                with: .color(Color(hex: appearance.mouthHex)),
                style: StrokeStyle(lineWidth: max(1.0, bh * 0.08), lineCap: .round)
            )
        }
    }
}

// MARK: - Window-Coordinate Anchor Probe (Zero Layout Loops)

@MainActor
private final class MascotAnchorTracker: ObservableObject {
    weak var view: NSView?

    func screenCenter() -> CGPoint? {
        guard let view = view, let window = view.window else { return nil }
        let rectInWindow = view.convert(view.bounds, to: nil)
        let rectInScreen = window.convertToScreen(rectInWindow)
        return CGPoint(x: rectInScreen.midX, y: rectInScreen.midY)
    }
}

private final class PassiveAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private struct MascotAnchorProbe: NSViewRepresentable {
    let tracker: MascotAnchorTracker

    func makeNSView(context: Context) -> NSView {
        let view = PassiveAnchorNSView()
        tracker.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        tracker.view = nsView
    }
}
