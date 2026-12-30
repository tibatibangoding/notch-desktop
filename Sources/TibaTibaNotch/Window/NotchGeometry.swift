import AppKit
import CoreGraphics
import Foundation

public struct NotchScreenMetrics: Equatable, Sendable {
    public let screenFrame: NSRect
    public let safeAreaTop: CGFloat
    public let auxLeftWidth: CGFloat
    public let auxRightWidth: CGFloat
    public let hasPhysicalNotch: Bool
    public let notchWidth: CGFloat
    public let notchHeight: CGFloat

    public init(
        screenFrame: NSRect,
        safeAreaTop: CGFloat,
        auxLeftWidth: CGFloat,
        auxRightWidth: CGFloat,
        hasPhysicalNotch: Bool,
        notchWidth: CGFloat,
        notchHeight: CGFloat
    ) {
        self.screenFrame = screenFrame
        self.safeAreaTop = safeAreaTop
        self.auxLeftWidth = auxLeftWidth
        self.auxRightWidth = auxRightWidth
        self.hasPhysicalNotch = hasPhysicalNotch
        self.notchWidth = notchWidth
        self.notchHeight = notchHeight
    }
}

public enum NotchGeometry {
    public static let virtualNotchWidth: CGFloat = 200
    public static let virtualNotchHeight: CGFloat = 32
    public static let dropZoneTriggerHeight: CGFloat = 90
    public static let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")

    public static func metrics(
        screenFrame: NSRect,
        safeAreaTop: CGFloat,
        auxLeftWidth: CGFloat,
        auxRightWidth: CGFloat
    ) -> NotchScreenMetrics {
        let clampedSafeTop = max(0, safeAreaTop)
        let clampedAuxLeft = max(0, auxLeftWidth)
        let clampedAuxRight = max(0, auxRightWidth)
        let hasPhysicalNotch = clampedSafeTop > 0

        let notchWidth: CGFloat
        let notchHeight: CGFloat

        if hasPhysicalNotch {
            let computedWidth = screenFrame.width - clampedAuxLeft - clampedAuxRight
            if clampedAuxLeft > 0 && clampedAuxRight > 0 && computedWidth > 0 {
                notchWidth = computedWidth
            } else {
                notchWidth = virtualNotchWidth
            }
            notchHeight = clampedSafeTop
        } else {
            notchWidth = virtualNotchWidth
            notchHeight = virtualNotchHeight
        }

        return NotchScreenMetrics(
            screenFrame: screenFrame,
            safeAreaTop: clampedSafeTop,
            auxLeftWidth: clampedAuxLeft,
            auxRightWidth: clampedAuxRight,
            hasPhysicalNotch: hasPhysicalNotch,
            notchWidth: notchWidth,
            notchHeight: notchHeight
        )
    }

    public static func metrics(for screen: NSScreen) -> NotchScreenMetrics {
        let safeTop = screen.safeAreaInsets.top
        let auxLeft = screen.auxiliaryTopLeftArea?.width ?? 0
        let auxRight = screen.auxiliaryTopRightArea?.width ?? 0
        return metrics(
            screenFrame: screen.frame,
            safeAreaTop: safeTop,
            auxLeftWidth: auxLeft,
            auxRightWidth: auxRight
        )
    }

    public static func panelFrame(
        for state: NotchState,
        metrics: NotchScreenMetrics,
        hasIdleActivity: Bool = false
    ) -> NSRect {
        let ref = state.referenceSize
        let width: CGFloat
        let height: CGFloat

        if metrics.hasPhysicalNotch {
            switch state {
            case .idle:
                let extraWidth: CGFloat = hasIdleActivity ? 116 : 108
                width = max(metrics.notchWidth + extraWidth, ref.width + extraWidth)
                height = metrics.notchHeight
            case .compactPill:
                width = max(metrics.notchWidth + 240, ref.width)
                height = max(metrics.notchHeight, ref.height)
            case .expandedStandard, .expandedDiscord, .dropZone:
                width = max(metrics.notchWidth + 80, ref.width)
                height = ref.height + metrics.notchHeight
            }
        } else {
            width = ref.width
            height = ref.height
        }

        let clampedWidth = metrics.screenFrame.width > 0 ? min(width, metrics.screenFrame.width) : width
        let clampedHeight = metrics.screenFrame.height > 0 ? min(height, metrics.screenFrame.height) : height
        let x = round(metrics.screenFrame.midX - clampedWidth / 2.0)
        let y = metrics.screenFrame.maxY - clampedHeight
        return NSRect(x: x, y: y, width: clampedWidth, height: clampedHeight)
    }

