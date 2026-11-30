import Foundation

/// How a screenshot shortcut should invoke the macOS screenshot tool.
///
/// macOS exposes three direct keyboard gestures: full screen (`⇧⌘3`),
/// selected area (`⇧⌘4`), and window (`⇧⌘4` followed by Space). The raw
/// values are persisted in user defaults, so keep them stable.
public enum ScreenshotMode: String, CaseIterable, Identifiable, Sendable {
    case fullScreen
    case window
    case selection

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fullScreen: "全屏截图"
        case .window: "窗口截图"
        case .selection: "区域截图"
        }
    }

    public var detail: String {
        switch self {
        case .fullScreen: "⇧⌘3 · 立即截取所有屏幕"
        case .window: "⇧⌘4 后按空格 · 点击要截取的窗口"
        case .selection: "⇧⌘4 · 拖动选择要截取的区域"
        }
    }
}

/// System actions produced by the TNT go keyboard's Android-oriented shortcut
/// legends. Standard keys are forwarded separately so the composite keyboard
/// can be seized without changing ordinary typing.
public enum TNTGoKeyboardAction: Equatable, Sendable {
    case back
    case spotlight
    case applicationSwitcher
    case dictation
    case dictationRelease
    case screenshot
    case brightnessUp
    case brightnessDown
    case volumeUp
    case volumeDown
    case mute
    case playPause
    case nextTrack
    case previousTrack
}

public enum TNTGoKeyboardOutput: Equatable, Sendable {
    case key(keyCode: UInt16, isDown: Bool, modifiers: UInt8)
    case action(TNTGoKeyboardAction)
}

/// Translates the boot-keyboard and Consumer Control reports from TNT go.
///
/// The Fn lamp selects between standard F-key usages and dedicated shortcut
/// usages. Supported Fn combinations map to key-cap actions, while standard
/// F7–F9 and F12 usages stay ordinary keys. The keyboard does not report whether Fn is
/// held, so usages shared by a lone key and an Fn combination cannot be told apart.
public struct TNTGoKeyboardTranslator {
    public static let bootReportID: UInt32 = 1
    public static let consumerReportID: UInt32 = 9
    private static let dictationUsage: UInt8 = 0xAC

    private var modifiers: UInt8 = 0
    private var keys: Set<UInt8> = []
    private var suppressedKeys: Set<UInt8> = []

    public init() {}

    public mutating func process(modifiers newModifiers: UInt8, keys newKeyList: [UInt8]) -> [TNTGoKeyboardOutput] {
        let newKeys = Set(newKeyList.filter { $0 != 0 && $0 < 0xE0 })
        let removedKeys = keys.subtracting(newKeys).sorted()
        let addedKeys = newKeys.subtracting(keys).sorted()
        var output: [TNTGoKeyboardOutput] = []

        for usage in removedKeys {
            if usage == Self.dictationUsage {
                output.append(.action(.dictationRelease))
            }
            if !suppressedKeys.contains(usage), let keyCode = Self.macKeyCode(forUsage: usage) {
                output.append(.key(keyCode: keyCode, isDown: false, modifiers: newModifiers))
            }
        }
        suppressedKeys.formIntersection(newKeys)

        let changedModifiers = modifiers ^ newModifiers
        for bit in 0..<8 where (changedModifiers & (1 << bit)) != 0 {
            output.append(.key(
                keyCode: Self.modifierKeyCodes[bit],
                isDown: (newModifiers & (1 << bit)) != 0,
                modifiers: newModifiers
            ))
        }

        for usage in addedKeys {
            if let action = Self.action(forKeyboardUsage: usage) {
                suppressedKeys.insert(usage)
                output.append(.action(action))
            } else if let keyCode = Self.macKeyCode(forUsage: usage) {
                output.append(.key(keyCode: keyCode, isDown: true, modifiers: newModifiers))
            }
        }

        modifiers = newModifiers
        keys = newKeys
        return output
    }

    public mutating func processConsumerUsage(_ usage: UInt16) -> [TNTGoKeyboardOutput] {
        guard let action = Self.action(forConsumerUsage: usage) else { return [] }
        return [.action(action)]
    }

