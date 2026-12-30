import Carbon.HIToolbox
import Foundation

public struct HotkeyShortcut: Codable, Sendable, Equatable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let displayString: String

    public static let modifierMask: UInt32 = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    public static let defaultShortcut = HotkeyShortcut(
        keyCode: 45,
        modifiers: UInt32(optionKey | shiftKey),
        displayString: "⌥⇧N"
    )

    public init(keyCode: UInt32, modifiers: UInt32, displayString: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayString = displayString
    }

    private static let modifierOnlyKeyCodes: Set<Int> = [
        kVK_Command,
        kVK_RightCommand,
        kVK_Shift,
        kVK_RightShift,
        kVK_Option,
        kVK_RightOption,
        kVK_Control,
        kVK_RightControl,
        kVK_CapsLock,
        kVK_Function
    ]

    private static let functionKeyCodes: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5,
        kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
        kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    private static let keyLabels: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
        kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
        kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
        kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
        kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_Space: "Space",
        kVK_Return: "↩",
        kVK_Tab: "⇥",
        kVK_Delete: "⌫",
        kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←",
        kVK_RightArrow: "→",
        kVK_UpArrow: "↑",
        kVK_DownArrow: "↓",
        kVK_Home: "↖",
        kVK_End: "↘",
        kVK_PageUp: "⇞",
        kVK_PageDown: "⇟",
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
        kVK_ANSI_Backslash: "\\",
        kVK_ANSI_Keypad0: "Num 0",
        kVK_ANSI_Keypad1: "Num 1",
        kVK_ANSI_Keypad2: "Num 2",
        kVK_ANSI_Keypad3: "Num 3",
        kVK_ANSI_Keypad4: "Num 4",
        kVK_ANSI_Keypad5: "Num 5",
        kVK_ANSI_Keypad6: "Num 6",
        kVK_ANSI_Keypad7: "Num 7",
        kVK_ANSI_Keypad8: "Num 8",
        kVK_ANSI_Keypad9: "Num 9",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    public static func isModifierOnlyKeyCode(_ keyCode: UInt32) -> Bool {
        modifierOnlyKeyCodes.contains(Int(keyCode))
    }

    public static func isFunctionKeyCode(_ keyCode: UInt32) -> Bool {
        functionKeyCodes.contains(Int(keyCode))
    }

    public static func keyLabel(for keyCode: UInt32) -> String? {
        keyLabels[Int(keyCode)]
    }

    public static func modifierDisplayString(for carbonModifiers: UInt32) -> String {
        var result = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { result += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { result += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { result += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { result += "⌘" }
        return result
    }

    public static func validate(keyCode: UInt32, carbonModifiers: UInt32) -> String? {
        let mods = carbonModifiers & modifierMask
        if isModifierOnlyKeyCode(keyCode) {
            return "Press a key along with your modifier keys."
        }
        guard let label = keyLabel(for: keyCode) else {
            return "That key can't be used as a global shortcut."
        }
        let hasPrimaryModifier = (mods & UInt32(cmdKey | optionKey | controlKey)) != 0
        if !isFunctionKeyCode(keyCode) && !hasPrimaryModifier {
            return "Include ⌘, ⌥, or ⌃ in your shortcut."
        }
        if mods == UInt32(cmdKey) {
            let reserved: Set<Int> = [kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_Tab]
            if reserved.contains(Int(keyCode)) {
                return "⌘\(label) is reserved by macOS."
            }
        }
        return nil
    }

    public static func make(keyCode: UInt32, carbonModifiers: UInt32) -> HotkeyShortcut? {
        let mods = carbonModifiers & modifierMask
        guard validate(keyCode: keyCode, carbonModifiers: mods) == nil,
              let label = keyLabel(for: keyCode) else {
            return nil
        }
        return HotkeyShortcut(
            keyCode: keyCode,
            modifiers: mods,
            displayString: modifierDisplayString(for: mods) + label
        )
    }
}

public struct MascotAppearance: Codable, Sendable, Equatable {
    public var bodyTopHex: String
    public var bodyBottomHex: String
    public var rimHex: String
    public var glowHex: String
    public var leftEyeHex: String
    public var rightEyeHex: String
    public var winkEyeHex: String
    public var mouthHex: String
    public var sparkHex: String
    public var dizzyAccentHex: String
    public var pendingBadgeHex: String
    public var useMediaAccentWhenPlaying: Bool

    public static let `default` = MascotAppearance()

    public init(
        bodyTopHex: String = "#2A2E38",
        bodyBottomHex: String = "#15171D",
        rimHex: String = "#0A84FF",
        glowHex: String = "#0A84FF",
        leftEyeHex: String = "#0A84FF",
        rightEyeHex: String = "#0A84FF",
        winkEyeHex: String = "#FFFFFF",
        mouthHex: String = "#FFFFFF",
        sparkHex: String = "#FFB81C",
        dizzyAccentHex: String = "#F472B6",
        pendingBadgeHex: String = "#FFB81C",
        useMediaAccentWhenPlaying: Bool = true
    ) {
        self.bodyTopHex = bodyTopHex
        self.bodyBottomHex = bodyBottomHex
        self.rimHex = rimHex
        self.glowHex = glowHex
        self.leftEyeHex = leftEyeHex
        self.rightEyeHex = rightEyeHex
        self.winkEyeHex = winkEyeHex
        self.mouthHex = mouthHex
        self.sparkHex = sparkHex
        self.dizzyAccentHex = dizzyAccentHex
        self.pendingBadgeHex = pendingBadgeHex
        self.useMediaAccentWhenPlaying = useMediaAccentWhenPlaying
    }

    private enum CodingKeys: String, CodingKey {
        case bodyTopHex
        case bodyBottomHex
        case rimHex
        case glowHex
        case leftEyeHex
        case rightEyeHex
        case winkEyeHex
        case mouthHex
        case sparkHex
        case dizzyAccentHex
        case pendingBadgeHex
        case useMediaAccentWhenPlaying
    }

    public init(from decoder: Decoder) throws {
        let defaults = MascotAppearance.default
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let rawBodyTop = try container.decodeIfPresent(String.self, forKey: .bodyTopHex) ?? defaults.bodyTopHex
        let rawBodyBottom = try container.decodeIfPresent(String.self, forKey: .bodyBottomHex) ?? defaults.bodyBottomHex
        let rawRim = try container.decodeIfPresent(String.self, forKey: .rimHex) ?? defaults.rimHex
        let rawGlow = try container.decodeIfPresent(String.self, forKey: .glowHex) ?? defaults.glowHex
        let rawLeftEye = try container.decodeIfPresent(String.self, forKey: .leftEyeHex) ?? defaults.leftEyeHex
        let rawRightEye = try container.decodeIfPresent(String.self, forKey: .rightEyeHex) ?? defaults.rightEyeHex
        let rawWinkEye = try container.decodeIfPresent(String.self, forKey: .winkEyeHex) ?? defaults.winkEyeHex
        let rawMouth = try container.decodeIfPresent(String.self, forKey: .mouthHex) ?? defaults.mouthHex
        let rawSpark = try container.decodeIfPresent(String.self, forKey: .sparkHex) ?? defaults.sparkHex
        let rawDizzyAccent = try container.decodeIfPresent(String.self, forKey: .dizzyAccentHex) ?? defaults.dizzyAccentHex
        let rawPendingBadge = try container.decodeIfPresent(String.self, forKey: .pendingBadgeHex) ?? defaults.pendingBadgeHex

        self.bodyTopHex = Self.normalizedHex(rawBodyTop, fallback: defaults.bodyTopHex)
        self.bodyBottomHex = Self.normalizedHex(rawBodyBottom, fallback: defaults.bodyBottomHex)
        self.rimHex = Self.normalizedHex(rawRim, fallback: defaults.rimHex)
        self.glowHex = Self.normalizedHex(rawGlow, fallback: defaults.glowHex)
        self.leftEyeHex = Self.normalizedHex(rawLeftEye, fallback: defaults.leftEyeHex)
        self.rightEyeHex = Self.normalizedHex(rawRightEye, fallback: defaults.rightEyeHex)
        self.winkEyeHex = Self.normalizedHex(rawWinkEye, fallback: defaults.winkEyeHex)
        self.mouthHex = Self.normalizedHex(rawMouth, fallback: defaults.mouthHex)
        self.sparkHex = Self.normalizedHex(rawSpark, fallback: defaults.sparkHex)
        self.dizzyAccentHex = Self.normalizedHex(rawDizzyAccent, fallback: defaults.dizzyAccentHex)
        self.pendingBadgeHex = Self.normalizedHex(rawPendingBadge, fallback: defaults.pendingBadgeHex)
        self.useMediaAccentWhenPlaying = try container.decodeIfPresent(Bool.self, forKey: .useMediaAccentWhenPlaying) ?? defaults.useMediaAccentWhenPlaying
    }

    private static func cleanedHexDigits(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.uppercased()
        guard cleaned.count == 3 || cleaned.count == 6 else { return nil }
        for scalar in cleaned.unicodeScalars {
            let isDigit = scalar.value >= 0x30 && scalar.value <= 0x39
            let isUpperHex = scalar.value >= 0x41 && scalar.value <= 0x46
            if !isDigit && !isUpperHex {
                return nil
            }
        }
        return cleaned
    }

    public static func isValidHex(_ raw: String) -> Bool {
        cleanedHexDigits(raw) != nil
    }

    public static func normalizedHex(_ raw: String, fallback: String) -> String {
        guard let cleaned = cleanedHexDigits(raw) else {
            return fallback
        }
        if cleaned.count == 3 {
            var expanded = ""
            expanded.reserveCapacity(6)
            for ch in cleaned {
                expanded.append(ch)
                expanded.append(ch)
            }
            return "#\(expanded)"
        }
        return "#\(cleaned)"
    }

    public func matchesColors(of other: MascotAppearance) -> Bool {
        let d = MascotAppearance.default
        return Self.normalizedHex(bodyTopHex, fallback: d.bodyTopHex) == Self.normalizedHex(other.bodyTopHex, fallback: d.bodyTopHex)
            && Self.normalizedHex(bodyBottomHex, fallback: d.bodyBottomHex) == Self.normalizedHex(other.bodyBottomHex, fallback: d.bodyBottomHex)
            && Self.normalizedHex(rimHex, fallback: d.rimHex) == Self.normalizedHex(other.rimHex, fallback: d.rimHex)
            && Self.normalizedHex(glowHex, fallback: d.glowHex) == Self.normalizedHex(other.glowHex, fallback: d.glowHex)
            && Self.normalizedHex(leftEyeHex, fallback: d.leftEyeHex) == Self.normalizedHex(other.leftEyeHex, fallback: d.leftEyeHex)
            && Self.normalizedHex(rightEyeHex, fallback: d.rightEyeHex) == Self.normalizedHex(other.rightEyeHex, fallback: d.rightEyeHex)
            && Self.normalizedHex(winkEyeHex, fallback: d.winkEyeHex) == Self.normalizedHex(other.winkEyeHex, fallback: d.winkEyeHex)
            && Self.normalizedHex(mouthHex, fallback: d.mouthHex) == Self.normalizedHex(other.mouthHex, fallback: d.mouthHex)
            && Self.normalizedHex(sparkHex, fallback: d.sparkHex) == Self.normalizedHex(other.sparkHex, fallback: d.sparkHex)
            && Self.normalizedHex(dizzyAccentHex, fallback: d.dizzyAccentHex) == Self.normalizedHex(other.dizzyAccentHex, fallback: d.dizzyAccentHex)
            && Self.normalizedHex(pendingBadgeHex, fallback: d.pendingBadgeHex) == Self.normalizedHex(other.pendingBadgeHex, fallback: d.pendingBadgeHex)
    }

    public func applyingColors(from presetAppearance: MascotAppearance) -> MascotAppearance {
        var copy = presetAppearance
        copy.useMediaAccentWhenPlaying = self.useMediaAccentWhenPlaying
        return copy
    }

    public static func randomized(preservingMediaSync useMediaAccentWhenPlaying: Bool) -> MascotAppearance {
        let baseHue = Double.random(in: 0..<1)
        let bodyTop = hsbToHex(
            h: baseHue,
            s: Double.random(in: 0.25...0.45),
            b: Double.random(in: 0.14...0.22)
        )
        let bodyBottom = hsbToHex(
            h: baseHue,
            s: Double.random(in: 0.25...0.45),
            b: Double.random(in: 0.06...0.11)
        )

        let primaryHex = hsbToHex(
            h: baseHue,
            s: Double.random(in: 0.68...0.95),
            b: Double.random(in: 0.88...1.0)
        )

        let isHeterochromia = Double.random(in: 0..<1) < 0.35
        let secondaryOffset = Bool.random() ? Double.random(in: 0.08...0.18) : Double.random(in: 0.38...0.58)
        let secondaryHue = (baseHue + secondaryOffset).truncatingRemainder(dividingBy: 1.0)
        let rightEyeHex = isHeterochromia
            ? hsbToHex(h: secondaryHue, s: Double.random(in: 0.68...0.95), b: Double.random(in: 0.88...1.0))
            : primaryHex

        let lightWink = Bool.random()
            ? "#FFFFFF"
            : hsbToHex(h: baseHue, s: Double.random(in: 0.06...0.18), b: 1.0)
        let lightMouth = Bool.random()
            ? "#FFFFFF"
            : hsbToHex(h: baseHue, s: Double.random(in: 0.05...0.14), b: 0.98)

        let sparkHue = Double.random(in: 0.08...0.16)
        let sparkHex = hsbToHex(h: sparkHue, s: Double.random(in: 0.78...0.96), b: 1.0)

        let dizzyHue = (baseHue + Double.random(in: 0.42...0.62)).truncatingRemainder(dividingBy: 1.0)
        let dizzyHex = hsbToHex(h: dizzyHue, s: Double.random(in: 0.65...0.90), b: Double.random(in: 0.90...1.0))

        let pendingHue = Double.random(in: 0.09...0.14)
        let pendingHex = hsbToHex(h: pendingHue, s: Double.random(in: 0.80...0.95), b: 1.0)

        return MascotAppearance(
            bodyTopHex: bodyTop,
            bodyBottomHex: bodyBottom,
            rimHex: primaryHex,
            glowHex: primaryHex,
            leftEyeHex: primaryHex,
            rightEyeHex: rightEyeHex,
            winkEyeHex: lightWink,
            mouthHex: lightMouth,
            sparkHex: sparkHex,
            dizzyAccentHex: dizzyHex,
            pendingBadgeHex: pendingHex,
            useMediaAccentWhenPlaying: useMediaAccentWhenPlaying
        )
    }

    private static func hsbToHex(h: Double, s: Double, b: Double) -> String {
        let clampedH = (h.truncatingRemainder(dividingBy: 1.0) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let clampedS = max(0, min(1, s))
        let clampedB = max(0, min(1, b))

        let sector = clampedH * 6.0
        let i = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = clampedB * (1.0 - clampedS)
        let q = clampedB * (1.0 - f * clampedS)
        let t = clampedB * (1.0 - (1.0 - f) * clampedS)

        let (r, g, bl): (Double, Double, Double)
        switch i {
        case 0: (r, g, bl) = (clampedB, t, p)
        case 1: (r, g, bl) = (q, clampedB, p)
        case 2: (r, g, bl) = (p, clampedB, t)
        case 3: (r, g, bl) = (p, q, clampedB)
        case 4: (r, g, bl) = (t, p, clampedB)
        default: (r, g, bl) = (clampedB, p, q)
        }

        let ri = Int((max(0, min(1, r)) * 255).rounded())
        let gi = Int((max(0, min(1, g)) * 255).rounded())
        let bi = Int((max(0, min(1, bl)) * 255).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}

public enum MascotColorPreset: String, CaseIterable, Identifiable, Sendable {
    case tibaClassic
    case cyberNeon
    case emeraldMint
    case sakuraNight
    case solarAmber
    case violetPulse
    case crimsonRuby
    case arcticFrost
    case matchaZen
    case stealthMono

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tibaClassic: return "Tiba Classic"
        case .cyberNeon: return "Cyber Neon"
        case .emeraldMint: return "Emerald Mint"
        case .sakuraNight: return "Sakura Night"
        case .solarAmber: return "Solar Amber"
        case .violetPulse: return "Violet Pulse"
        case .crimsonRuby: return "Crimson Ruby"
        case .arcticFrost: return "Arctic Frost"
        case .matchaZen: return "Matcha Zen"
        case .stealthMono: return "Stealth Mono"
        }
    }

    public var appearance: MascotAppearance {
        switch self {
        case .tibaClassic:
            return .default
        case .cyberNeon:
            return MascotAppearance(
                bodyTopHex: "#191B2E",
                bodyBottomHex: "#0B0C16",
                rimHex: "#00E5FF",
                glowHex: "#00E5FF",
                leftEyeHex: "#00E5FF",
                rightEyeHex: "#FF2E93",
                winkEyeHex: "#FFF176",
                mouthHex: "#E2F1FF",
                sparkHex: "#FFEA00",
                dizzyAccentHex: "#FF2E93",
                pendingBadgeHex: "#00E5FF"
            )
        case .emeraldMint:
            return MascotAppearance(
                bodyTopHex: "#172A26",
                bodyBottomHex: "#0B1513",
                rimHex: "#2DD4BF",
                glowHex: "#2DD4BF",
                leftEyeHex: "#34D399",
                rightEyeHex: "#34D399",
                winkEyeHex: "#ECFDF5",
                mouthHex: "#ECFDF5",
                sparkHex: "#FDE047",
                dizzyAccentHex: "#A78BFA",
                pendingBadgeHex: "#F59E0B"
            )
        case .sakuraNight:
            return MascotAppearance(
                bodyTopHex: "#2F1D2C",
                bodyBottomHex: "#170E16",
                rimHex: "#F472B6",
                glowHex: "#F472B6",
                leftEyeHex: "#F9A8D4",
                rightEyeHex: "#F9A8D4",
                winkEyeHex: "#FFFFFF",
                mouthHex: "#FFF1F2",
                sparkHex: "#FBBF24",
                dizzyAccentHex: "#C084FC",
                pendingBadgeHex: "#FBBF24"
            )
        case .solarAmber:
            return MascotAppearance(
                bodyTopHex: "#2D2315",
                bodyBottomHex: "#16110A",
                rimHex: "#F59E0B",
                glowHex: "#F59E0B",
                leftEyeHex: "#FBBF24",
                rightEyeHex: "#FBBF24",
                winkEyeHex: "#FFFBEB",
                mouthHex: "#FFFBEB",
                sparkHex: "#FF6B00",
                dizzyAccentHex: "#FB7185",
                pendingBadgeHex: "#F59E0B"
            )
        case .violetPulse:
            return MascotAppearance(
                bodyTopHex: "#241B36",
                bodyBottomHex: "#110C1B",
                rimHex: "#A855F7",
                glowHex: "#A855F7",
                leftEyeHex: "#C084FC",
                rightEyeHex: "#C084FC",
                winkEyeHex: "#F5F3FF",
                mouthHex: "#F5F3FF",
                sparkHex: "#38BDF8",
                dizzyAccentHex: "#F472B6",
                pendingBadgeHex: "#FBBF24"
            )
        case .crimsonRuby:
            return MascotAppearance(
                bodyTopHex: "#30181D",
                bodyBottomHex: "#170B0E",
                rimHex: "#FF453A",
                glowHex: "#FF453A",
                leftEyeHex: "#FB7185",
                rightEyeHex: "#FB7185",
                winkEyeHex: "#FFFFFF",
                mouthHex: "#FFE4E6",
                sparkHex: "#FBBF24",
                dizzyAccentHex: "#F472B6",
                pendingBadgeHex: "#FFB81C"
            )
        case .arcticFrost:
            return MascotAppearance(
                bodyTopHex: "#E5EAF2",
                bodyBottomHex: "#BAC4D4",
                rimHex: "#FFFFFF",
                glowHex: "#60A5FA",
                leftEyeHex: "#141821",
                rightEyeHex: "#141821",
                winkEyeHex: "#0A84FF",
                mouthHex: "#141821",
                sparkHex: "#F59E0B",
                dizzyAccentHex: "#EC4899",
                pendingBadgeHex: "#F59E0B"
            )
        case .matchaZen:
            return MascotAppearance(
                bodyTopHex: "#232C1E",
                bodyBottomHex: "#11160E",
                rimHex: "#84CC16",
                glowHex: "#84CC16",
                leftEyeHex: "#A3E635",
                rightEyeHex: "#A3E635",
                winkEyeHex: "#F7FEE7",
                mouthHex: "#F7FEE7",
                sparkHex: "#FACC15",
                dizzyAccentHex: "#FB7185",
                pendingBadgeHex: "#FACC15"
            )
        case .stealthMono:
            return MascotAppearance(
                bodyTopHex: "#202226",
                bodyBottomHex: "#0E0F12",
                rimHex: "#E5E7EB",
                glowHex: "#9CA3AF",
                leftEyeHex: "#F3F4F6",
                rightEyeHex: "#F3F4F6",
                winkEyeHex: "#FFFFFF",
                mouthHex: "#D1D5DB",
                sparkHex: "#FFFFFF",
                dizzyAccentHex: "#D1D5DB",
                pendingBadgeHex: "#F3F4F6"
            )
        }
    }

    public static func matching(_ appearance: MascotAppearance) -> MascotColorPreset? {
        allCases.first { appearance.matchesColors(of: $0.appearance) }
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    // General
    public var launchAtLogin: Bool
    public var displayPreference: DisplayPreference
    public var hoverDelayMs: Int
    public var fullscreenBehavior: FullscreenBehavior
    public var globalHotkey: HotkeyShortcut
    public var showIdleMascot: Bool
    public var mascotAppearance: MascotAppearance

    // AI Agents
    public var hookServerPort: Int
    public var hookBearerToken: String
    public var enabledAgents: [AgentKind: Bool]

    // Media
    public var mediaPriority: [MediaSource]
    public var autoHideMediaWhenPaused: Bool

    // Discord
    public var discordNotificationLevel: DiscordNotificationLevel
    public var discordIdleSuspendMinutes: Int
    public var discordWebZoom: Double
    public var discordRouteVoiceToDesktop: Bool
    public var discordClientId: String
    public var discordClientSecret: String
    public var discordRedirectURI: String
    public var discordAccessToken: String
    public var discordRefreshToken: String

    // Converter
    public var converterOutputLocation: ConverterOutputLocation
    public var defaultQualityPreset: QualityPreset
    public var customBinaryPaths: [String: String]

    // About
    public var appcastURL: String
    public var autoCheckUpdates: Bool

    public static let `default` = AppSettings()

    public init(
        launchAtLogin: Bool = false,
        displayPreference: DisplayPreference = .builtIn,
        hoverDelayMs: Int = 220,
        fullscreenBehavior: FullscreenBehavior = .compactOnly,
        globalHotkey: HotkeyShortcut = .defaultShortcut,
        showIdleMascot: Bool = true,
        mascotAppearance: MascotAppearance = .default,
        hookServerPort: Int = 7842,
        hookBearerToken: String = "",
        enabledAgents: [AgentKind: Bool] = AppSettings.defaultEnabledAgents,
        mediaPriority: [MediaSource] = [.appleMusic, .spotify, .youtubeMusic],
        autoHideMediaWhenPaused: Bool = true,
        discordNotificationLevel: DiscordNotificationLevel = .off,
        discordIdleSuspendMinutes: Int = 10,
        discordWebZoom: Double = 0.75,
        discordRouteVoiceToDesktop: Bool = true,
        discordClientId: String = "",
        discordClientSecret: String = "",
        discordRedirectURI: String = "http://127.0.0.1",
        discordAccessToken: String = "",
        discordRefreshToken: String = "",
        converterOutputLocation: ConverterOutputLocation = .custom("~/Downloads/TibaTibaNotch"),
        defaultQualityPreset: QualityPreset = .balanced,
        customBinaryPaths: [String: String] = AppSettings.defaultCustomBinaryPaths,
        appcastURL: String = "https://tibatibangoding.dev/tibatibanotch/appcast.xml",
        autoCheckUpdates: Bool = true
    ) {
        self.launchAtLogin = launchAtLogin
        self.displayPreference = displayPreference
        self.hoverDelayMs = hoverDelayMs
        self.fullscreenBehavior = fullscreenBehavior
        self.globalHotkey = globalHotkey
        self.showIdleMascot = showIdleMascot
        self.mascotAppearance = mascotAppearance
        self.hookServerPort = hookServerPort
        self.hookBearerToken = hookBearerToken
        self.enabledAgents = enabledAgents
        self.mediaPriority = mediaPriority
        self.autoHideMediaWhenPaused = autoHideMediaWhenPaused
        self.discordNotificationLevel = discordNotificationLevel
        self.discordIdleSuspendMinutes = discordIdleSuspendMinutes
        self.discordWebZoom = discordWebZoom
        self.discordRouteVoiceToDesktop = discordRouteVoiceToDesktop
        self.discordClientId = discordClientId
        self.discordClientSecret = discordClientSecret
        self.discordRedirectURI = discordRedirectURI
        self.discordAccessToken = discordAccessToken
        self.discordRefreshToken = discordRefreshToken
        self.converterOutputLocation = converterOutputLocation
        self.defaultQualityPreset = defaultQualityPreset
        self.customBinaryPaths = customBinaryPaths
        self.appcastURL = appcastURL
        self.autoCheckUpdates = autoCheckUpdates
    }

    private enum CodingKeys: String, CodingKey {
        case launchAtLogin
        case displayPreference
        case hoverDelayMs
        case fullscreenBehavior
        case globalHotkey
        case showIdleMascot
        case mascotAppearance
        case hookServerPort
        case hookBearerToken
        case enabledAgents
        case mediaPriority
        case autoHideMediaWhenPaused
        case discordNotificationLevel
        case discordIdleSuspendMinutes
        case discordWebZoom
        case discordRouteVoiceToDesktop
        case discordClientId
        case discordClientSecret
        case discordRedirectURI
        case discordAccessToken
        case discordRefreshToken
        case converterOutputLocation
        case defaultQualityPreset
        case customBinaryPaths
        case appcastURL
        case autoCheckUpdates
    }

    public init(from decoder: Decoder) throws {
        let defaults = AppSettings.default
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        self.displayPreference = try container.decodeIfPresent(DisplayPreference.self, forKey: .displayPreference) ?? defaults.displayPreference
        self.hoverDelayMs = try container.decodeIfPresent(Int.self, forKey: .hoverDelayMs) ?? defaults.hoverDelayMs
        self.fullscreenBehavior = try container.decodeIfPresent(FullscreenBehavior.self, forKey: .fullscreenBehavior) ?? defaults.fullscreenBehavior
        self.globalHotkey = try container.decodeIfPresent(HotkeyShortcut.self, forKey: .globalHotkey) ?? defaults.globalHotkey
        self.showIdleMascot = try container.decodeIfPresent(Bool.self, forKey: .showIdleMascot) ?? defaults.showIdleMascot
        self.mascotAppearance = try container.decodeIfPresent(MascotAppearance.self, forKey: .mascotAppearance) ?? defaults.mascotAppearance
        self.hookServerPort = try container.decodeIfPresent(Int.self, forKey: .hookServerPort) ?? defaults.hookServerPort
        self.hookBearerToken = try container.decodeIfPresent(String.self, forKey: .hookBearerToken) ?? defaults.hookBearerToken
        self.enabledAgents = try container.decodeIfPresent([AgentKind: Bool].self, forKey: .enabledAgents) ?? defaults.enabledAgents
        self.mediaPriority = try container.decodeIfPresent([MediaSource].self, forKey: .mediaPriority) ?? defaults.mediaPriority
        self.autoHideMediaWhenPaused = try container.decodeIfPresent(Bool.self, forKey: .autoHideMediaWhenPaused) ?? defaults.autoHideMediaWhenPaused
        self.discordNotificationLevel = try container.decodeIfPresent(DiscordNotificationLevel.self, forKey: .discordNotificationLevel) ?? defaults.discordNotificationLevel
        self.discordIdleSuspendMinutes = try container.decodeIfPresent(Int.self, forKey: .discordIdleSuspendMinutes) ?? defaults.discordIdleSuspendMinutes
        self.discordWebZoom = try container.decodeIfPresent(Double.self, forKey: .discordWebZoom) ?? defaults.discordWebZoom
        self.discordRouteVoiceToDesktop = try container.decodeIfPresent(Bool.self, forKey: .discordRouteVoiceToDesktop) ?? defaults.discordRouteVoiceToDesktop
        self.discordClientId = try container.decodeIfPresent(String.self, forKey: .discordClientId) ?? defaults.discordClientId
        self.discordClientSecret = try container.decodeIfPresent(String.self, forKey: .discordClientSecret) ?? defaults.discordClientSecret
        self.discordRedirectURI = try container.decodeIfPresent(String.self, forKey: .discordRedirectURI) ?? defaults.discordRedirectURI
        self.discordAccessToken = try container.decodeIfPresent(String.self, forKey: .discordAccessToken) ?? defaults.discordAccessToken
        self.discordRefreshToken = try container.decodeIfPresent(String.self, forKey: .discordRefreshToken) ?? defaults.discordRefreshToken
        self.converterOutputLocation = try container.decodeIfPresent(ConverterOutputLocation.self, forKey: .converterOutputLocation) ?? defaults.converterOutputLocation
        self.defaultQualityPreset = try container.decodeIfPresent(QualityPreset.self, forKey: .defaultQualityPreset) ?? defaults.defaultQualityPreset
        self.customBinaryPaths = try container.decodeIfPresent([String: String].self, forKey: .customBinaryPaths) ?? defaults.customBinaryPaths
        self.appcastURL = try container.decodeIfPresent(String.self, forKey: .appcastURL) ?? defaults.appcastURL
        self.autoCheckUpdates = try container.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? defaults.autoCheckUpdates
    }

    public static var defaultEnabledAgents: [AgentKind: Bool] {
        var map: [AgentKind: Bool] = [:]
        for agent in AgentKind.allCases {
            map[agent] = true
        }
        return map
    }

    public static let defaultCustomBinaryPaths: [String: String] = [
        "ffmpeg": "",
        "pandoc": "",
        "7zz": "",
        "magick": ""
    ]
}
