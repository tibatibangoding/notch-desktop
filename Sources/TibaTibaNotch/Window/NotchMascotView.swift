import AppKit
import CoreGraphics
import Foundation
import SwiftUI

public enum NotchMascotMood: Equatable, Sendable {
    case calm
    case agentPending
    case dancing

    public static func resolve(
        pendingAgentCount: Int,
        isMediaAudioPlaying: Bool
    ) -> NotchMascotMood {
        if pendingAgentCount > 0 {
            return .agentPending
        }
        if isMediaAudioPlaying {
            return .dancing
        }
        return .calm
    }
}

public enum NotchMascotClock {
    public static let engineFPS: Double = 60
    public static let idleFPS: Double = 30
    public static let expandedFPS: Double = 60

    public static func interval(forFPS fps: Double) -> TimeInterval {
        0.9 / max(fps, 1)
    }

    public static var idleInterval: TimeInterval { interval(forFPS: idleFPS) }

    public static func steps(forFPS fps: Double) -> Int {
        max(1, Int((engineFPS / max(fps, 1)).rounded()))
    }
}

public struct NotchMascotRGB: Equatable, Sendable {
    public let r: CGFloat
    public let g: CGFloat
    public let b: CGFloat

    public init(r: CGFloat, g: CGFloat, b: CGFloat) {
        self.r = max(0, min(1, r))
        self.g = max(0, min(1, g))
        self.b = max(0, min(1, b))
    }

    public var color: Color {
        Color(red: Double(r), green: Double(g), blue: Double(b))
    }

    public var tuple: (CGFloat, CGFloat, CGFloat) {
        (r, g, b)
    }