    public static func panelFrame(
        for state: NotchState,
        on screen: NSScreen,
        hasIdleActivity: Bool = false
    ) -> NSRect {
        panelFrame(for: state, metrics: metrics(for: screen), hasIdleActivity: hasIdleActivity)
    }

    public static func resolveScreen(
        preference: DisplayPreference,
        screens: [NSScreen],
        mouseLocation: NSPoint
    ) -> NSScreen? {
        guard !screens.isEmpty else { return nil }

        switch preference {
        case .builtIn:
            if let builtIn = screens.first(where: { screen in
                guard let displayID = displayID(for: screen) else { return false }
                return CGDisplayIsBuiltin(displayID) != 0
            }) {
                return builtIn
            }
            if let notched = screens.first(where: { $0.safeAreaInsets.top > 0 }) {
                return notched
            }
            return primaryScreen(in: screens)

        case .primary:
            return primaryScreen(in: screens)

        case .mouseScreen:
            if let hovered = screens.first(where: { containsPointInclusively($0.frame, mouseLocation) }) {
                return hovered
            }
            return primaryScreen(in: screens)

        case .specific(let id):
            if let byNumber = screens.first(where: { screenNumberString(for: $0) == id }) {
                return byNumber
            }
            if let byName = screens.first(where: { $0.localizedName == id }) {
                return byName
            }
            return primaryScreen(in: screens)
        }
    }

    public static func dropTriggerZone(metrics: NotchScreenMetrics) -> NSRect {
        let desiredWidth = max(metrics.notchWidth + 160, 360)
        let width = min(desiredWidth, metrics.screenFrame.width)
        let height = min(dropZoneTriggerHeight, metrics.screenFrame.height)
        let x = round(metrics.screenFrame.midX - width / 2.0)
        let y = metrics.screenFrame.maxY - height
        return NSRect(x: x, y: y, width: width, height: height)
    }

    public nonisolated static func isFullscreenActive(
        screenFrame: NSRect,
        safeAreaTop: CGFloat,
        primaryScreenHeight: CGFloat,
        frontmostPID: pid_t,
        selfPID: pid_t
    ) -> Bool {
        guard frontmostPID > 0, frontmostPID != selfPID else {
            return false
        }

        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        let clampedSafeTop = max(safeAreaTop, 0)
        let minExpectedWidth = screenFrame.width - 2
        let minFullHeight = screenFrame.height - 2
        let minBelowNotchHeight = screenFrame.height - clampedSafeTop - 2
        let center = NSPoint(x: screenFrame.midX, y: screenFrame.midY)
        let menuBarLayer = Int(CGWindowLevelForKey(.mainMenuWindow))

        var hasWindowCoveringBelowNotch = false
        var hasVisibleMenuBar = false

        for info in windowList {
            guard let layer = info[kCGWindowLayer as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let quartzRect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            // Quartz window coordinates use top-left origin anchored to the primary screen height.
            let cocoaRect = NSRect(
                x: quartzRect.origin.x,
                y: primaryScreenHeight - quartzRect.origin.y - quartzRect.size.height,
                width: quartzRect.size.width,
                height: quartzRect.size.height
            )

            if layer == 0,
               let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
               ownerPID == frontmostPID,
               cocoaRect.width >= minExpectedWidth,
               cocoaRect.contains(center) {
                if cocoaRect.height >= minFullHeight {
                    return true
                }
                if clampedSafeTop > 0 && cocoaRect.height >= minBelowNotchHeight {
                    hasWindowCoveringBelowNotch = true
                }
            } else if layer == menuBarLayer {
                let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
                if alpha > 0,
                   cocoaRect.width >= screenFrame.width * 0.8,
                   cocoaRect.height > 0,
                   cocoaRect.maxY >= screenFrame.maxY - 2,
                   cocoaRect.minY < screenFrame.maxY,
                   cocoaRect.midX >= screenFrame.minX,
                   cocoaRect.midX <= screenFrame.maxX {
                    hasVisibleMenuBar = true
                }
            }
        }

        if hasWindowCoveringBelowNotch {
            return !hasVisibleMenuBar
        }
        return false
    }

    public static func screenIdentifier(for screen: NSScreen) -> String {
        screenNumberString(for: screen) ?? screen.localizedName
    }

    private static func primaryScreen(in screens: [NSScreen]) -> NSScreen? {
        screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[screenNumberKey] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    private static func screenNumberString(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[screenNumberKey] as? NSNumber else {
            return nil
        }
        return String(number.uint32Value)
    }

    private static func containsPointInclusively(_ rect: NSRect, _ point: NSPoint) -> Bool {
        point.x >= rect.minX &&
        point.x <= rect.maxX &&
        point.y >= rect.minY &&
        point.y <= rect.maxY
    }
}
