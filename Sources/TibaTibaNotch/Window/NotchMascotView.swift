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
    public static var idleInterval: TimeInterval { 0.9 / idleFPS }

    public static func steps(forFPS fps: Double) -> Int {
        max(1, Int((engineFPS / max(fps, 1)).rounded()))
    }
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
        static let baseTop = Color(red: 0.929, green: 0.929, blue: 0.937)       // #EDEDEF
        static let baseBottom = Color(red: 0.769, green: 0.773, blue: 0.792)    // #C4C5CA
        static let ink = Color(red: 0.102, green: 0.082, blue: 0.071)           // #1A1412
        static let blush = Color(red: 1.0, green: 0.471, blue: 0.588)
        static let pendingAmber: (CGFloat, CGFloat, CGFloat) = (0.961, 0.647, 0.141) // #F5A524
    }

    // Current animated state (intentionally non-@Published for zero SwiftUI invalidation overhead)
    public private(set) var mood: NotchMascotMood = .calm
    public private(set) var yaw: CGFloat = 0
    public private(set) var pitch: CGFloat = 0
    public private(set) var sx: CGFloat = 1
    public private(set) var sy: CGFloat = 1
    public private(set) var oy: CGFloat = 0
    public private(set) var open: CGFloat = 1
    public private(set) var blush: CGFloat = 0.22
    public private(set) var dancingLevel: CGFloat = 0
    public private(set) var badgeScale: CGFloat = 0

    // Look target normalized in (-1...1)
    private var lookTargetX: CGFloat = 0
    private var lookTargetY: CGFloat = 0

    // Media accent tint RGB
    private var mediaAccentRGB: (CGFloat, CGFloat, CGFloat)?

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

    // Blink state machine (driven strictly inside update(dt:now:))
    private var blinkActive: Bool = false
    private var blinkElapsed: Double = 0
    private var nextBlinkAt: Double = 2.4
    private var pendingDoubleBlinkAt: Double?

    // Hover perk state (driven strictly inside update(dt:now:))
    private var hoverPerkActive: Bool = false
    private var hoverPerkElapsed: Double = 0

    // Pending hop state (driven strictly inside update(dt:now:))
    private var pendingHopActive: Bool = false
    private var pendingHopElapsed: Double = 0

    // Timing state
    private var originTime: Double?
    private var currentTime: Double = 0
    private var lastFrameTimestamp: Double?

    public init() {}

    // MARK: - Pure Geometry Helpers

    public nonisolated static func projectEyes(
        radius R: CGFloat,
        yaw: CGFloat,
        pitch: CGFloat
    ) -> [NotchMascotEyeProjection] {
        let rx = R * 1.14
        let ry = R * 0.88
        let eyeSp: CGFloat = 0.37
        let eyeP: CGFloat = -0.12
        let eyeW: CGFloat = 0.25 * R
        let eyeH: CGFloat = 0.27 * R

        return [-1.0 as CGFloat, 1.0 as CGFloat].map { sd in
            let eyeYaw = sd * eyeSp + yaw
            let eyePitch = eyeP + pitch
            let cp = cos(eyePitch)
            let visible = cos(eyeYaw) * cp > 0.04
            let x = sin(eyeYaw) * cp * rx
            let y = -sin(eyePitch) * ry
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

    // MARK: - Public Controls

    public func setMood(_ newMood: NotchMascotMood, accentHex: String? = nil) {
        let parsedAccent = Self.parseHexRGB(accentHex)
        let moodChanged = (newMood != mood)
        let accentChanged = (parsedAccent?.0 != mediaAccentRGB?.0
            || parsedAccent?.1 != mediaAccentRGB?.1
            || parsedAccent?.2 != mediaAccentRGB?.2)

        guard moodChanged || accentChanged else { return }

        let previousMood = mood
        mood = newMood
        mediaAccentRGB = parsedAccent

        updateTintTarget()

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
        } else if previousMood != newMood && newMood != .dancing {
            triggerBlink(allowDouble: false)
        }
    }

    public func setLookTarget(x: CGFloat, y: CGFloat) {
        lookTargetX = max(-1, min(1, x))
        lookTargetY = max(-1, min(1, y))
    }

    public func triggerHoverPerk() {
        hoverPerkActive = true
        hoverPerkElapsed = 0
        triggerBlink(allowDouble: false)
    }

    public func advance(
        to date: Date,
        anchorScreenPoint: CGPoint?,
        mouseLocation: CGPoint
    ) {
        let timestamp = date.timeIntervalSinceReferenceDate
        let rawDt: Double
        if let last = lastFrameTimestamp {
            rawDt = timestamp - last
        } else {
            rawDt = 1.0 / NotchMascotClock.idleFPS
        }
        lastFrameTimestamp = timestamp

        if let anchor = anchorScreenPoint {
            let target = Self.computeLookTarget(mouseLocation: mouseLocation, anchorPoint: anchor)
            setLookTarget(x: target.x, y: target.y)
        } else {
            setLookTarget(x: 0, y: 0)
        }

        let clampedDt = min(max(rawDt, 0), 0.05)
        let steps = NotchMascotClock.steps(forFPS: NotchMascotClock.idleFPS)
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
            nextBlinkAt = now + Double.random(in: 1.6...3.2)
            badgeAnimStart = now
        }
        currentTime = now

        let t = CGFloat(now - (originTime ?? now))
        let kLook = CGFloat(1 - pow(0.0025, dt))
        let kGen = CGFloat(1 - pow(0.0008, dt))
        let kTint = CGFloat(1 - pow(0.002, dt))

        // Look tracking (sign convention: Cocoa Y-up cursor below -> negative lookTargetY -> negative pitch -> downward shift in canvas Y-down)
        let tgYaw = lookTargetX * 0.62
        let tgPitch = lookTargetY * 0.50
        yaw += (tgYaw - yaw) * kLook
        pitch += (tgPitch - pitch) * kLook

        // Breathing & hover perk scale
        let targetSx: CGFloat = 1 - sin(t * 2.0) * 0.013
        let targetSy: CGFloat = 1 + sin(t * 2.0) * 0.022
        var targetOy: CGFloat = (mood == .agentPending) ? -abs(sin(t * 5.2)) * 0.07 : 0

        if hoverPerkActive {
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
        switch mood {
        case .dancing: targetBlush = 0.55
        case .agentPending: targetBlush = 0.36
        case .calm: targetBlush = 0.22
        }
        blush += (targetBlush - blush) * kGen

        // Tint interpolation
        tintStrength += (targetTintStrength - tintStrength) * kTint
        tintRGB = (
            tintRGB.0 + (targetTintRGB.0 - tintRGB.0) * kTint,
            tintRGB.1 + (targetTintRGB.1 - tintRGB.1) * kTint,
            tintRGB.2 + (targetTintRGB.2 - tintRGB.2) * kTint
        )

        // Dance level fade: fade-in 0.3s, fade-out 0.5s
        let danceTarget: CGFloat = (mood == .dancing) ? 1 : 0
        if dancingLevel < danceTarget {
            dancingLevel = min(danceTarget, dancingLevel + CGFloat(dt) / 0.3)
        } else if dancingLevel > danceTarget {
            dancingLevel = max(danceTarget, dancingLevel - CGFloat(dt) / 0.5)
        }

        // Blink scheduling & curve (70ms close, 130ms open)
        if let doubleAt = pendingDoubleBlinkAt, now >= doubleAt {
            pendingDoubleBlinkAt = nil
            triggerBlink(allowDouble: false)
        } else if now >= nextBlinkAt {
            triggerBlink(allowDouble: true)
            nextBlinkAt = now + 2.2 + Double.random(in: 0...3.2)
        }

        if blinkActive {
            blinkElapsed += dt
            if blinkElapsed < 0.07 {
                let u = easeInOut(CGFloat(blinkElapsed / 0.07))
                open = lerp(1.0, 0.06, u)
            } else if blinkElapsed < 0.20 {
                let u = easeOut(CGFloat((blinkElapsed - 0.07) / 0.13))
                open = lerp(0.06, 1.0, u)
            } else {
                open = 1.0
                blinkActive = false
            }
        } else {
            open = 1.0
        }

        // Badge scale animation
        updateBadgeAnimation(now: now)
    }

    // MARK: - Drawing

    public func draw(context: GraphicsContext, size: CGSize) {
        let W = size.width
        let H = size.height
        let R = W * 0.30
        let rx = R * 1.14
        let ry = R * 0.88
        let cx = W / 2
        let cy = H / 2 + oy * R + R * 0.06

        var rootCtx = context

        // 112-BPM musical bounce/sway around bottom pivot
        if dancingLevel > 0.001 {
            let px = W / 2
            let py = H / 2 + oy * R + R * 0.06 + ry
            let beat = CGFloat(currentTime) * (112.0 / 60.0)
            let hop = abs(sin(.pi * beat))
            let land = pow(1 - hop, 6)
            let l = dancingLevel

            rootCtx.translateBy(x: px + 0.08 * R * sin(.pi * beat) * l, y: py - 0.18 * R * hop * l)
            rootCtx.rotate(by: .radians(0.10 * sin(.pi * beat) * l))
            rootCtx.scaleBy(x: 1 + 0.045 * land * l, y: 1 - 0.06 * land * l)
            rootCtx.translateBy(x: -px, y: -py)
        }

        // Body draw pass
        var bodyCtx = rootCtx
        bodyCtx.translateBy(x: cx, y: cy)
        bodyCtx.scaleBy(x: sx, y: sy)

        let bodyPath = superellipsePath(rx: rx, ry: ry, exponent: 2.7, segments: 64)

        // Base diagonal plush gradient
        bodyCtx.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(colors: [Colors.baseTop, Colors.baseBottom]),
                startPoint: CGPoint(x: rx * 0.7, y: -ry * 0.85),
                endPoint: CGPoint(x: -rx * 0.8, y: ry * 0.9)
            )
        )

        // Optional bottom-up mood tint (amber for .agentPending, subtle media accent for .dancing)
        if tintStrength > 0.01 {
            let tc = Color(red: Double(tintRGB.0), green: Double(tintRGB.1), blue: Double(tintRGB.2))
            bodyCtx.fill(
                bodyPath,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: tc.opacity(Double(tintStrength)), location: 0),
                        .init(color: tc.opacity(0), location: 1)
                    ]),
                    startPoint: CGPoint(x: 0, y: ry),
                    endPoint: CGPoint(x: 0, y: -ry)
                )
            )
        }

        // Radial rim shadow
        bodyCtx.fill(
            bodyPath,
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .clear, location: 0.6),
                    .init(color: Color.black.opacity(0.20), location: 1.0)
                ]),
                center: .zero,
                startRadius: R * 0.15,
                endRadius: R * 1.25
            )
        )

        // Top-right radial specular highlight
        bodyCtx.fill(
            bodyPath,
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color.white.opacity(0.56), location: 0),
                    .init(color: .clear, location: 1.0)
                ]),
                center: CGPoint(x: rx * 0.34, y: -ry * 0.46),
                startRadius: 0,
                endRadius: R * 0.42
            )
        )

        // Rosy blush ovals clipped to body path
        if blush > 0.01 {
            var blushCtx = bodyCtx
            blushCtx.clip(to: bodyPath)
            let blushShift = sin(yaw) * rx * 0.75
            let by = ry * 0.20
            let bw = R * 0.34
            let bh = R * 0.20
            for sd in [-1.0 as CGFloat, 1.0 as CGFloat] {
                let bx = sd * rx * 0.55 + blushShift
                let rect = CGRect(x: bx - bw / 2, y: by - bh / 2, width: bw, height: bh)
                var oval = Path()
                oval.addEllipse(in: rect)
                blushCtx.fill(oval, with: .color(Colors.blush.opacity(Double(0.5 * blush))))
            }
        }

        // Eyes clipped to body path
        drawEyes(context: bodyCtx, bodyPath: bodyPath, R: R)

        // Top-left shoulder badge with solid black cutout ring
        if displayedBadge != .none && badgeScale > 0.01 {
            drawBadge(context: rootCtx, badge: displayedBadge, R: R, cx: cx, cy: cy)
        }
    }

    // MARK: - Private Draw Helpers

    private func superellipsePath(rx: CGFloat, ry: CGFloat, exponent: CGFloat, segments: Int) -> Path {
        let invExp = 2.0 / exponent
        var path = Path()
        for i in 0...segments {
            let angle = CGFloat(i) / CGFloat(segments) * .pi * 2
            let ca = cos(angle)
            let sa = sin(angle)
            let px = rx * (ca >= 0 ? pow(ca, invExp) : -pow(-ca, invExp))
            let py = ry * (sa >= 0 ? pow(sa, invExp) : -pow(-sa, invExp))
            if i == 0 {
                path.move(to: CGPoint(x: px, y: py))
            } else {
                path.addLine(to: CGPoint(x: px, y: py))
            }
        }
        path.closeSubpath()
        return path
    }

    private func currentEyeStyle() -> EyeStyle {
        if mood == .agentPending {
            return .wide
        }
        if dancingLevel > 0.15 {
            return .happy
        }
        return .pill
    }

    private func drawEyes(context: GraphicsContext, bodyPath: Path, R: CGFloat) {
        var clippedCtx = context
        clippedCtx.clip(to: bodyPath)

        let style = currentEyeStyle()
        let projections = Self.projectEyes(radius: R, yaw: yaw, pitch: pitch)

        for eye in projections where eye.visible {
            var eyeCtx = clippedCtx
            eyeCtx.translateBy(x: eye.x, y: eye.y)
            eyeCtx.scaleBy(x: eye.scaleX, y: eye.scaleY)

            switch style {
            case .pill:
                let w = eye.width
                let h = max(eye.height * open, w * 0.30)
                let cr = min(w / 2, h / 2)
                var p = Path()
                p.addRoundedRect(
                    in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h),
                    cornerSize: CGSize(width: cr, height: cr)
                )
                eyeCtx.fill(p, with: .color(Colors.ink))

            case .wide:
                let w = eye.width * 1.15
                let h = max(eye.height * 1.15 * open, w * 0.30)
                let cr = min(w / 2, h / 2)
                var p = Path()
                p.addRoundedRect(
                    in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h),
                    cornerSize: CGSize(width: cr, height: cr)
                )
                eyeCtx.fill(p, with: .color(Colors.ink))

            case .happy:
                let w = eye.width
                let h = eye.height
                var p = Path()
                p.addArc(
                    center: CGPoint(x: 0, y: h * 0.18),
                    radius: w * 0.82,
                    startAngle: .degrees(192),
                    endAngle: .degrees(168),
                    clockwise: true
                )
                eyeCtx.stroke(
                    p,
                    with: .color(Colors.ink),
                    style: StrokeStyle(lineWidth: w * 0.50, lineCap: .round)
                )
            }
        }
    }

    private func drawBadge(
        context: GraphicsContext,
        badge: BadgeKind,
        R: CGFloat,
        cx: CGFloat,
        cy: CGFloat
    ) {
        let bx = cx - R * 0.72 * sx
        let by = cy - R * 0.72 * sy
        var ctx = context
        ctx.translateBy(x: bx, y: by)
        ctx.scaleBy(x: badgeScale, y: badgeScale)

        switch badge {
        case .none:
            break

        case .pendingBang:
            let outerR = R * 0.34
            let innerR = R * 0.26
            var ring = Path()
            ring.addEllipse(in: CGRect(x: -outerR, y: -outerR, width: outerR * 2, height: outerR * 2))
            ctx.fill(ring, with: .color(.black))

            var inner = Path()
            inner.addEllipse(in: CGRect(x: -innerR, y: -innerR, width: innerR * 2, height: innerR * 2))
            ctx.fill(
                inner,
                with: .color(
                    Color(
                        red: Double(Colors.pendingAmber.0),
                        green: Double(Colors.pendingAmber.1),
                        blue: Double(Colors.pendingAmber.2)
                    )
                )
            )

            // Crisp vector exclamation mark
            let stemW = innerR * 0.42
            let stemH = innerR * 0.82
            var stem = Path()
            stem.addRoundedRect(
                in: CGRect(x: -stemW / 2, y: -innerR * 0.62, width: stemW, height: stemH),
                cornerSize: CGSize(width: stemW / 2, height: stemW / 2)
            )
            ctx.fill(stem, with: .color(.black))

            let dotR = stemW * 0.52
            var dot = Path()
            dot.addEllipse(in: CGRect(x: -dotR, y: innerR * 0.34, width: dotR * 2, height: dotR * 2))
            ctx.fill(dot, with: .color(.black))
        }
    }

    // MARK: - Private Animation Helpers

    private func updateTintTarget() {
        switch mood {
        case .agentPending:
            targetTintRGB = Colors.pendingAmber
            targetTintStrength = 0.62
        case .dancing:
            if let accent = mediaAccentRGB {
                targetTintRGB = accent
                targetTintStrength = 0.36
            } else {
                targetTintStrength = 0
            }
        case .calm:
            targetTintStrength = 0
        }
    }

    private func triggerBlink(allowDouble: Bool) {
        if !blinkActive {
            blinkActive = true
            blinkElapsed = 0
        }
        if allowDouble && Double.random(in: 0...1) < 0.22 {
            pendingDoubleBlinkAt = currentTime + 0.23
        }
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

    private static func parseHexRGB(_ hex: String?) -> (CGFloat, CGFloat, CGFloat)? {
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
    public let isActive: Bool
    public let isHovered: Bool
    public let anchorScreenPoint: CGPoint?
    public let canvasSize: CGFloat

    @StateObject private var engine = NotchMascotEngine()

    public init(
        mood: NotchMascotMood,
        mediaAccentHex: String? = nil,
        isActive: Bool,
        isHovered: Bool = false,
        anchorScreenPoint: CGPoint? = nil,
        canvasSize: CGFloat = 28
    ) {
        self.mood = mood
        self.mediaAccentHex = mediaAccentHex
        self.isActive = isActive
        self.isHovered = isHovered
        self.anchorScreenPoint = anchorScreenPoint
        self.canvasSize = canvasSize
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: NotchMascotClock.idleInterval, paused: !isActive)) { timeline in
            Canvas { context, size in
                if isActive {
                    let mouseLocation = NSEvent.mouseLocation
                    engine.advance(
                        to: timeline.date,
                        anchorScreenPoint: anchorScreenPoint,
                        mouseLocation: mouseLocation
                    )
                }
                engine.draw(context: context, size: size)
            }
            .frame(width: canvasSize, height: canvasSize)
        }
        .frame(width: canvasSize, height: canvasSize)
        .onAppear {
            engine.setMood(mood, accentHex: mediaAccentHex)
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
    }
}
