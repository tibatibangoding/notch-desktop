import AppKit
import SwiftUI

public enum NotchTheme {
    // MARK: - Colors
    public static let background = Color(hex: "#000000")
    public static let cardSurface = Color.white.opacity(0.07)
    public static let hoverSurface = Color.white.opacity(0.12)
    public static let hairlineStroke = Color.white.opacity(0.10)
    public static let primaryText = Color.white
    public static let secondaryText = Color.white.opacity(0.68)
    public static let tertiaryText = Color.white.opacity(0.45)

    public static let accentBlue = Color(hex: "#0A84FF")
    public static let successGreen = Color(hex: "#30D158")
    public static let warningAmber = Color(hex: "#FFD60A")
    public static let dangerRed = Color(hex: "#FF453A")

    // MARK: - Animation
    public static let springAnimation: Animation = .spring(
        response: 0.34,
        dampingFraction: 0.80,
        blendDuration: 0
    )

    // MARK: - Typography
    public static let bodyFont: Font = .system(size: 12, weight: .regular, design: .default)
    public static let captionFont: Font = .system(size: 11, weight: .medium, design: .default)
    public static let microFont: Font = .system(size: 10, weight: .medium, design: .default)
    public static let monoFont: Font = .system(size: 11, weight: .regular, design: .monospaced)
    public static let monoBoldFont: Font = .system(size: 11, weight: .semibold, design: .monospaced)

    // MARK: - Radii
    public static let cardCornerRadius: CGFloat = 10
    public static let topEarRadius: CGFloat = 6
    public static let bottomCornerRadius: CGFloat = 16
}

