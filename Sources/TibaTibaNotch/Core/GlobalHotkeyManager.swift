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
    nonisolated static let signature: OSType = 0x5454_4E48 // 'TTNH'
    nonisolated static let hotKeyIdentifier: UInt32 = 1

    public var onTrigger: (() -> Void)?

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
        unregister()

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
            NSLog("[GlobalHotkeyManager] Failed to install Carbon event handler: %d", installStatus)
            return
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
            NSLog("[GlobalHotkeyManager] Failed to register hotkey (%@): %d", shortcut.displayString, registerStatus)
            if let handlerRef = handlerRef {
                RemoveEventHandler(handlerRef)
            }
            self.eventHandlerRef = nil
            return
        }

        self.hotKeyRef = newHotKeyRef
    }

    public func unregister() {
        if let hotKeyRef = hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef = eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    fileprivate func handleTriggered() {
        onTrigger?()
    }
}