    public var hexString: String {
        let ri = Int((r * 255.0).rounded())
        let gi = Int((g * 255.0).rounded())
        let bi = Int((b * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}

public struct NotchMascotDancingColors: Equatable, Sendable {
    public let effectiveBody: NotchMascotRGB
    public let bodyTint: NotchMascotRGB
    public let bodyTintStrength: CGFloat
    public let rimTop: NotchMascotRGB
    public let rimBottom: NotchMascotRGB
    public let leftEye: NotchMascotRGB
    public let rightEye: NotchMascotRGB
    public let mouth: NotchMascotRGB
    public let glowHex: String
}

public struct NotchMascotEyeProjection: Equatable, Sendable {
    public let side: CGFloat
    public let x: CGFloat
    public let y: CGFloat
    public let scaleX: CGFloat
    public let scaleY: CGFloat
    public let width: CGFloat
    public let height: CGFloat
    public let visible: Bool
}

@MainActor
public final class NotchMascotEngine: ObservableObject {
    private enum EyeStyle {
        case pill
        case wide
        case happy
        case wink
        case spiral
    }

    private enum BadgeKind: Equatable {
        case none
        case pendingBang

        static func from(mood: NotchMascotMood) -> BadgeKind {
            switch mood {
            case .agentPending: return .pendingBang
            case .calm, .dancing: return .none
            }
        }
    }

    private enum Colors {
        static let obsidianTop = Color(red: 0.165, green: 0.180, blue: 0.220)    // #2A2E38
        static let obsidianBottom = Color(red: 0.082, green: 0.090, blue: 0.114) // #15171D
        static let whiteInk = Color.white                                        // #FFFFFF
        static let tibaBlue = Color(red: 0.039, green: 0.518, blue: 1.0)         // #0A84FF
        static let tibaBlueBright = Color(red: 0.180, green: 0.640, blue: 1.0)   // #2EA3FF
        static let sparkGold = Color(red: 1.0, green: 0.722, blue: 0.110)        // #FFB81C
        static let pendingAmber: (CGFloat, CGFloat, CGFloat) = (1.0, 0.722, 0.110)   // #FFB81C
        static let dizzyPink: (CGFloat, CGFloat, CGFloat) = (0.957, 0.447, 0.714)     // #F472B6
    }

    // Current animated state (intentionally non-@Published for zero SwiftUI invalidation overhead)
    public private(set) var appearance: MascotAppearance = .default
    public private(set) var mood: NotchMascotMood = .calm
    public private(set) var yaw: CGFloat = 0
    public private(set) var pitch: CGFloat = 0
    public private(set) var sx: CGFloat = 1
    public private(set) var sy: CGFloat = 1
    public private(set) var ox: CGFloat = 0
    public private(set) var oy: CGFloat = 0
    public private(set) var tilt: CGFloat = 0
    public private(set) var roll: CGFloat = 0
    public private(set) var open: CGFloat = 1
    public private(set) var blush: CGFloat = 0.22
    public private(set) var dancingLevel: CGFloat = 0
    public private(set) var badgeScale: CGFloat = 0
    public private(set) var isWinking: Bool = false
    public private(set) var isDizzy: Bool = false
    public var onInteractionGlowHexChanged: ((String?) -> Void)?

    // Look target normalized in (-1...1)
    private var lookTargetX: CGFloat = 0
    private var lookTargetY: CGFloat = 0

    // Media accent tint RGB & raw hex
    private var mediaAccentRGB: (CGFloat, CGFloat, CGFloat)?
    private var rawMediaAccentHex: String?

    // Smoothed tint
    private var tintRGB: (CGFloat, CGFloat, CGFloat) = Colors.pendingAmber
    private var targetTintRGB: (CGFloat, CGFloat, CGFloat) = Colors.pendingAmber
    private var tintStrength: CGFloat = 0
    private var targetTintStrength: CGFloat = 0

    // Badge transition state (driven strictly inside update(dt:now:))
    private var displayedBadge: BadgeKind = .none
    private var targetBadge: BadgeKind = .none
    private var badgeAnimStart: Double = 0
    private var badgeAnimFrom: CGFloat = 0
    private var badgeAnimTo: CGFloat = 0
    private var badgeAnimDuration: Double = 0.28
    private var badgeShrinkingOut: Bool = false

    // Hover perk state (driven strictly inside update(dt:now:))
    private var hoverPerkActive: Bool = false
    private var hoverPerkElapsed: Double = 0

    // Pending hop state (driven strictly inside update(dt:now:))
    private var pendingHopActive: Bool = false
    private var pendingHopElapsed: Double = 0

    // Cached appearance colors (recomputed only when appearance or media accent changes)
    private var bodyTopColor: Color = Colors.obsidianTop
    private var bodyBottomColor: Color = Colors.obsidianBottom
    private var rimTopBaseRGB: NotchMascotRGB = NotchMascotRGB(r: 1.0, g: 1.0, b: 1.0)
    private var rimBottomBaseRGB: NotchMascotRGB = NotchMascotRGB(r: 0.039, g: 0.518, b: 1.0)
    private var rimTopColorBase: Color = Color.white
    private var rimBottomColorBase: Color = Colors.tibaBlue
    private var leftEyeColor: Color = Colors.tibaBlue
    private var rightEyeColor: Color = Colors.tibaBlue
    private var winkEyeColor: Color = Colors.whiteInk
    private var mouthColor: Color = Colors.whiteInk
    private var sparkColor: Color = Colors.sparkGold
    private var sparkRGB: (CGFloat, CGFloat, CGFloat) = Colors.pendingAmber
    private var dizzyColor: Color = Color(red: 0.957, green: 0.447, blue: 0.714)
    private var dizzyRGB: (CGFloat, CGFloat, CGFloat) = Colors.dizzyPink
    private var pendingBadgeColor: Color = Colors.sparkGold
    private var pendingBadgeRGB: (CGFloat, CGFloat, CGFloat) = Colors.pendingAmber
    private var pendingBadgeGlyphColor: Color = .black
    private var dancingColors: NotchMascotDancingColors = NotchMascotEngine.resolveDancingColors(
        appearance: .default,
        mediaAccentHex: nil
    )

    // Slap / wink / dizzy state machine (driven strictly inside update(dt:now:))
    private var slapTimestamps: [Double] = []
    private var winkUntil: Double = 0
    private var winkDuration: Double = 0.8
    private var dizzyUntil: Double = 0
    private var recoveryHappyUntil: Double = 0
    private var rollActive: Bool = false
    private var rollElapsed: Double = 0
    private var rollDuration: Double = 1.3
    private var rollTurns: CGFloat = 2
    private var slapSquashActive: Bool = false
    private var slapSquashElapsed: Double = 0
    private var slapKnockActive: Bool = false
    private var slapKnockElapsed: Double = 0
    private var slapKnockDir: CGFloat = 1
    private var currentInteractionGlowHex: String? = nil

    // Timing state
    private var originTime: Double?
    private var currentTime: Double = 0
    private var lastFrameTimestamp: Double?

    public init() {
        rebuildCachedColors()
    }

    // MARK: - Pure Geometry Helpers

    public nonisolated static func wingedNotchPath(width bw: CGFloat, height bh: CGFloat) -> Path {
        let hw = bw * 0.5
        let hh = bh * 0.5
        let wingY = -hh + bh * 0.34
        let chinTopY = wingY + bh * 0.23
        let chinBotCornerY = hh - bh * 0.26

        var path = Path()
        path.move(to: CGPoint(x: -hw * 0.78, y: -hh))
        path.addLine(to: CGPoint(x: hw * 0.78, y: -hh))
        path.addCurve(
            to: CGPoint(x: hw, y: wingY - bh * 0.03),
            control1: CGPoint(x: hw * 0.93, y: -hh),
            control2: CGPoint(x: hw, y: -hh + bh * 0.13)
        )
        path.addQuadCurve(
            to: CGPoint(x: hw * 0.97, y: wingY),
            control: CGPoint(x: hw, y: wingY)
        )
        path.addLine(to: CGPoint(x: hw * 0.66, y: wingY))
        path.addCurve(
            to: CGPoint(x: hw * 0.51, y: chinTopY),
            control1: CGPoint(x: hw * 0.56, y: wingY),
            control2: CGPoint(x: hw * 0.525, y: wingY + bh * 0.09)
        )
        path.addLine(to: CGPoint(x: hw * 0.47, y: chinBotCornerY))
        path.addCurve(
            to: CGPoint(x: hw * 0.34, y: hh),
            control1: CGPoint(x: hw * 0.46, y: hh - bh * 0.04),
            control2: CGPoint(x: hw * 0.42, y: hh)
        )
        path.addLine(to: CGPoint(x: -hw * 0.34, y: hh))
        path.addCurve(
            to: CGPoint(x: -hw * 0.47, y: chinBotCornerY),
            control1: CGPoint(x: -hw * 0.42, y: hh),
            control2: CGPoint(x: -hw * 0.46, y: hh - bh * 0.04)
        )
        path.addLine(to: CGPoint(x: -hw * 0.51, y: chinTopY))
        path.addCurve(
            to: CGPoint(x: -hw * 0.66, y: wingY),
            control1: CGPoint(x: -hw * 0.525, y: wingY + bh * 0.09),
            control2: CGPoint(x: -hw * 0.56, y: wingY)
        )
        path.addLine(to: CGPoint(x: -hw * 0.97, y: wingY))
        path.addQuadCurve(
            to: CGPoint(x: -hw, y: wingY - bh * 0.03),
            control: CGPoint(x: -hw, y: wingY)
        )
        path.addCurve(
            to: CGPoint(x: -hw * 0.78, y: -hh),
            control1: CGPoint(x: -hw, y: -hh + bh * 0.13),
            control2: CGPoint(x: -hw * 0.93, y: -hh)
        )
        path.closeSubpath()
        return path
    }

    public nonisolated static func projectEyes(
        radius R: CGFloat,
        yaw: CGFloat,
        pitch: CGFloat,
        roll: CGFloat = 0
    ) -> [NotchMascotEyeProjection] {
        let rx = R * 1.14
        let ry = R * 0.88
        let eyeSp: CGFloat = 0.37
        let eyeP: CGFloat = -0.12
        let eyeW: CGFloat = 0.25 * R
        let eyeH: CGFloat = 0.27 * R

        let rawPitch = eyeP + pitch + roll
        let wrappedPitch = ((rawPitch + .pi)
            .truncatingRemainder(dividingBy: .pi * 2) + .pi * 2)
            .truncatingRemainder(dividingBy: .pi * 2) - .pi
        let cp = cos(wrappedPitch)

        return [-1.0 as CGFloat, 1.0 as CGFloat].map { sd in
            let eyeYaw = sd * eyeSp + yaw
            let visible = cos(eyeYaw) * cp > 0.04
            let x = sin(eyeYaw) * cp * rx
            let y = -sin(wrappedPitch) * ry
            let scaleX = max(0.18, cos(eyeYaw))
            let scaleY = max(0.18, cp)
            return NotchMascotEyeProjection(
                side: sd,
                x: x,
                y: y,
                scaleX: scaleX,
                scaleY: scaleY,
                width: eyeW,
                height: eyeH,
                visible: visible
            )
        }
    }

    public nonisolated static func computeLookTarget(
        mouseLocation: CGPoint,
        anchorPoint: CGPoint
    ) -> (x: CGFloat, y: CGFloat) {
        let dx = Double(mouseLocation.x - anchorPoint.x)
        let dy = Double(mouseLocation.y - anchorPoint.y)
        return (
            x: CGFloat(tanh(dx / 260.0)),
            y: CGFloat(tanh(dy / 200.0))
        )
    }

    // MARK: - Contrast-Safe Dancing Color Solver

    public nonisolated static func relativeLuminance(_ c: NotchMascotRGB) -> CGFloat {
        func linearize(_ value: CGFloat) -> CGFloat {
            let v = max(0, min(1, value))
            return v <= 0.03928 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(c.r) + 0.7152 * linearize(c.g) + 0.0722 * linearize(c.b)
    }

    public nonisolated static func contrastRatio(_ a: NotchMascotRGB, _ b: NotchMascotRGB) -> CGFloat {
        let l1 = relativeLuminance(a)
        let l2 = relativeLuminance(b)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    public nonisolated static func rgbToHSB(_ c: NotchMascotRGB) -> (h: CGFloat, s: CGFloat, b: CGFloat) {
        let maxC = max(c.r, max(c.g, c.b))
        let minC = min(c.r, min(c.g, c.b))
        let delta = maxC - minC

        let h: CGFloat
        if delta < 0.00001 {
            h = 0
        } else if maxC == c.r {
            h = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6.0) / 6.0
        } else if maxC == c.g {
            h = (((c.b - c.r) / delta) + 2.0) / 6.0
        } else {
            h = (((c.r - c.g) / delta) + 4.0) / 6.0
        }

        let wrappedH = (h + 1.0).truncatingRemainder(dividingBy: 1.0)
        let s: CGFloat = maxC <= 0.00001 ? 0 : (delta / maxC)
        return (h: wrappedH, s: s, b: maxC)
    }

    public nonisolated static func hsbToRGB(h: CGFloat, s: CGFloat, b: CGFloat) -> NotchMascotRGB {
        let wrappedH = ((h.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let cs = max(0, min(1, s))
        let cb = max(0, min(1, b))

        let sector = wrappedH * 6.0
        let i = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = cb * (1.0 - cs)
        let q = cb * (1.0 - f * cs)
        let t = cb * (1.0 - (1.0 - f) * cs)

        switch i {
        case 0: return NotchMascotRGB(r: cb, g: t, b: p)
        case 1: return NotchMascotRGB(r: q, g: cb, b: p)
        case 2: return NotchMascotRGB(r: p, g: cb, b: t)
        case 3: return NotchMascotRGB(r: p, g: q, b: cb)
        case 4: return NotchMascotRGB(r: t, g: p, b: cb)
        default: return NotchMascotRGB(r: cb, g: p, b: q)
        }
    }

    public nonisolated static func isHarshRedHue(_ h: CGFloat) -> Bool {
        let wrapped = ((h.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
        return wrapped < 0.055 || wrapped > 0.90
    }

    public nonisolated static func refinedDancingMediaAccent(from hex: String?) -> NotchMascotRGB? {
        guard let tuple = parseHexRGB(hex) else { return nil }
        let rgb = NotchMascotRGB(r: tuple.0, g: tuple.1, b: tuple.2)
        let (h, s, b) = rgbToHSB(rgb)

        // Replace harsh Apple Music magenta-red & YouTube Music pure red with crisp luminous hues
        if h > 0.90 {
            return NotchMascotRGB(r: 0.506, g: 0.549, b: 0.973) // #818CF8 Electric Indigo-Violet
        }
        if h < 0.055 {
            return NotchMascotRGB(r: 0.220, g: 0.741, b: 0.973) // #38BDF8 Electric Sky-Cyan
        }
        if h >= 0.30 && h <= 0.45 {
            return NotchMascotRGB(r: 0.204, g: 0.827, b: 0.600) // #34D399 Luminous Emerald-Mint
        }

        let normS = max(0.55, min(0.85, s))
        let normB = max(0.82, min(0.98, b))
        return hsbToRGB(h: h, s: normS, b: normB)
    }

    public nonisolated static func ensureContrast(
        foreground: NotchMascotRGB,
        against background: NotchMascotRGB,
        minRatio: CGFloat = 4.5
    ) -> NotchMascotRGB {
        if contrastRatio(foreground, background) >= minRatio {
            return foreground
        }

        let bgLum = relativeLuminance(background)
        let (h, s, b) = rgbToHSB(foreground)

        if bgLum >= 0.42 {
            // Darken smoothly for light bodies while preserving hue richness
            let steps = 24
            for i in 1...steps {
                let progress = CGFloat(i) / CGFloat(steps)
                let targetB = b + (0.06 - b) * progress
                let targetS: CGFloat = s > 0.05 ? min(1.0, s + (1.0 - s) * 0.25 * progress) : s
                let candidate = hsbToRGB(h: h, s: targetS, b: targetB)
                if contrastRatio(candidate, background) >= minRatio {
                    return candidate
                }
            }
            let obsidian = NotchMascotRGB(r: 0.075, g: 0.090, b: 0.125)
            for i in 1...20 {
                let t = CGFloat(i) / 20.0
                let candidate = NotchMascotRGB(
                    r: foreground.r + (obsidian.r - foreground.r) * t,
                    g: foreground.g + (obsidian.g - foreground.g) * t,
                    b: foreground.b + (obsidian.b - foreground.b) * t
                )
                if contrastRatio(candidate, background) >= minRatio {
                    return candidate
                }
            }
            return obsidian
        } else {
            // Brighten hue first for dark bodies, then gently desaturate toward crisp white if needed
            let bSteps = 16
            for i in 1...bSteps {
                let progress = CGFloat(i) / CGFloat(bSteps)
                let targetB = b + (1.0 - b) * progress
                let candidate = hsbToRGB(h: h, s: s, b: targetB)
                if contrastRatio(candidate, background) >= minRatio {
                    return candidate
                }
            }
            let sSteps = 24
            for i in 1...sSteps {
                let progress = CGFloat(i) / CGFloat(sSteps)
                let targetS = s * (1.0 - progress)
                let candidate = hsbToRGB(h: h, s: targetS, b: 1.0)
                if contrastRatio(candidate, background) >= minRatio {
                    return candidate
                }
            }
            return NotchMascotRGB(r: 0.97, g: 0.98, b: 1.0)
        }
    }

    public nonisolated static func resolveDancingColors(
        appearance: MascotAppearance,
        mediaAccentHex: String?
    ) -> NotchMascotDancingColors {
        let d = MascotAppearance.default
        let bodyTopTuple = parseHexRGB(appearance.bodyTopHex) ?? parseHexRGB(d.bodyTopHex) ?? (0.165, 0.180, 0.220)
        let bodyBottomTuple = parseHexRGB(appearance.bodyBottomHex) ?? parseHexRGB(d.bodyBottomHex) ?? (0.082, 0.090, 0.114)
        let rimTuple = parseHexRGB(appearance.rimHex) ?? parseHexRGB(d.rimHex) ?? (0.039, 0.518, 1.0)
        let glowTuple = parseHexRGB(appearance.glowHex) ?? rimTuple
        let leftEyeTuple = parseHexRGB(appearance.leftEyeHex) ?? parseHexRGB(d.leftEyeHex) ?? (0.039, 0.518, 1.0)
        let rightEyeTuple = parseHexRGB(appearance.rightEyeHex) ?? parseHexRGB(d.rightEyeHex) ?? (0.039, 0.518, 1.0)
        let mouthTuple = parseHexRGB(appearance.mouthHex) ?? parseHexRGB(d.mouthHex) ?? (1.0, 1.0, 1.0)

        let bodyTop = NotchMascotRGB(r: bodyTopTuple.0, g: bodyTopTuple.1, b: bodyTopTuple.2)
        let bodyBottom = NotchMascotRGB(r: bodyBottomTuple.0, g: bodyBottomTuple.1, b: bodyBottomTuple.2)
        let bodyMid = NotchMascotRGB(
            r: (bodyTop.r + bodyBottom.r) * 0.5,
            g: (bodyTop.g + bodyBottom.g) * 0.5,
            b: (bodyTop.b + bodyBottom.b) * 0.5
        )
        let bodyLum = relativeLuminance(bodyMid)
        let black = NotchMascotRGB(r: 0, g: 0, b: 0)

        let candidateAccent: NotchMascotRGB
        let bodyTintStrength: CGFloat
        if appearance.useMediaAccentWhenPlaying, let mediaAccent = refinedDancingMediaAccent(from: mediaAccentHex) {
            var rotated = mediaAccent
            if contrastRatio(rotated, bodyMid) < 2.2 {
                let (mh, _, _) = rgbToHSB(rotated)
                var nextHue = (mh + 0.38).truncatingRemainder(dividingBy: 1.0)
                if isHarshRedHue(nextHue) {
                    nextHue = (nextHue + 0.18).truncatingRemainder(dividingBy: 1.0)
                }
                rotated = hsbToRGB(h: nextHue, s: 0.72, b: 0.94)
            }
            candidateAccent = ensureContrast(foreground: rotated, against: black, minRatio: 4.5)
            bodyTintStrength = bodyLum >= 0.45 ? 0.0 : 0.16
        } else {
            let base = NotchMascotRGB(r: rimTuple.0, g: rimTuple.1, b: rimTuple.2)
            let fallbackGlow = NotchMascotRGB(r: glowTuple.0, g: glowTuple.1, b: glowTuple.2)
            let chosen = contrastRatio(base, black) >= 1.2 ? base : fallbackGlow
            candidateAccent = ensureContrast(foreground: chosen, against: black, minRatio: 4.5)
            bodyTintStrength = 0.0
        }

        let effectiveMix = bodyTintStrength * 0.50
        let effectiveBody = NotchMascotRGB(
            r: bodyMid.r + (candidateAccent.r - bodyMid.r) * effectiveMix,
            g: bodyMid.g + (candidateAccent.g - bodyMid.g) * effectiveMix,
            b: bodyMid.b + (candidateAccent.b - bodyMid.b) * effectiveMix
        )

        let rawLeftEye = NotchMascotRGB(r: leftEyeTuple.0, g: leftEyeTuple.1, b: leftEyeTuple.2)
        let rawRightEye = NotchMascotRGB(r: rightEyeTuple.0, g: rightEyeTuple.1, b: rightEyeTuple.2)
        let rawMouth = NotchMascotRGB(r: mouthTuple.0, g: mouthTuple.1, b: mouthTuple.2)

        let tunedLeftEye: NotchMascotRGB
        let tunedRightEye: NotchMascotRGB
        if bodyLum < 0.42 {
            tunedLeftEye = NotchMascotRGB(
                r: rawLeftEye.r + (1.0 - rawLeftEye.r) * 0.14,
                g: rawLeftEye.g + (1.0 - rawLeftEye.g) * 0.14,
                b: rawLeftEye.b + (1.0 - rawLeftEye.b) * 0.14
            )
            tunedRightEye = NotchMascotRGB(
                r: rawRightEye.r + (1.0 - rawRightEye.r) * 0.14,
                g: rawRightEye.g + (1.0 - rawRightEye.g) * 0.14,
                b: rawRightEye.b + (1.0 - rawRightEye.b) * 0.14
            )
        } else {
            tunedLeftEye = rawLeftEye
            tunedRightEye = rawRightEye
        }

        let finalLeftEye = ensureContrast(foreground: tunedLeftEye, against: effectiveBody, minRatio: 4.5)
        let finalRightEye = ensureContrast(foreground: tunedRightEye, against: effectiveBody, minRatio: 4.5)
        let finalMouth = ensureContrast(foreground: rawMouth, against: effectiveBody, minRatio: 4.5)

        let rimBottom = ensureContrast(foreground: candidateAccent, against: black, minRatio: 4.5)
        let rimTop = NotchMascotRGB(
            r: 0.42 + 0.58 * rimBottom.r,
            g: 0.42 + 0.58 * rimBottom.g,
            b: 0.42 + 0.58 * rimBottom.b
        )

        return NotchMascotDancingColors(
            effectiveBody: effectiveBody,
            bodyTint: candidateAccent,
            bodyTintStrength: bodyTintStrength,
            rimTop: rimTop,
            rimBottom: rimBottom,
            leftEye: finalLeftEye,
            rightEye: finalRightEye,
            mouth: finalMouth,
            glowHex: rimBottom.hexString
        )
    }

    // MARK: - Public Controls

    public func setAppearance(_ newAppearance: MascotAppearance) {
        guard newAppearance != appearance else { return }
        appearance = newAppearance
        rebuildCachedColors()
        updateTintTarget()
        if isWinking {
            setInteractionGlowHex(appearance.sparkHex)
        } else if isDizzy {
            setInteractionGlowHex(appearance.dizzyAccentHex)
        }
    }

    public func syncMood(_ newMood: NotchMascotMood, accentHex: String? = nil) {
        let isFirstSync = (originTime == nil && lastFrameTimestamp == nil)
        setMood(newMood, accentHex: accentHex, immediate: isFirstSync)
    }

    public func setMood(_ newMood: NotchMascotMood, accentHex: String? = nil, immediate: Bool = false) {
        let parsedAccent = Self.parseHexRGB(accentHex)
        let moodChanged = (newMood != mood)
        let accentChanged = (parsedAccent?.0 != mediaAccentRGB?.0
            || parsedAccent?.1 != mediaAccentRGB?.1
            || parsedAccent?.2 != mediaAccentRGB?.2)

        guard moodChanged || accentChanged || immediate else { return }

        mood = newMood
        mediaAccentRGB = parsedAccent
        rawMediaAccentHex = accentHex
        dancingColors = Self.resolveDancingColors(appearance: appearance, mediaAccentHex: rawMediaAccentHex)

        updateTintTarget()

        if immediate {
            tintRGB = targetTintRGB
            tintStrength = targetTintStrength
            if newMood == .dancing && !isDizzy && !isWinking {
                dancingLevel = 1.0
                blush = 0.55
            }
        } else if moodChanged && newMood == .dancing && !isDizzy && !isWinking {
            dancingLevel = max(dancingLevel, 0.35)
        }

        guard moodChanged else { return }

        let newBadge = BadgeKind.from(mood: newMood)
        if newBadge != targetBadge {
            targetBadge = newBadge
            if displayedBadge == .none || displayedBadge == newBadge {
                displayedBadge = newBadge
                startBadgeAnimation(to: newBadge == .none ? 0 : 1, duration: 0.28, shrinkingOut: false)
            } else {
                startBadgeAnimation(to: 0, duration: 0.09, shrinkingOut: true)
            }
        }

        if newMood == .agentPending {
            pendingHopActive = true
            pendingHopElapsed = 0
        }
    }

    public func setLookTarget(x: CGFloat, y: CGFloat) {
        lookTargetX = max(-1, min(1, x))
        lookTargetY = max(-1, min(1, y))
    }

    public func triggerHoverPerk() {
        guard !isDizzy && !isWinking else { return }
        hoverPerkActive = true
        hoverPerkElapsed = 0
    }

    public func triggerWink(at timestamp: Double? = nil) {
        let now = timestamp ?? (currentTime > 0 ? currentTime : Date().timeIntervalSinceReferenceDate)
        if originTime == nil {
            originTime = now
            currentTime = now
            badgeAnimStart = now
        }
        hoverPerkActive = false
        slapTimestamps.removeAll()
        isDizzy = false
        dizzyUntil = 0
        rollActive = false
        roll = 0

        startSlapSquash()
        slapKnockDir = -slapKnockDir
        slapKnockActive = true
        slapKnockElapsed = 0

        isWinking = true
        winkDuration = 0.85
        winkUntil = now + 0.85
        updateTintTarget()
        setInteractionGlowHex(appearance.sparkHex)
    }

    public func triggerDizzy(at timestamp: Double? = nil) {
        let now = timestamp ?? (currentTime > 0 ? currentTime : Date().timeIntervalSinceReferenceDate)
        if originTime == nil {
            originTime = now
            currentTime = now
            badgeAnimStart = now
        }
        hoverPerkActive = false
        slapTimestamps.removeAll()
        isWinking = false
        winkUntil = 0

        startSlapSquash()
        slapKnockDir = -slapKnockDir
        slapKnockActive = true
        slapKnockElapsed = 0

        isDizzy = true
        dizzyUntil = now + 3.3
        rollActive = true
        rollElapsed = 0
        rollDuration = 1.3
        rollTurns = 2
        roll = 0
        updateTintTarget()
        setInteractionGlowHex(appearance.dizzyAccentHex)
    }

    public func slap(at timestamp: Double? = nil) {
        let now = timestamp ?? (currentTime > 0 ? currentTime : Date().timeIntervalSinceReferenceDate)
        if originTime == nil {
            originTime = now
            currentTime = now
            badgeAnimStart = now
        }
        guard !isDizzy else { return }

        hoverPerkActive = false
        slapTimestamps = slapTimestamps.filter { now - $0 < 1.7 }
        slapTimestamps.append(now)

        startSlapSquash()
        slapKnockDir = -slapKnockDir
        slapKnockActive = true
        slapKnockElapsed = 0

        if slapTimestamps.count >= 3 {
            slapTimestamps.removeAll()
            isWinking = false
            winkUntil = 0
            isDizzy = true
            dizzyUntil = now + 3.3
            rollActive = true
            rollElapsed = 0
            rollDuration = 1.3
            rollTurns = 2
            roll = 0
            updateTintTarget()
            setInteractionGlowHex(appearance.dizzyAccentHex)
        } else {
            isWinking = true
            winkDuration = 0.8
            winkUntil = now + 0.8
            updateTintTarget()
            setInteractionGlowHex(appearance.sparkHex)
        }
    }

    public func advance(
        to date: Date,
        anchorScreenPoint: CGPoint?,
        mouseLocation: CGPoint,
        fps: Double = NotchMascotClock.idleFPS
    ) {
        let timestamp = date.timeIntervalSinceReferenceDate
        let rawDt: Double
        if let last = lastFrameTimestamp {
            rawDt = timestamp - last
        } else {
            rawDt = 1.0 / max(fps, 1)
        }
        lastFrameTimestamp = timestamp

        if let anchor = anchorScreenPoint {
            let target = Self.computeLookTarget(mouseLocation: mouseLocation, anchorPoint: anchor)
            setLookTarget(x: target.x, y: target.y)
        } else {
            setLookTarget(x: 0, y: 0)
        }

        let clampedDt = min(max(rawDt, 0), 0.05)
        let steps = NotchMascotClock.steps(forFPS: fps)
        let stepDt = clampedDt / Double(steps)
        for i in 1...steps {
            update(dt: stepDt, now: timestamp - clampedDt + stepDt * Double(i))
        }
    }

    public func update(dt rawDt: Double, now: Double) {
        let dt = min(max(rawDt, 0), 0.05)
        guard dt > 0 else {
            currentTime = now
            return
        }

        if originTime == nil {
            originTime = now
            badgeAnimStart = now
        }
        currentTime = now

        if isWinking && now >= winkUntil {
            isWinking = false
            updateTintTarget()
            setInteractionGlowHex(nil)
        }
        if isDizzy && now >= dizzyUntil {
            isDizzy = false
            rollActive = false
            roll = 0
            recoveryHappyUntil = now + 0.65
            updateTintTarget()
            setInteractionGlowHex(nil)
        }

        let t = CGFloat(now - (originTime ?? now))
        let kLook = CGFloat(1 - pow(0.0025, dt))
        let kGen = CGFloat(1 - pow(0.0008, dt))
        let kTint = CGFloat(1 - pow(0.002, dt))

        // Look & tilt tracking (dizzy wobble overrides pointer tracking)
        let tgYaw: CGFloat
        let tgPitch: CGFloat
        let targetTilt: CGFloat
        if isDizzy {
            tgYaw = sin(t * 9) * 0.25
            tgPitch = cos(t * 6) * 0.08
            targetTilt = sin(t * 9) * 0.14
        } else {
            tgYaw = lookTargetX * 0.62
            tgPitch = lookTargetY * 0.50
            targetTilt = 0
        }
        yaw += (tgYaw - yaw) * kLook
        pitch += (tgPitch - pitch) * kLook
        tilt += (targetTilt - tilt) * kGen

        // 3D roll spin (2 turns over 1.3s when dizzy)
        if rollActive {
            rollElapsed += dt
            if rollElapsed < rollDuration {
                let u = easeInOut(CGFloat(rollElapsed / rollDuration))
                roll = .pi * 2 * rollTurns * u
            } else {
                rollActive = false
                roll = 0
                startSlapSquash()
            }
        }

        // Slap horizontal recoil
        if slapKnockActive {
            slapKnockElapsed += dt
            let p = CGFloat(slapKnockElapsed)
            if p < 0.06 {
                ox = lerp(0, slapKnockDir * 0.09, easeOut(p / 0.06))
            } else if p < 0.14 {
                ox = lerp(slapKnockDir * 0.09, -slapKnockDir * 0.04, easeInOut((p - 0.06) / 0.08))
            } else if p < 0.24 {
                ox = lerp(-slapKnockDir * 0.04, 0, easeOut((p - 0.14) / 0.10))
            } else {
                slapKnockActive = false
                ox += (0 - ox) * kGen
            }
        } else {
            ox += (0 - ox) * kGen
        }

        // Breathing, slap squash & hover perk scale
        let targetSx: CGFloat = 1 - sin(t * 2.0) * 0.013
        let targetSy: CGFloat = 1 + sin(t * 2.0) * 0.022
        var targetOy: CGFloat = (mood == .agentPending) ? -abs(sin(t * 5.2)) * 0.07 : 0

        if slapSquashActive {
            slapSquashElapsed += dt
            let p = CGFloat(slapSquashElapsed)
            if p < 0.07 {
                let u = easeOut(p / 0.07)
                sx = lerp(1.0, 1.16, u)
                sy = lerp(1.0, 0.78, u)
            } else if p < 0.20 {
                let u = easeOut((p - 0.07) / 0.13)
                sx = lerp(1.16, 0.95, u)
                sy = lerp(0.78, 1.10, u)
            } else if p < 0.37 {
                let u = easeInOut((p - 0.20) / 0.17)
                sx = lerp(0.95, 1.0, u)
                sy = lerp(1.10, 1.0, u)
            } else {
                slapSquashActive = false
                sx += (targetSx - sx) * kGen
                sy += (targetSy - sy) * kGen
            }
        } else if hoverPerkActive {
            hoverPerkElapsed += dt
            let p = CGFloat(hoverPerkElapsed)
            if p < 0.07 {
                let u = easeOut(p / 0.07)
                sx = lerp(1.0, 1.14, u)
                sy = lerp(1.0, 0.82, u)
                targetOy -= lerp(0, 0.04, u)
            } else if p < 0.20 {
                let u = easeOut((p - 0.07) / 0.13)
                sx = lerp(1.14, 0.95, u)
                sy = lerp(0.82, 1.10, u)
                targetOy -= lerp(0.04, 0.10, u)
            } else if p < 0.37 {
                let u = easeInOut((p - 0.20) / 0.17)
                sx = lerp(0.95, 1.0, u)
                sy = lerp(1.10, 1.0, u)
                targetOy -= lerp(0.10, 0, u)
            } else {
                hoverPerkActive = false
                sx += (targetSx - sx) * kGen
                sy += (targetSy - sy) * kGen
            }
        } else {
            sx += (targetSx - sx) * kGen
            sy += (targetSy - sy) * kGen
        }

        // Excited entrance hop on transitioning into .agentPending
        if pendingHopActive {
            pendingHopElapsed += dt
            if pendingHopElapsed < 0.15 {
                let u = easeOut(CGFloat(pendingHopElapsed / 0.15))
                oy = lerp(0, -0.20, u)
            } else if pendingHopElapsed < 0.45 {
                let u = easeOutBack(CGFloat((pendingHopElapsed - 0.15) / 0.30))
                oy = lerp(-0.20, targetOy, u)
            } else {
                pendingHopActive = false
                oy += (targetOy - oy) * kGen
            }
        } else {
            oy += (targetOy - oy) * kGen
        }

        // Blush smoothing
        let targetBlush: CGFloat
        if isDizzy {
            targetBlush = 0.62
        } else if isWinking {
            targetBlush = 0.30
        } else {
            switch mood {
            case .dancing: targetBlush = 0.55
            case .agentPending: targetBlush = 0.36
            case .calm: targetBlush = 0.22
            }
        }
        blush += (targetBlush - blush) * kGen

        // Tint interpolation
        tintStrength += (targetTintStrength - tintStrength) * kTint
        tintRGB = (
            tintRGB.0 + (targetTintRGB.0 - tintRGB.0) * kTint,
            tintRGB.1 + (targetTintRGB.1 - tintRGB.1) * kTint,
            tintRGB.2 + (targetTintRGB.2 - tintRGB.2) * kTint
        )

        // Dance level fade: crisp fade-in 0.15s, smooth fade-out 0.35s
        let danceTarget: CGFloat = (mood == .dancing && !isDizzy && !isWinking) ? 1 : 0
        if dancingLevel < danceTarget {
            dancingLevel = min(danceTarget, dancingLevel + CGFloat(dt) / 0.15)
        } else if dancingLevel > danceTarget {
            dancingLevel = max(danceTarget, dancingLevel - CGFloat(dt) / 0.35)
        }

        // Keep eyes cleanly open while resting (wink triggers only on clicks 1-2)
        open = 1.0

        // Badge scale animation
        updateBadgeAnimation(now: now)
    }

    // MARK: - Drawing

    public nonisolated static func bodySize(for size: CGSize) -> CGSize {
        let widthFraction: CGFloat = size.width >= 70 ? 0.78 : 0.86
        let usableW = size.width * widthFraction
        let usableH = size.height * 0.68
        let targetAspect: CGFloat = size.width < 46 ? 2.12 : 2.38
        let bw = min(usableW, usableH * targetAspect)
        let bh = bw / targetAspect
        return CGSize(width: bw, height: bh)
    }

    public func draw(context: GraphicsContext, size: CGSize) {
        let body = Self.bodySize(for: size)
        let bw = body.width
        let bh = body.height
        let cx = size.width * 0.5 + ox * (bh * 0.9)
        let cy = size.height * 0.5 + oy * (bh * 0.75)

        var rootCtx = context

        // 112-BPM musical bounce/sway around bottom chin pivot
        if dancingLevel > 0.001 {
            let px = cx
            let py = cy + bh * 0.5
            let beat = CGFloat(currentTime) * (112.0 / 60.0)
            let hop = abs(sin(.pi * beat))
            let land = pow(1 - hop, 6)
            let l = dancingLevel

            rootCtx.translateBy(x: px + 0.09 * bh * sin(.pi * beat) * l, y: py - 0.22 * bh * hop * l)
            rootCtx.rotate(by: .radians(0.12 * sin(.pi * beat) * l))
            rootCtx.scaleBy(x: 1 + 0.06 * land * l, y: 1 - 0.08 * land * l)
            rootCtx.translateBy(x: -px, y: -py)
        }

        // Dizzy 2x somersault spin with anti-clip tuck so wide wings never leave bounds
        let spinScale: CGFloat
        if rollActive || abs(roll) > 0.001 {
            let rollProgress = min(1, max(0, CGFloat(rollElapsed / max(rollDuration, 0.001))))
            let tuckEnvelope = sin(.pi * rollProgress)
            let maxSafeSpinScale = min(1.0, (min(size.width, size.height) * 0.90) / max(bw, 1))
            spinScale = lerp(1.0, maxSafeSpinScale, tuckEnvelope)
        } else {
            spinScale = 1.0
        }

        var bodyCtx = rootCtx
        bodyCtx.translateBy(x: cx, y: cy)
        let bodyRotation = roll + tilt + (isDizzy ? 0 : yaw * 0.055)
        if abs(bodyRotation) > 0.001 {
            bodyCtx.rotate(by: .radians(bodyRotation))
        }
        bodyCtx.scaleBy(x: sx * spinScale, y: sy * spinScale)

        let bodyPath = Self.wingedNotchPath(width: bw, height: bh)

        // Elevated OLED silhouette gradient
        bodyCtx.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [bodyTopColor, bodyBottomColor]),
                startPoint: CGPoint(x: 0, y: -bh * 0.5),
                endPoint: CGPoint(x: 0, y: bh * 0.5)
            )
        )

        // Bottom-up mood tint wash inside obsidian silhouette
        if tintStrength > 0.01 {
            let tc = Color(red: Double(tintRGB.0), green: Double(tintRGB.1), blue: Double(tintRGB.2))
            bodyCtx.fill(
                bodyPath,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: tc.opacity(Double(tintStrength)), location: 0),
                        .init(color: tc.opacity(0), location: 1)
                    ]),
                    startPoint: CGPoint(x: 0, y: bh * 0.5),
                    endPoint: CGPoint(x: 0, y: -bh * 0.5)
                )
            )
        }

        // Subtle top glass sheen
        bodyCtx.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color.white.opacity(0.11), location: 0),
                    .init(color: .clear, location: 1)
                ]),
                startPoint: CGPoint(x: 0, y: -bh * 0.5),
                endPoint: CGPoint(x: 0, y: -bh * 0.05)
            )
        )

        // Crisp hairline rim so silhouette pops cleanly against pure #000000 OLED
        let rimWidth = max(0.8, min(1.25, bh * 0.042))
        let hasAlertTint = tintStrength > 0.05 && (isDizzy || isWinking || mood == .agentPending)
        let moodColor = Color(red: Double(tintRGB.0), green: Double(tintRGB.1), blue: Double(tintRGB.2))
        let rimTopColor: Color
        let rimBottomColor: Color
        if hasAlertTint {
            rimTopColor = moodColor.opacity(0.50)
            rimBottomColor = moodColor.opacity(0.55)
        } else if dancingLevel > 0.05 {
            let l = min(1.0, max(0.0, dancingLevel))
            rimTopColor = Color(
                red: Double(rimTopBaseRGB.r + (dancingColors.rimTop.r - rimTopBaseRGB.r) * l),
                green: Double(rimTopBaseRGB.g + (dancingColors.rimTop.g - rimTopBaseRGB.g) * l),
                blue: Double(rimTopBaseRGB.b + (dancingColors.rimTop.b - rimTopBaseRGB.b) * l)
            ).opacity(Double(0.42 + (0.58 - 0.42) * l))
            rimBottomColor = Color(
                red: Double(rimBottomBaseRGB.r + (dancingColors.rimBottom.r - rimBottomBaseRGB.r) * l),
                green: Double(rimBottomBaseRGB.g + (dancingColors.rimBottom.g - rimBottomBaseRGB.g) * l),
                blue: Double(rimBottomBaseRGB.b + (dancingColors.rimBottom.b - rimBottomBaseRGB.b) * l)
            ).opacity(Double(0.48 + (0.78 - 0.48) * l))
        } else {
            rimTopColor = rimTopColorBase.opacity(0.42)
            rimBottomColor = rimBottomColorBase.opacity(0.48)
        }
        bodyCtx.stroke(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [rimTopColor, rimBottomColor]),
                startPoint: CGPoint(x: 0, y: -bh * 0.5),
                endPoint: CGPoint(x: 0, y: bh * 0.5)
            ),
            style: StrokeStyle(lineWidth: rimWidth, lineJoin: .round)
        )

        // Signature Tiba Tiba Notch face clipped inside silhouette
        drawTibaFace(context: bodyCtx, bodyPath: bodyPath, bw: bw, bh: bh)

        // Pending agent badge on top-left wing corner
        if displayedBadge != .none && badgeScale > 0.01 {
            drawBadge(context: rootCtx, badge: displayedBadge, bh: bh, bx: cx - bw * 0.34 * sx, by: cy - bh * 0.38 * sy)
        }
    }

    // MARK: - Private Draw Helpers

    private func currentEyeStyle() -> EyeStyle {
        if isDizzy {
            return .spiral
        }
        if isWinking {
            return .wink
        }
        if mood == .agentPending {
            return .wide
        }
        if dancingLevel > 0.15 || currentTime < recoveryHappyUntil {
            return .happy
        }
        return .pill
    }

    private func drawTibaFace(context: GraphicsContext, bodyPath: Path, bw: CGFloat, bh: CGFloat) {
        var clippedCtx = context
        clippedCtx.clip(to: bodyPath)

        let style = currentEyeStyle()
        let dx = yaw * bw * 0.030
        let dy = -pitch * bh * 0.055
        let eyeY = -bh * 0.04 + dy
        let leftEyeX = -bw * 0.120 + dx
        let rightEyeX = bw * 0.120 + dx
        let mouthX = dx
        let mouthY = bh * 0.25 + dy

        // Orange sparks appear only during click-triggered wink.
        if style == .wink {
            drawSparks(
                context: clippedCtx,
                origin: CGPoint(x: leftEyeX - bw * 0.030, y: eyeY - bh * 0.11),
                bh: bh
            )
        }
        drawLeftEye(
            context: clippedCtx,
            at: CGPoint(x: leftEyeX, y: eyeY),
            bh: bh,
            style: style
        )
        drawRightEye(
            context: clippedCtx,
            at: CGPoint(x: rightEyeX, y: eyeY),
            bh: bh,
            style: style
        )
        drawMouth(
            context: clippedCtx,
            at: CGPoint(x: mouthX, y: mouthY),
            bh: bh,
            style: style
        )
    }

    private func drawSparks(
        context: GraphicsContext,
        origin: CGPoint,
        bh: CGFloat
    ) {
        let duration = max(winkDuration, 0.001)
        let winkElapsed = max(0, min(duration, duration - (winkUntil - currentTime)))
        let popPhase = min(1, CGFloat(winkElapsed / 0.16))
        let popScale: CGFloat = 0.72 + 0.40 * sin(.pi * popPhase * 0.5)
        let fadeStart = duration * 0.775
        let fadeSpan = max(duration - fadeStart, 0.001)
        let fadeOut: CGFloat = winkElapsed > fadeStart
            ? max(0.35, 1.0 - CGFloat((winkElapsed - fadeStart) / fadeSpan) * 0.65)
            : 1.0

        let baseAngles: [CGFloat] = [-108, -140, -172]
        let innerR = bh * 0.09
        let outerR = bh * 0.21 * popScale
        let lineWidth = max(0.95, bh * 0.068)

        for degrees in baseAngles {
            let rad = degrees * .pi / 180.0
            let ca = cos(rad)
            let sa = sin(rad)
            var ray = Path()
            ray.move(to: CGPoint(x: origin.x + ca * innerR, y: origin.y + sa * innerR))
            ray.addLine(to: CGPoint(x: origin.x + ca * outerR, y: origin.y + sa * outerR))

            context.stroke(
                ray,
                with: .color(sparkColor.opacity(Double(fadeOut))),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )
        }
    }

    private func drawLeftEye(
        context: GraphicsContext,
        at point: CGPoint,
        bh: CGFloat,
        style: EyeStyle
    ) {
        var ctx = context
        ctx.translateBy(x: point.x, y: point.y)

        switch style {
        case .pill:
            let d = bh * 0.23
            var p = Path()
            p.addEllipse(in: CGRect(x: -d / 2, y: -d / 2, width: d, height: d))
            ctx.fill(p, with: .color(leftEyeColor))

        case .wink:
            let w = bh * 0.095
            let h = bh * 0.105
            var p = Path()
            p.move(to: CGPoint(x: -w, y: -h))
            p.addLine(to: CGPoint(x: w, y: 0))
            p.addLine(to: CGPoint(x: -w, y: h))
            ctx.stroke(
                p,
                with: .color(winkEyeColor),
                style: StrokeStyle(lineWidth: max(1.2, bh * 0.090), lineCap: .round, lineJoin: .round)
            )

        case .happy:
            let r = bh * 0.135
            var p = Path()
            p.addArc(
                center: CGPoint(x: 0, y: bh * 0.06),
                radius: r,
                startAngle: .degrees(201.6),
                endAngle: .degrees(338.4),
                clockwise: false
            )
            ctx.stroke(
                p,
                with: .color(dancingColors.leftEye.color),
                style: StrokeStyle(lineWidth: max(1.2, bh * 0.088), lineCap: .round)
            )

        case .wide:
            let d = bh * 0.24
            var p = Path()
            p.addEllipse(in: CGRect(x: -d / 2, y: -d / 2, width: d, height: d))
            ctx.fill(p, with: .color(mouthColor))

        case .spiral:
            drawSpiralEye(context: ctx, radius: bh * 0.15, bh: bh, side: -1.0, color: mouthColor)
        }
    }

    private func drawRightEye(
        context: GraphicsContext,
        at point: CGPoint,
        bh: CGFloat,
        style: EyeStyle
    ) {
        var ctx = context
        ctx.translateBy(x: point.x, y: point.y)

        switch style {
        case .pill:
            let d = bh * 0.23
            var p = Path()
            p.addEllipse(in: CGRect(x: -d / 2, y: -d / 2, width: d, height: d))
            ctx.fill(p, with: .color(rightEyeColor))

        case .wink:
            let d = bh * 0.24
            var p = Path()
            p.addEllipse(in: CGRect(x: -d / 2, y: -d / 2, width: d, height: d))
            ctx.fill(p, with: .color(rightEyeColor))

        case .happy:
            let r = bh * 0.135
            var p = Path()
            p.addArc(
                center: CGPoint(x: 0, y: bh * 0.06),
                radius: r,
                startAngle: .degrees(201.6),
                endAngle: .degrees(338.4),
                clockwise: false
            )
            ctx.stroke(
                p,
                with: .color(dancingColors.rightEye.color),
                style: StrokeStyle(lineWidth: max(1.2, bh * 0.088), lineCap: .round)
            )

        case .wide:
            let d = bh * 0.24
            var p = Path()
            p.addEllipse(in: CGRect(x: -d / 2, y: -d / 2, width: d, height: d))
            ctx.fill(p, with: .color(pendingBadgeColor))

        case .spiral:
            drawSpiralEye(
                context: ctx,
                radius: bh * 0.15,
                bh: bh,
                side: 1.0,
                color: dizzyColor
            )
        }
    }

    private func drawSpiralEye(
        context: GraphicsContext,
        radius: CGFloat,
        bh: CGFloat,
        side: CGFloat,
        color: Color
    ) {
        let t = CGFloat(currentTime - (originTime ?? currentTime))
        let maxA: CGFloat = 4.4 * .pi
        var p = Path()
        var a: CGFloat = 0
        while a < maxA {
            let progress = a / maxA
            let r = radius * (0.14 + 0.86 * progress)
            let aa = a + t * 9 * side
            let px = cos(aa) * r
            let py = sin(aa) * r
            if a == 0 {
                p.move(to: CGPoint(x: px, y: py))
            } else {
                p.addLine(to: CGPoint(x: px, y: py))
            }
            a += 0.2
        }
        context.stroke(
            p,
            with: .color(color),
            style: StrokeStyle(lineWidth: max(1.0, bh * 0.056), lineCap: .round)
        )
    }

    private func drawMouth(
        context: GraphicsContext,
        at point: CGPoint,
        bh: CGFloat,
        style: EyeStyle
    ) {
        let lineWidth = max(1.15, bh * 0.078)
        var ctx = context
        ctx.translateBy(x: point.x, y: point.y)

        switch style {
        case .pill, .wink:
            let r = bh * 0.145
            var p = Path()
            p.addArc(
                center: CGPoint(x: 0, y: -r * 0.65),
                radius: r,
                startAngle: .degrees(28),
                endAngle: .degrees(152),
                clockwise: false
            )
            ctx.stroke(p, with: .color(mouthColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

        case .happy:
            let beat = CGFloat(currentTime) * (112.0 / 60.0)
            let bounce = dancingLevel > 0.05 ? abs(sin(.pi * beat)) * bh * 0.028 * dancingLevel : 0
            let r = bh * 0.165
            var p = Path()
            p.addArc(
                center: CGPoint(x: 0, y: -r * 0.70 - bounce),
                radius: r,
                startAngle: .degrees(20),
                endAngle: .degrees(160),
                clockwise: false
            )
            ctx.stroke(p, with: .color(dancingColors.mouth.color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))

        case .wide:
            let r = bh * 0.075
            var p = Path()
            p.addEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
            ctx.stroke(p, with: .color(mouthColor), style: StrokeStyle(lineWidth: max(1.0, bh * 0.068)))

        case .spiral:
            let t = CGFloat(currentTime - (originTime ?? currentTime))
            let halfW = bh * 0.20
            let amp = bh * 0.05
            var p = Path()
            let steps = 16
            for i in 0...steps {
                let u = CGFloat(i) / CGFloat(steps)
                let x = -halfW + u * halfW * 2
                let y = sin(u * .pi * 2.5 + t * 10) * amp
                if i == 0 {
                    p.move(to: CGPoint(x: x, y: y))
                } else {
                    p.addLine(to: CGPoint(x: x, y: y))
                }
            }
            ctx.stroke(
                p,
                with: .color(mouthColor),
                style: StrokeStyle(lineWidth: max(1.05, bh * 0.068), lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func drawBadge(
        context: GraphicsContext,
        badge: BadgeKind,
        bh: CGFloat,
        bx: CGFloat,
        by: CGFloat
    ) {
        var ctx = context
        ctx.translateBy(x: bx, y: by)
        ctx.scaleBy(x: badgeScale, y: badgeScale)

        switch badge {
        case .none:
            break

        case .pendingBang:
            let outerR = max(4.2, bh * 0.26)
            let innerR = max(3.2, bh * 0.20)
            var ring = Path()
            ring.addEllipse(in: CGRect(x: -outerR, y: -outerR, width: outerR * 2, height: outerR * 2))
            ctx.fill(ring, with: .color(.black))

            var inner = Path()
            inner.addEllipse(in: CGRect(x: -innerR, y: -innerR, width: innerR * 2, height: innerR * 2))
            ctx.fill(inner, with: .color(pendingBadgeColor))

            // Crisp vector exclamation mark
            let stemW = innerR * 0.42
            let stemH = innerR * 0.82
            var stem = Path()
            stem.addRoundedRect(
                in: CGRect(x: -stemW / 2, y: -innerR * 0.62, width: stemW, height: stemH),
                cornerSize: CGSize(width: stemW / 2, height: stemW / 2)
            )
            ctx.fill(stem, with: .color(pendingBadgeGlyphColor))

            let dotR = stemW * 0.52
            var dot = Path()
            dot.addEllipse(in: CGRect(x: -dotR, y: innerR * 0.34, width: dotR * 2, height: dotR * 2))
            ctx.fill(dot, with: .color(pendingBadgeGlyphColor))
        }
    }

    // MARK: - Private Animation Helpers

    private func rebuildCachedColors() {
        let d = MascotAppearance.default
        let bodyTopRGB = Self.parseHexRGB(appearance.bodyTopHex) ?? Self.parseHexRGB(d.bodyTopHex) ?? (0.165, 0.180, 0.220)
        let bodyBottomRGB = Self.parseHexRGB(appearance.bodyBottomHex) ?? Self.parseHexRGB(d.bodyBottomHex) ?? (0.082, 0.090, 0.114)
        let rimRGB = Self.parseHexRGB(appearance.rimHex) ?? Self.parseHexRGB(d.rimHex) ?? (0.039, 0.518, 1.0)
        let leftRGB = Self.parseHexRGB(appearance.leftEyeHex) ?? Self.parseHexRGB(d.leftEyeHex) ?? (0.039, 0.518, 1.0)
        let rightRGB = Self.parseHexRGB(appearance.rightEyeHex) ?? Self.parseHexRGB(d.rightEyeHex) ?? (0.039, 0.518, 1.0)
        let winkRGB = Self.parseHexRGB(appearance.winkEyeHex) ?? Self.parseHexRGB(d.winkEyeHex) ?? (1.0, 1.0, 1.0)
        let mouthRGB = Self.parseHexRGB(appearance.mouthHex) ?? Self.parseHexRGB(d.mouthHex) ?? (1.0, 1.0, 1.0)
        let parsedSparkRGB = Self.parseHexRGB(appearance.sparkHex) ?? Self.parseHexRGB(d.sparkHex) ?? Colors.pendingAmber
        let parsedDizzyRGB = Self.parseHexRGB(appearance.dizzyAccentHex) ?? Self.parseHexRGB(d.dizzyAccentHex) ?? Colors.dizzyPink
        let parsedPendingRGB = Self.parseHexRGB(appearance.pendingBadgeHex) ?? Self.parseHexRGB(d.pendingBadgeHex) ?? Colors.pendingAmber

        bodyTopColor = Self.color(from: bodyTopRGB)
        bodyBottomColor = Self.color(from: bodyBottomRGB)
        rimTopBaseRGB = NotchMascotRGB(
            r: 0.45 + 0.55 * rimRGB.0,
            g: 0.45 + 0.55 * rimRGB.1,
            b: 0.45 + 0.55 * rimRGB.2
        )
        rimBottomBaseRGB = NotchMascotRGB(r: rimRGB.0, g: rimRGB.1, b: rimRGB.2)
        rimTopColorBase = rimTopBaseRGB.color
        rimBottomColorBase = rimBottomBaseRGB.color
        leftEyeColor = Self.color(from: leftRGB)
        rightEyeColor = Self.color(from: rightRGB)
        winkEyeColor = Self.color(from: winkRGB)
        mouthColor = Self.color(from: mouthRGB)
        sparkRGB = parsedSparkRGB
        sparkColor = Self.color(from: parsedSparkRGB)
        dizzyRGB = parsedDizzyRGB
        dizzyColor = Self.color(from: parsedDizzyRGB)
        pendingBadgeRGB = parsedPendingRGB
        pendingBadgeColor = Self.color(from: parsedPendingRGB)

        let luminance = 0.2126 * parsedPendingRGB.0 + 0.7152 * parsedPendingRGB.1 + 0.0722 * parsedPendingRGB.2
        pendingBadgeGlyphColor = luminance > 0.45 ? .black : .white
        dancingColors = Self.resolveDancingColors(appearance: appearance, mediaAccentHex: rawMediaAccentHex)
    }

    private static func color(from rgb: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(red: Double(rgb.0), green: Double(rgb.1), blue: Double(rgb.2))
    }

    private func updateTintTarget() {
        if isDizzy {
            targetTintRGB = dizzyRGB
            targetTintStrength = 0.55
        } else if isWinking {
            targetTintRGB = sparkRGB
            targetTintStrength = 0.34
        } else {
            switch mood {
            case .agentPending:
                targetTintRGB = pendingBadgeRGB
                targetTintStrength = 0.48
            case .dancing:
                targetTintRGB = dancingColors.bodyTint.tuple
                targetTintStrength = dancingColors.bodyTintStrength
            case .calm:
                targetTintStrength = 0
            }
        }
    }

    private func startSlapSquash() {
        slapSquashActive = true
        slapSquashElapsed = 0
    }

    private func setInteractionGlowHex(_ hex: String?) {
        guard currentInteractionGlowHex != hex else { return }
        currentInteractionGlowHex = hex
        onInteractionGlowHexChanged?(hex)
    }

    private func startBadgeAnimation(to target: CGFloat, duration: Double, shrinkingOut: Bool) {
        badgeAnimStart = currentTime
        badgeAnimFrom = badgeScale
        badgeAnimTo = target
        badgeAnimDuration = duration
        badgeShrinkingOut = shrinkingOut
    }

    private func updateBadgeAnimation(now: Double) {
        let elapsed = now - badgeAnimStart
        let duration = max(badgeAnimDuration, 0.001)
        let progress = min(1, max(0, CGFloat(elapsed / duration)))

        if badgeShrinkingOut {
            badgeScale = lerp(badgeAnimFrom, badgeAnimTo, easeInOut(progress))
            if progress >= 1 {
                displayedBadge = targetBadge
                badgeShrinkingOut = false
                if displayedBadge != .none {
                    startBadgeAnimation(to: 1, duration: 0.28, shrinkingOut: false)
                } else {
                    badgeScale = 0
                }
            }
        } else {
            let eased = (badgeAnimTo > badgeAnimFrom) ? easeOutBack(progress) : easeInOut(progress)
            badgeScale = max(0, lerp(badgeAnimFrom, badgeAnimTo, eased))
        }
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private func easeOut(_ t: CGFloat) -> CGFloat {
        1 - pow(1 - t, 3)
    }

    private func easeInOut(_ t: CGFloat) -> CGFloat {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    private func easeOutBack(_ t: CGFloat) -> CGFloat {
        let c1: CGFloat = 1.7
        let c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }

    private nonisolated static func parseHexRGB(_ hex: String?) -> (CGFloat, CGFloat, CGFloat)? {
        guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let sanitized = raw.replacingOccurrences(of: "#", with: "")
        guard sanitized.count == 3 || sanitized.count == 6 || sanitized.count == 8 else {
            return nil
        }
        var value: UInt64 = 0
        guard Scanner(string: sanitized).scanHexInt64(&value) else {
            return nil
        }
        switch sanitized.count {
        case 3:
            return (
                CGFloat((value >> 8) & 0xF) / 15.0,
                CGFloat((value >> 4) & 0xF) / 15.0,
                CGFloat(value & 0xF) / 15.0
            )
        case 6:
            return (
                CGFloat((value >> 16) & 0xFF) / 255.0,
                CGFloat((value >> 8) & 0xFF) / 255.0,
                CGFloat(value & 0xFF) / 255.0
            )
        case 8:
            return (
                CGFloat((value >> 24) & 0xFF) / 255.0,
                CGFloat((value >> 16) & 0xFF) / 255.0,
                CGFloat((value >> 8) & 0xFF) / 255.0
            )
        default:
            return nil
        }
    }
}

public struct NotchMascotView: View {
    public let mood: NotchMascotMood
    public let mediaAccentHex: String?
    public let appearance: MascotAppearance
    public let isActive: Bool
    public let isHovered: Bool
    public let anchorScreenPoint: CGPoint?
    public let anchorScreenPointProvider: (() -> CGPoint?)?
    public let canvasSize: CGFloat
    public let canvasWidth: CGFloat
    public let canvasHeight: CGFloat
    public let tapPulse: Int
    public let slapPulse: Int
    public let winkPulse: Int
    public let dizzyPulse: Int
    public let targetFPS: Double
    public let onInteractionGlowHexChanged: ((String?) -> Void)?

    @StateObject private var engine = NotchMascotEngine()

    public init(
        mood: NotchMascotMood,
        mediaAccentHex: String? = nil,
        appearance: MascotAppearance = .default,
        isActive: Bool,
        isHovered: Bool = false,
        anchorScreenPoint: CGPoint? = nil,
        anchorScreenPointProvider: (() -> CGPoint?)? = nil,
        canvasSize: CGFloat = 28,
        canvasWidth: CGFloat? = nil,
        tapPulse: Int = 0,
        slapPulse: Int = 0,
        winkPulse: Int = 0,
        dizzyPulse: Int = 0,
        targetFPS: Double = NotchMascotClock.idleFPS,
        onInteractionGlowHexChanged: ((String?) -> Void)? = nil
    ) {
        self.mood = mood
        self.mediaAccentHex = mediaAccentHex
        self.appearance = appearance
        self.isActive = isActive
        self.isHovered = isHovered
        self.anchorScreenPoint = anchorScreenPoint
        self.anchorScreenPointProvider = anchorScreenPointProvider
        self.canvasSize = canvasSize
        self.canvasHeight = canvasSize
        self.canvasWidth = canvasWidth ?? (canvasSize * 1.65).rounded()
        self.tapPulse = tapPulse
        self.slapPulse = slapPulse
        self.winkPulse = winkPulse
        self.dizzyPulse = dizzyPulse
        self.targetFPS = targetFPS
        self.onInteractionGlowHexChanged = onInteractionGlowHexChanged
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: NotchMascotClock.interval(forFPS: targetFPS), paused: !isActive)) { timeline in
            let frame = timeline.date
            Canvas { context, size in
                _ = frame
                engine.setAppearance(appearance)
                engine.syncMood(mood, accentHex: mediaAccentHex)
                if isActive {
                    let mouseLocation = NSEvent.mouseLocation
                    let resolvedAnchor = anchorScreenPoint ?? anchorScreenPointProvider?()
                    engine.advance(
                        to: frame,
                        anchorScreenPoint: resolvedAnchor,
                        mouseLocation: mouseLocation,
                        fps: targetFPS
                    )
                }
                engine.draw(context: context, size: size)
            }
            .frame(width: canvasWidth, height: canvasHeight)
        }
        .frame(width: canvasWidth, height: canvasHeight)
        .onAppear {
            engine.onInteractionGlowHexChanged = onInteractionGlowHexChanged
            engine.setAppearance(appearance)
            engine.syncMood(mood, accentHex: mediaAccentHex)
        }
        .onChange(of: appearance) { newAppearance in
            engine.setAppearance(newAppearance)
        }
        .onChange(of: mood) { newMood in
            engine.setMood(newMood, accentHex: mediaAccentHex)
        }
        .onChange(of: mediaAccentHex) { newAccentHex in
            engine.setMood(mood, accentHex: newAccentHex)
        }
        .onChange(of: isHovered) { hovering in
            if hovering {
                engine.triggerHoverPerk()
            }
        }
        .onChange(of: tapPulse) { _ in
            engine.triggerHoverPerk()
        }
        .onChange(of: slapPulse) { _ in
            engine.slap()
        }
        .onChange(of: winkPulse) { _ in
            engine.triggerWink()
        }
        .onChange(of: dizzyPulse) { _ in
            engine.triggerDizzy()
        }
    }
}