public extension Color {
    init(hex: String) {
        let sanitized = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")

        var value: UInt64 = 0
        Scanner(string: sanitized).scanHexInt64(&value)

        let red, green, blue, alpha: Double
        switch sanitized.count {
        case 3:
            red = Double((value >> 8) & 0xF) / 15.0
            green = Double((value >> 4) & 0xF) / 15.0
            blue = Double(value & 0xF) / 15.0
            alpha = 1.0
        case 6:
            red = Double((value >> 16) & 0xFF) / 255.0
            green = Double((value >> 8) & 0xFF) / 255.0
            blue = Double(value & 0xFF) / 255.0
            alpha = 1.0
        case 8:
            red = Double((value >> 24) & 0xFF) / 255.0
            green = Double((value >> 16) & 0xFF) / 255.0
            blue = Double((value >> 8) & 0xFF) / 255.0
            alpha = Double(value & 0xFF) / 255.0
        default:
            red = 1.0
            green = 1.0
            blue = 1.0
            alpha = 1.0
        }

        self.init(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    func toHexString(fallback: String = "#FFFFFF") -> String {
        guard let srgb = NSColor(self).usingColorSpace(.sRGB) else {
            return fallback
        }
        let r = Int((max(0, min(1, srgb.redComponent)) * 255).rounded())
        let g = Int((max(0, min(1, srgb.greenComponent)) * 255).rounded())
        let b = Int((max(0, min(1, srgb.blueComponent)) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

private func makeNotchPath(
    in rect: CGRect,
    topCornerRadius: CGFloat,
    bottomCornerRadius: CGFloat,
    closed: Bool
) -> Path {
    var path = Path()
    let top = max(0, min(topCornerRadius, rect.width * 0.25, rect.height * 0.5))
    let bottom = max(0, min(bottomCornerRadius, (rect.width - 2 * top) * 0.5, rect.height - top))

    // Top-left outer ear tip
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))

    // Concave top-left ear curving down into the left vertical edge
    path.addQuadCurve(
        to: CGPoint(x: rect.minX + top, y: rect.minY + top),
        control: CGPoint(x: rect.minX + top, y: rect.minY)
    )

    // Left edge down to bottom-left corner
    path.addLine(to: CGPoint(x: rect.minX + top, y: rect.maxY - bottom))

    // Bottom-left rounded corner
    path.addQuadCurve(
        to: CGPoint(x: rect.minX + top + bottom, y: rect.maxY),
        control: CGPoint(x: rect.minX + top, y: rect.maxY)
    )

    // Bottom edge
    path.addLine(to: CGPoint(x: rect.maxX - top - bottom, y: rect.maxY))

    // Bottom-right rounded corner
    path.addQuadCurve(
        to: CGPoint(x: rect.maxX - top, y: rect.maxY - bottom),
        control: CGPoint(x: rect.maxX - top, y: rect.maxY)
    )

    // Right edge up to top-right ear
    path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY + top))

    // Concave top-right ear curving out to top-right outer tip
    path.addQuadCurve(
        to: CGPoint(x: rect.maxX, y: rect.minY),
        control: CGPoint(x: rect.maxX - top, y: rect.minY)
    )

    if closed {
        path.closeSubpath()
    }
    return path
}

public struct NotchShape: Shape {
    public var topCornerRadius: CGFloat
    public var bottomCornerRadius: CGFloat

    public init(topCornerRadius: CGFloat = 6, bottomCornerRadius: CGFloat = 14) {
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
    }

    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    public func path(in rect: CGRect) -> Path {
        makeNotchPath(
            in: rect,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius,
            closed: true
        )
    }
}

public struct NotchOutlineShape: Shape {
    public var topCornerRadius: CGFloat
    public var bottomCornerRadius: CGFloat

    public init(topCornerRadius: CGFloat = 6, bottomCornerRadius: CGFloat = 14) {
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
    }

    public var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    public func path(in rect: CGRect) -> Path {
        makeNotchPath(
            in: rect,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius,
            closed: false
        )
    }
}

public enum DropURLParser {
    public static func extractFileURL(from item: NSSecureCoding?) -> URL? {
        let resolved: URL?
        if let url = item as? URL {
            resolved = url
        } else if let nsURL = item as? NSURL {
            resolved = nsURL as URL
        } else if let data = item as? Data,
                  let pathOrURL = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !pathOrURL.isEmpty {
            if let url = URL(string: pathOrURL), url.isFileURL {
                resolved = url
            } else {
                resolved = URL(fileURLWithPath: pathOrURL)
            }
        } else if let string = item as? String, !string.isEmpty {
            if let url = URL(string: string), url.isFileURL {
                resolved = url
            } else {
                resolved = URL(fileURLWithPath: string)
            }
        } else {
            resolved = nil
        }

        guard let url = resolved else { return nil }
        return normalizeFileURL(url)
    }

    public static func normalizeFileURL(_ url: URL) -> URL {
        guard url.isFileURL else { return url }
        if url.absoluteString.hasPrefix("file:///.file/id=") {
            return (url as NSURL).filePathURL ?? url
        }
        return url
    }
}

public struct DiscordLogoIcon: View {
    public let size: CGFloat

    public init(size: CGFloat = 12) {
        self.size = size
    }

    public var body: some View {
        Image("DiscordLogo")
            .renderingMode(.template)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

public struct MediaSourceIcon: View {
    public let source: MediaSource
    public let size: CGFloat

    public init(source: MediaSource, size: CGFloat = 16) {
        self.source = source
        self.size = size
    }

    public var body: some View {
        Image(source.assetIconName)
            .renderingMode(.original)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

public struct AgentSourceIcon: View {
    public let agent: AgentKind
    public let size: CGFloat

    public init(agent: AgentKind, size: CGFloat = 16) {
        self.agent = agent
        self.size = size
    }

    public var body: some View {
        Image(agent.assetIconName)
            .renderingMode(.original)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }
}

// MARK: - Non-Activating Panel Pointing Hand Cursor

private final class PointingHandCursorNSView: NSView {
    var isEnabled: Bool = true
    var isPointerInside: Bool = false
    private var activeTrackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let activeTrackingArea = activeTrackingArea {
            removeTrackingArea(activeTrackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        activeTrackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        if isEnabled {
            NSCursor.pointingHand.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        isPointerInside = true
        if isEnabled {
            NSCursor.pointingHand.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard isPointerInside else { return }
        isPointerInside = false
        if NSCursor.current == .pointingHand {
            NSCursor.arrow.set()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isPointerInside {
            isPointerInside = false
            if NSCursor.current == .pointingHand {
                NSCursor.arrow.set()
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

private struct PointingHandCursorOverlay: NSViewRepresentable {
    let isEnabled: Bool

    func makeNSView(context: Context) -> PointingHandCursorNSView {
        let view = PointingHandCursorNSView()
        view.isEnabled = isEnabled
        return view
    }

    func updateNSView(_ nsView: PointingHandCursorNSView, context: Context) {
        let wasEnabled = nsView.isEnabled
        nsView.isEnabled = isEnabled
        if nsView.isPointerInside && wasEnabled != isEnabled {
            if isEnabled {
                NSCursor.pointingHand.set()
            } else if NSCursor.current == .pointingHand {
                NSCursor.arrow.set()
            }
        }
    }
}

public extension View {
    func pointingHandCursor(_ isEnabled: Bool = true) -> some View {
        overlay(PointingHandCursorOverlay(isEnabled: isEnabled))
    }
}
