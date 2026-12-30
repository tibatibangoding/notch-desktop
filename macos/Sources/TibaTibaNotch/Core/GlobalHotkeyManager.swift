import Carbon.HIToolbox
import Foundation

private let globalHotkeyEventHandler: EventHandlerUPP = { _, event, userData in
    guard let event = event, let userData = userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr,
          hotKeyID.signature == GlobalHotkeyManager.signature,
          hotKeyID.id == GlobalHotkeyManager.hotKeyIdentifier else {
        return OSStatus(eventNotHandledErr)
    }

    let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor [weak manager] in
        manager?.handleTriggered()
    }
    return noErr
}

@MainActor
public final class GlobalHotkeyManager {
    public static let recordingStateDidChangeNotification = Notification.Name(
        "TibaTibaNotch.GlobalHotkeyRecordingStateDidChange"
    )

    nonisolated static let signature: OSType = 0x5454_4E48 // 'TTNH'
    nonisolated static let hotKeyIdentifier: UInt32 = 1

    public var onTrigger: (() -> Void)?
    public private(set) var lastRegistrationError: String?
    public private(set) var registeredShortcut: HotkeyShortcut?
    public private(set) var isRecordingPaused: Bool = false

    private var pausedShortcut: HotkeyShortcut?
    private nonisolated(unsafe) var hotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?

    public init() {}

    deinit {
        if let hotKeyRef = hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        if let eventHandlerRef = eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    public func register(shortcut: HotkeyShortcut) {
        if isRecordingPaused {
            pausedShortcut = shortcut
            lastRegistrationError = nil
            return
        }

        let previous = registeredShortcut
        unregister()
        lastRegistrationError = nil

        if installAndRegister(shortcut: shortcut) {
            registeredShortcut = shortcut
            return
        }

        let failureReason = lastRegistrationError
        if let previous = previous, previous != shortcut {
            if installAndRegister(shortcut: previous) {
                registeredShortcut = previous
            }
            lastRegistrationError = failureReason
        }
    }

    public func pauseForRecording() {
        guard !isRecordingPaused else { return }
        pausedShortcut = registeredShortcut
        isRecordingPaused = true
        unregisterHandles()
        registeredShortcut = nil
    }

    public func resumeAfterRecording() {
        guard isRecordingPaused else { return }
        isRecordingPaused = false
        let shortcutToRestore = pausedShortcut
        pausedShortcut = nil
        if let shortcut = shortcutToRestore {
            register(shortcut: shortcut)
        }
    }

    public func unregister() {
        unregisterHandles()
        registeredShortcut = nil
        pausedShortcut = nil
        isRecordingPaused = false
    }

    private func unregisterHandles() {
        if let hotKeyRef = hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef = eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func installAndRegister(shortcut: HotkeyShortcut) -> Bool {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            globalHotkeyEventHandler,
            1,
            &eventSpec,
            selfPtr,
            &handlerRef
        )

        guard installStatus == noErr else {
            let message = "Failed to install Carbon event handler (status \(installStatus))."
            lastRegistrationError = message
            NSLog("[GlobalHotkeyManager] %@", message)
            return false
        }
        self.eventHandlerRef = handlerRef

        let hotKeyID = EventHotKeyID(
            signature: Self.signature,
            id: Self.hotKeyIdentifier
        )

        var newHotKeyRef: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newHotKeyRef
        )

        guard registerStatus == noErr else {
            let message = "Failed to register hotkey \(shortcut.displayString) (status \(registerStatus))."
            lastRegistrationError = message
            NSLog("[GlobalHotkeyManager] %@", message)
            if let handlerRef = handlerRef {
                RemoveEventHandler(handlerRef)
            }
            self.eventHandlerRef = nil
            return false
        }

        self.hotKeyRef = newHotKeyRef
        return true
    }

    fileprivate func handleTriggered() {
        onTrigger?()
    }
}
