import Combine
import CoreGraphics
import Foundation

@MainActor
public final class AppState: ObservableObject {
    @Published public var notchState: NotchState = .idle
    @Published public var selectedTab: NotchTab = .agents
    @Published public var compactAlert: CompactAlert?
    @Published public var pendingAgentCount: Int = 0
    @Published public var isMediaPlaying: Bool = false
    @Published public var isMediaAudioPlaying: Bool = false
    @Published public var activeMediaArtworkData: Data? = nil
    @Published public var activeMediaAccentHex: String? = nil
    @Published public var discordUnreadCount: Int = 0
    @Published public var discordMentionCount: Int = 0
    @Published public var isTextInputActive: Bool = false
    @Published public var isPanelVisible: Bool = true
    @Published public var isScreenAsleep: Bool = false
    @Published public var hasPhysicalNotch: Bool = false
    @Published public var physicalNotchWidth: CGFloat = 0
    @Published public var physicalNotchHeight: CGFloat = 0
    @Published public var showIdleMascot: Bool = true
    @Published public var mascotAppearance: MascotAppearance = .default
    public var panelScreenFrame: NSRect = .zero

    public var hasIdleActivity: Bool {
        pendingAgentCount > 0 || isMediaPlaying || discordUnreadCount > 0 || discordMentionCount > 0
    }

    public var onOpenSettings: (() -> Void)?
    public var onDroppedFileURLs: (([URL]) -> Void)?

    private var alertDismissTask: Task<Void, Never>?
    private var alertAutoDismissSeconds: TimeInterval?
    private var stateBeforeDropZone: NotchState = .idle

    public init() {}

    public func expand(to tab: NotchTab? = nil) {
        cancelAlertDismissTask()
        if let tab = tab {
            selectedTab = tab
        }
        notchState = (selectedTab == .discord) ? .expandedDiscord : .expandedStandard
    }

    public func collapse() {
        isTextInputActive = false
        if let alert = compactAlert {
            notchState = .compactPill
            if let seconds = alertAutoDismissSeconds, seconds > 0 {
                scheduleAlertDismiss(after: seconds, for: alert.id)
            }
        } else {
            notchState = .idle
        }
    }

    public func selectTab(_ tab: NotchTab) {
        selectedTab = tab
        if notchState.isExpanded {
            notchState = (tab == .discord) ? .expandedDiscord : .expandedStandard
        }
    }

    public func showCompactAlert(_ alert: CompactAlert, autoDismissAfter seconds: TimeInterval? = 6.0) {
        cancelAlertDismissTask()
        compactAlert = alert
        if let seconds = seconds, seconds > 0 {
            alertAutoDismissSeconds = seconds
        } else {
            alertAutoDismissSeconds = nil
        }

        if !notchState.isExpanded && notchState != .dropZone {
            notchState = .compactPill
        }

        if let seconds = alertAutoDismissSeconds {
            scheduleAlertDismiss(after: seconds, for: alert.id)
        }
    }

    public func dismissCompactAlert() {
        cancelAlertDismissTask()
        alertAutoDismissSeconds = nil
        compactAlert = nil
        if notchState == .compactPill {
            notchState = .idle
        }
    }

    public func enterDropZone() {
        if notchState != .dropZone {
            stateBeforeDropZone = notchState
            notchState = .dropZone
        }
    }

    public func exitDropZone() {
        guard notchState == .dropZone else { return }
        if stateBeforeDropZone == .compactPill && compactAlert == nil {
            notchState = .idle
        } else {
            notchState = stateBeforeDropZone
        }
    }

    public func toggleExpanded() {
        if notchState.isExpanded {
            collapse()
        } else {
            expand()
        }
    }

    public func handleDroppedFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        onDroppedFileURLs?(urls)
    }

    private func scheduleAlertDismiss(after seconds: TimeInterval, for alertID: UUID) {
        cancelAlertDismissTask()
        alertDismissTask = Task { @MainActor [weak self] in
            let nanos = UInt64(seconds * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self = self else { return }
            if self.compactAlert?.id == alertID {
                self.dismissCompactAlert()
            }
        }
    }

    private func cancelAlertDismissTask() {
        alertDismissTask?.cancel()
        alertDismissTask = nil
    }
}
