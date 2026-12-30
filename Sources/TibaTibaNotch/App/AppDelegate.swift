import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public private(set) var container: DependencyContainer?

    private var statusItem: NSStatusItem?
    private var toggleMenuItem: NSMenuItem?
    private var cancellables: Set<AnyCancellable> = []

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Guard TEST_HOST launches so unit tests never open windows, bind ports, or install monitors.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }

        NSApp.setActivationPolicy(.accessory)

        if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let iconImage = NSImage(contentsOf: icnsURL) {
            NSApp.applicationIconImage = iconImage
        } else if let namedIcon = NSImage(named: "AppIcon") {
            NSApp.applicationIconImage = namedIcon
        }

        let container = DependencyContainer()
        self.container = container

        installMainMenu()
        installStatusItem(for: container)
        observeShortcutChanges(for: container)

        container.start()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        container?.openSettings()
        return true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        guard let container = container else { return }
        cancellables.removeAll()
        container.shutdown()
        if let statusItem = statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        self.container = nil
    }

    // MARK: - Status Bar

    public static func makeMenuBarIconImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 18), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else {
                return false
            }

            let bw: CGFloat = 22.0
            let bh: CGFloat = 10.6

            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)

            // Solid winged notch silhouette (macOS template uses alpha mask)
            let bodyPath = NotchMascotEngine.wingedNotchPath(width: bw, height: bh).cgPath
            ctx.addPath(bodyPath)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillPath()

            // Cut out signature winking face cleanly through the silhouette
            ctx.setBlendMode(.clear)

            let eyeY = -bh * 0.04
            let leftX = -bw * 0.115
            let rightX = bw * 0.145

            // Left eye '>' wink chevron
            let cw = bh * 0.115
            let ch = bh * 0.13
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(max(1.1, bh * 0.115))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: leftX - cw, y: eyeY - ch))
            ctx.addLine(to: CGPoint(x: leftX + cw, y: eyeY))
            ctx.addLine(to: CGPoint(x: leftX - cw, y: eyeY + ch))
            ctx.strokePath()

            // Right eye '●' dot
            let dotD = bh * 0.27
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: CGRect(x: rightX - dotD * 0.5, y: eyeY - dotD * 0.5, width: dotD, height: dotD))

            // Centered '◡' smile arc
            let smileR = bh * 0.16
            let smileCenter = CGPoint(x: bw * 0.005, y: bh * 0.25 - smileR * 0.65)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(max(1.05, bh * 0.105))
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.addArc(
                center: smileCenter,
                radius: smileR,
                startAngle: 26.0 * .pi / 180.0,
                endAngle: 154.0 * .pi / 180.0,
                clockwise: false
            )
            ctx.strokePath()

            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Tiba Tiba Notch"
        return image
    }

    private func installStatusItem(for container: DependencyContainer) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = item.button {
            button.image = Self.makeMenuBarIconImage()
            button.imagePosition = .imageOnly
            button.toolTip = "Tiba Tiba Notch"
        }

        let menu = NSMenu(title: "Tiba Tiba Notch")

        let toggleItem = NSMenuItem(
            title: "Toggle Notch",
            action: #selector(handleToggleNotch),
            keyEquivalent: ""
        )
        toggleItem.target = self
        applyShortcut(container.settingsStore.settings.globalHotkey, to: toggleItem)
        menu.addItem(toggleItem)
        self.toggleMenuItem = toggleItem

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        let restartItem = NSMenuItem(
            title: "Restart Local Hook Server",
            action: #selector(handleRestartHookServer),
            keyEquivalent: ""
        )
        restartItem.target = self
        menu.addItem(restartItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Tiba Tiba Notch",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item
    }

    private func observeShortcutChanges(for container: DependencyContainer) {
        container.settingsStore.$settings
            .map(\.globalHotkey)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] shortcut in
                guard let self = self else { return }
                if let item = self.toggleMenuItem {
                    self.applyShortcut(shortcut, to: item)
                }
            }
            .store(in: &cancellables)
    }

    private func applyShortcut(_ shortcut: HotkeyShortcut, to item: NSMenuItem) {
        item.title = "Toggle Notch"
        let equiv = Self.menuKeyEquivalent(for: shortcut)
        item.keyEquivalent = equiv.keyEquivalent
        item.keyEquivalentModifierMask = equiv.modifierMask
    }

    public static func menuKeyEquivalent(
        for shortcut: HotkeyShortcut
    ) -> (keyEquivalent: String, modifierMask: NSEvent.ModifierFlags) {
        var modifierMask: NSEvent.ModifierFlags = []
        if (shortcut.modifiers & UInt32(cmdKey)) != 0 { modifierMask.insert(.command) }
        if (shortcut.modifiers & UInt32(optionKey)) != 0 { modifierMask.insert(.option) }
        if (shortcut.modifiers & UInt32(controlKey)) != 0 { modifierMask.insert(.control) }
        if (shortcut.modifiers & UInt32(shiftKey)) != 0 { modifierMask.insert(.shift) }

        func fnKey(_ scalar: Int) -> String {
            UnicodeScalar(scalar).map(String.init) ?? ""
        }

        let keyMap: [Int: String] = [
            kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d",
            kVK_ANSI_E: "e", kVK_ANSI_F: "f", kVK_ANSI_G: "g", kVK_ANSI_H: "h",
            kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
            kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p",
            kVK_ANSI_Q: "q", kVK_ANSI_R: "r", kVK_ANSI_S: "s", kVK_ANSI_T: "t",
            kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
            kVK_ANSI_Y: "y", kVK_ANSI_Z: "z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_ANSI_Keypad0: "0", kVK_ANSI_Keypad1: "1", kVK_ANSI_Keypad2: "2",
            kVK_ANSI_Keypad3: "3", kVK_ANSI_Keypad4: "4", kVK_ANSI_Keypad5: "5",
            kVK_ANSI_Keypad6: "6", kVK_ANSI_Keypad7: "7", kVK_ANSI_Keypad8: "8",
            kVK_ANSI_Keypad9: "9",
            kVK_Space: " ",
            kVK_Return: "\r",
            kVK_Tab: "\t",
            kVK_Escape: "\u{1b}",
            kVK_Delete: "\u{08}",
            kVK_ForwardDelete: fnKey(NSDeleteFunctionKey),
            kVK_UpArrow: fnKey(NSUpArrowFunctionKey),
            kVK_DownArrow: fnKey(NSDownArrowFunctionKey),
            kVK_LeftArrow: fnKey(NSLeftArrowFunctionKey),
            kVK_RightArrow: fnKey(NSRightArrowFunctionKey),
            kVK_Home: fnKey(NSHomeFunctionKey),
            kVK_End: fnKey(NSEndFunctionKey),
            kVK_PageUp: fnKey(NSPageUpFunctionKey),
            kVK_PageDown: fnKey(NSPageDownFunctionKey),
            kVK_F1: fnKey(NSF1FunctionKey),
            kVK_F2: fnKey(NSF2FunctionKey),
            kVK_F3: fnKey(NSF3FunctionKey),
            kVK_F4: fnKey(NSF4FunctionKey),
            kVK_F5: fnKey(NSF5FunctionKey),
            kVK_F6: fnKey(NSF6FunctionKey),
            kVK_F7: fnKey(NSF7FunctionKey),
            kVK_F8: fnKey(NSF8FunctionKey),
            kVK_F9: fnKey(NSF9FunctionKey),
            kVK_F10: fnKey(NSF10FunctionKey),
            kVK_F11: fnKey(NSF11FunctionKey),
            kVK_F12: fnKey(NSF12FunctionKey),
            kVK_F13: fnKey(NSF13FunctionKey),
            kVK_F14: fnKey(NSF14FunctionKey),
            kVK_F15: fnKey(NSF15FunctionKey),
            kVK_F16: fnKey(NSF16FunctionKey),
            kVK_F17: fnKey(NSF17FunctionKey),
            kVK_F18: fnKey(NSF18FunctionKey),
            kVK_F19: fnKey(NSF19FunctionKey),
            kVK_F20: fnKey(NSF20FunctionKey),
            kVK_ANSI_Comma: ",",
            kVK_ANSI_Period: ".",
            kVK_ANSI_Slash: "/",
            kVK_ANSI_Minus: "-",
            kVK_ANSI_Equal: "=",
            kVK_ANSI_LeftBracket: "[",
            kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Semicolon: ";",
            kVK_ANSI_Quote: "'",
            kVK_ANSI_Grave: "`",
            kVK_ANSI_Backslash: "\\"
        ]

        if let mapped = keyMap[Int(shortcut.keyCode)] {
            return (mapped, modifierMask)
        }

        let stripped = shortcut.displayString
            .replacingOccurrences(of: "⌘", with: "")
            .replacingOccurrences(of: "⌥", with: "")
            .replacingOccurrences(of: "⌃", with: "")
            .replacingOccurrences(of: "⇧", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if stripped.caseInsensitiveCompare("space") == .orderedSame {
            return (" ", modifierMask)
        }
        if stripped.count == 1 {
            return (stripped.lowercased(), modifierMask)
        }
        return ("", modifierMask)
    }

    // MARK: - Minimal Main Menu (⌘, / ⌘Q / Edit Shortcuts)

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Tiba Tiba Notch")

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit Tiba Tiba Notch",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        appMenu.addItem(quitItem)

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu so TextFields inside Settings and the notch support ⌘Z/⌘X/⌘C/⌘V/⌘A natively.
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu so ⌘W closes Settings cleanly (returning to .accessory) and ⌘M minimizes.
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Menu Actions

    @objc private func handleToggleNotch() {
        container?.appState.toggleExpanded()
    }

    @objc private func handleOpenSettings() {
        container?.openSettings()
    }

    @objc private func handleRestartHookServer() {
        container?.agentQueueManager.restartServer()
    }

    @objc private func handleQuit() {
        NSApp.terminate(nil)
    }
}