    /// Releases every key that was actually forwarded. Suppressed shortcut keys
    /// are omitted because their physical key-down never reached macOS. The
    /// voice key still reports its release so hold-to-talk cannot get stuck.
    public mutating func reset() -> [TNTGoKeyboardOutput] {
        var output: [TNTGoKeyboardOutput] = []
        if suppressedKeys.contains(Self.dictationUsage) {
            output.append(.action(.dictationRelease))
        }
        for usage in keys.subtracting(suppressedKeys).sorted() {
            if let keyCode = Self.macKeyCode(forUsage: usage) {
                output.append(.key(keyCode: keyCode, isDown: false, modifiers: modifiers))
            }
        }
        for bit in 0..<8 where (modifiers & (1 << bit)) != 0 {
            output.append(.key(keyCode: Self.modifierKeyCodes[bit], isDown: false, modifiers: 0))
        }
        modifiers = 0
        keys = []
        suppressedKeys = []
        return output
    }

    private static func action(forKeyboardUsage usage: UInt8) -> TNTGoKeyboardAction? {
        switch usage {
        case 0xA5: return .back            // Fn lamp off, Esc / Back
        case 0xA6, 0x3A: return .spotlight // F1, dedicated / Fn+F1
        case 0xA7, 0x3B: return .applicationSwitcher // F2
        case Self.dictationUsage: return .dictation // Dedicated voice key
        case 0x46, 0x68: return .screenshot // Print Screen / F13 (Fn lamp off)
        case 0x69: return .brightnessDown  // F14
        case 0x6A: return .brightnessUp    // F15
        default: return nil
        }
    }

    private static func action(forConsumerUsage usage: UInt16) -> TNTGoKeyboardAction? {
        switch usage {
        case 0x006F: return .brightnessUp
        case 0x0070: return .brightnessDown
        case 0x00B0, 0x00B1, 0x00CD: return .playPause
        case 0x00B5: return .nextTrack
        case 0x00B6: return .previousTrack
        case 0x00E2: return .mute
        case 0x00E9: return .volumeUp
        case 0x00EA: return .volumeDown
        case 0x0223: return .spotlight      // AC Home
        case 0x0224: return .back           // AC Back
        default: return nil
        }
    }

    private static let modifierKeyCodes: [UInt16] = [
        59, 56, 58, 55, // left control, shift, option, command
        62, 60, 61, 54, // right control, shift, option, command
    ]

    /// USB HID keyboard usage -> macOS virtual key code (ANSI layout).
    private static func macKeyCode(forUsage usage: UInt8) -> UInt16? {
        keyCodes[usage]
    }

    private static let keyCodes: [UInt8: UInt16] = [
        0x04: 0, 0x05: 11, 0x06: 8, 0x07: 2, 0x08: 14, 0x09: 3,
        0x0A: 5, 0x0B: 4, 0x0C: 34, 0x0D: 38, 0x0E: 40, 0x0F: 37,
        0x10: 46, 0x11: 45, 0x12: 31, 0x13: 35, 0x14: 12, 0x15: 15,
        0x16: 1, 0x17: 17, 0x18: 32, 0x19: 9, 0x1A: 13, 0x1B: 7,
        0x1C: 16, 0x1D: 6,
        0x1E: 18, 0x1F: 19, 0x20: 20, 0x21: 21, 0x22: 23,
        0x23: 22, 0x24: 26, 0x25: 28, 0x26: 25, 0x27: 29,
        0x28: 36, 0x29: 53, 0x2A: 51, 0x2B: 48, 0x2C: 49,
        0x2D: 27, 0x2E: 24, 0x2F: 33, 0x30: 30, 0x31: 42,
        0x32: 50, 0x33: 41, 0x34: 39, 0x35: 50, 0x36: 43,
        0x37: 47, 0x38: 44, 0x39: 57,
        0x3A: 122, 0x3B: 120, 0x3C: 99, 0x3D: 118, 0x3E: 96,
        0x3F: 97, 0x40: 98, 0x41: 100, 0x42: 101, 0x43: 109,
        0x44: 103, 0x45: 111,
        0x46: 105, 0x47: 107, 0x48: 113,
        0x49: 114, 0x4A: 115, 0x4B: 116, 0x4C: 117, 0x4D: 119,
        0x4E: 121, 0x4F: 124, 0x50: 123, 0x51: 125, 0x52: 126,
        0x53: 71,
        0x54: 67, 0x55: 75, 0x56: 78, 0x57: 69, 0x58: 76,
        0x59: 83, 0x5A: 84, 0x5B: 85, 0x5C: 86, 0x5D: 87,
        0x5E: 88, 0x5F: 89, 0x60: 91, 0x61: 92, 0x62: 82,
        0x63: 65,
        0x64: 50, 0x67: 81,
        0x68: 105, 0x69: 107, 0x6A: 113, 0x6B: 106, 0x6C: 79,
        0x6D: 80, 0x6E: 90,
        0x87: 50, 0x89: 95, 0x8A: 104, 0x8B: 102,
    ]
}
