import AppKit
import SwiftUI

public struct DraggableFileView: NSViewRepresentable {
    public let fileURL: URL
    public var tooltip: String?

    public init(fileURL: URL, tooltip: String? = "Drag out to Finder, Slack, or Discord") {
        self.fileURL = fileURL
        self.tooltip = tooltip
    }

    public func makeNSView(context: Context) -> DraggableFileNSView {
        let view = DraggableFileNSView()
        view.fileURL = fileURL
        view.toolTip = tooltip
        return view
    }

    public func updateNSView(_ nsView: DraggableFileNSView, context: Context) {
        if nsView.fileURL != fileURL {
            nsView.fileURL = fileURL
        }
        if nsView.toolTip != tooltip {
            nsView.toolTip = tooltip
        }
    }
}

public final class DraggableFileNSView: NSView, NSDraggingSource {
    public var fileURL: URL? {
        didSet {
            if fileURL != oldValue {
                needsDisplay = true
            }
        }
    }

    private var isHovering = false
    private var trackingArea: NSTrackingArea?
    private var mouseDownPoint: NSPoint?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 5
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.cornerRadius = 5
    }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 22, height: 20)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovering = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let bgColor = isHovering
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.white.withAlphaComponent(0.06)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        bgColor.setFill()
        path.fill()

        if let symbol = NSImage(
            systemSymbolName: "arrow.up.right.square",
            accessibilityDescription: "Drag file"
        ) {
            let tint = isHovering ? NSColor.white : NSColor.white.withAlphaComponent(0.75)
            let sizeConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
            let colorConfig = NSImage.SymbolConfiguration(paletteColors: [tint])
            let configured = symbol.withSymbolConfiguration(sizeConfig.applying(colorConfig)) ?? symbol

            let imageSize = NSSize(width: 12, height: 12)
            let drawRect = NSRect(
                x: (bounds.width - imageSize.width) / 2,
                y: (bounds.height - imageSize.height) / 2,
                width: imageSize.width,
                height: imageSize.height
            )
            configured.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
    }

    public override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
    }

    public override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
        NSCursor.openHand.set()
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let fileURL = fileURL else { return }
        guard let start = mouseDownPoint else { return }

        let currentPoint = convert(event.locationInWindow, from: nil)
        let dx = currentPoint.x - start.x
        let dy = currentPoint.y - start.y
        if hypot(dx, dy) < 2 {
            return
        }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            mouseDownPoint = nil
            return
        }

        let item = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
        let previewIcon = NSWorkspace.shared.icon(forFile: fileURL.path)
        previewIcon.size = NSSize(width: 36, height: 36)

        let previewOrigin = NSPoint(
            x: currentPoint.x - 18,
            y: currentPoint.y - 18
        )
        item.setDraggingFrame(NSRect(origin: previewOrigin, size: previewIcon.size), contents: previewIcon)

        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        mouseDownPoint = nil
    }

    // MARK: - NSDraggingSource

    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        return .copy
    }

    public func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        if NSCursor.current == .closedHand {
            NSCursor.openHand.set()
        }
    }
}
