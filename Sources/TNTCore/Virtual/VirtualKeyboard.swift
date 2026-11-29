import CoreGraphics
import Foundation

/// Modifier flags the on-screen keyboard can arm. They are sticky: tapping a
/// modifier arms it, and the next character key fires as a chord that carries
/// the flag, then the modifier clears (one-shot, like `⌘` on a real keyboard).
public struct VirtualModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let command = VirtualModifiers(rawValue: 1 << 0)
    public static let option = VirtualModifiers(rawValue: 1 << 1)
    public static let control = VirtualModifiers(rawValue: 1 << 2)
    public static let shift = VirtualModifiers(rawValue: 1 << 3)

    /// `⌘`, `⌥`, `⌃`, `⇧` — the order macOS prints them in.
    public var symbols: String {
        var text = ""
        if contains(.control) { text += "⌃" }
        if contains(.option) { text += "⌥" }
        if contains(.shift) { text += "⇧" }
        if contains(.command) { text += "⌘" }
        return text
    }
}

public enum VirtualModifier: String, Equatable, Hashable, Sendable, CaseIterable {
    case command
    case option
    case control

    public var flags: VirtualModifiers {
        switch self {
        case .command: return .command
        case .option: return .option
        case .control: return .control
        }
    }

    public var symbol: String {
        switch self {
        case .command: return "⌘"
        case .option: return "⌥"
        case .control: return "⌃"
        }
    }

    /// Label for an accessibility tooltip / settings copy.
    public var name: String {
        switch self {
        case .command: return "Command"
        case .option: return "Option"
        case .control: return "Control"
        }
    }
}

/// A physical macOS key the virtual keyboard can address. The numbers are the
/// stable ANSI `kVK_*` virtual key codes; they live here (rather than in the
/// AppKit layer) so a chord can be built and asserted in unit tests.
public struct VirtualKeyCode: Equatable, Hashable, Sendable {
    public let keyCode: UInt16
    /// The character needs shift on an ANSI layout (`?`, `(`, `"`, `A`, …).
    public let requiresShift: Bool

    init(_ keyCode: UInt16, requiresShift: Bool = false) {
        self.keyCode = keyCode
        self.requiresShift = requiresShift
    }

    public static let returnKey = VirtualKeyCode(36)
    public static let tab = VirtualKeyCode(48)
    public static let space = VirtualKeyCode(49)
    public static let delete = VirtualKeyCode(51)

    /// Character → physical key. Shifted characters map to the same key with
    /// `requiresShift = true`, so `⌘?` and `⌘/` both resolve to key code 44.
    static let characters: [Character: VirtualKeyCode] = [
        "a": VirtualKeyCode(0), "s": VirtualKeyCode(1), "d": VirtualKeyCode(2),
        "f": VirtualKeyCode(3), "h": VirtualKeyCode(4), "g": VirtualKeyCode(5),
        "z": VirtualKeyCode(6), "x": VirtualKeyCode(7), "c": VirtualKeyCode(8),
        "v": VirtualKeyCode(9), "b": VirtualKeyCode(11), "q": VirtualKeyCode(12),
        "w": VirtualKeyCode(13), "e": VirtualKeyCode(14), "r": VirtualKeyCode(15),
        "y": VirtualKeyCode(16), "t": VirtualKeyCode(17),
        "1": VirtualKeyCode(18), "2": VirtualKeyCode(19), "3": VirtualKeyCode(20),
        "4": VirtualKeyCode(21), "6": VirtualKeyCode(22), "5": VirtualKeyCode(23),
        "=": VirtualKeyCode(24), "9": VirtualKeyCode(25), "7": VirtualKeyCode(26),
        "-": VirtualKeyCode(27), "8": VirtualKeyCode(28), "0": VirtualKeyCode(29),
        "]": VirtualKeyCode(30), "o": VirtualKeyCode(31), "u": VirtualKeyCode(32),
        "[": VirtualKeyCode(33), "i": VirtualKeyCode(34), "p": VirtualKeyCode(35),
        "l": VirtualKeyCode(37), "j": VirtualKeyCode(38), "'": VirtualKeyCode(39),
        "k": VirtualKeyCode(40), ";": VirtualKeyCode(41), "\\": VirtualKeyCode(42),
        ",": VirtualKeyCode(43), "/": VirtualKeyCode(44), "n": VirtualKeyCode(45),
        "m": VirtualKeyCode(46), ".": VirtualKeyCode(47), "`": VirtualKeyCode(50),
        // The space bar is a normal ANSI key (49) as well as a named constant:
        // without this entry `⌘` + space fell through to the Unicode payload and
        // typed a space instead of firing ⌘␣ (Spotlight / input switching).
        " ": space,
        // Shifted variants.
        "~": VirtualKeyCode(50, requiresShift: true),
        "!": VirtualKeyCode(18, requiresShift: true),
        "@": VirtualKeyCode(19, requiresShift: true),
        "#": VirtualKeyCode(20, requiresShift: true),
        "$": VirtualKeyCode(21, requiresShift: true),
        "%": VirtualKeyCode(23, requiresShift: true),
        "^": VirtualKeyCode(22, requiresShift: true),
        "&": VirtualKeyCode(26, requiresShift: true),
        "*": VirtualKeyCode(28, requiresShift: true),
        "(": VirtualKeyCode(25, requiresShift: true),
        ")": VirtualKeyCode(29, requiresShift: true),
        "_": VirtualKeyCode(27, requiresShift: true),
        "+": VirtualKeyCode(24, requiresShift: true),
        "{": VirtualKeyCode(33, requiresShift: true),
        "}": VirtualKeyCode(30, requiresShift: true),
        "|": VirtualKeyCode(42, requiresShift: true),
        ":": VirtualKeyCode(41, requiresShift: true),
        "\"": VirtualKeyCode(39, requiresShift: true),
        "<": VirtualKeyCode(43, requiresShift: true),
        ">": VirtualKeyCode(47, requiresShift: true),
        "?": VirtualKeyCode(44, requiresShift: true),
    ]

    /// Resolves a typed character (either case) to its physical key.
    public static func forCharacter(_ character: Character) -> VirtualKeyCode? {
        if let direct = characters[character] { return direct }
        return characters[Character(String(character).lowercased())]
    }

    public static func forLetter(_ character: Character) -> VirtualKeyCode? {
        characters[Character(String(character).lowercased())]
    }

    /// US-ANSI shift layer for the printable keys a compact keyboard carries:
    /// `⇧1=! ⇧2=@ … ⇧-=_ ⇧=+`, `⇧[={ ⇧]}=}`, `⇧\\=|`, `⇧;=: ⇧'=\"`, `⇧,=< ⇧.=> ⇧/=?`.
    /// Letters are not listed here; they shift by uppercasing.
    public static let shiftedCharacters: [Character: Character] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%",
        "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+",
        "[": "{", "]": "}", "\\": "|",
        ";": ":", "'": "\"",
        ",": "<", ".": ">", "/": "?", "`": "~",
    ]

    /// The character a key types with `⇧` held, or `nil` when shift has no
    /// effect on it (already-shifted punctuation, digits are always mapped).
    public static func shifted(_ character: Character) -> Character? {
        if let mapped = shiftedCharacters[Character(String(character).lowercased())] {
            return mapped
        }
        let text = String(character)
        guard text.count == 1, let scalar = text.unicodeScalars.first,
              CharacterSet.lowercaseLetters.contains(scalar)
        else { return nil }
        return Character(text.uppercased())
    }
}

/// What a key press ultimately posts. Kept separate from `VirtualKey` so the
/// AppKit layer never has to reason about shift, modes or modifiers.
public enum VirtualKeyStroke: Equatable, Sendable {
    /// Fallback for a character with no ANSI key on the virtual keyboard.
    /// Printable keys that do have an ANSI mapping use `key`, even without
    /// modifiers, so the active input method receives and can compose them.
    case text(String)
    /// A physical key press with the given modifier flags. This is the normal
    /// path for printable and editing keys, including IME composition.
    case key(VirtualKeyCode, VirtualModifiers)
}

/// Shift applies to a single character; Caps Lock, modifiers and the mode are
/// sticky. Modifiers are consumed by the next character or editing key.
public struct VirtualKeyboardState: Equatable, Sendable {
    public private(set) var mode: VirtualKeyboardMode = .letters
    public private(set) var isShifted = false
    public private(set) var isCapsLocked = false
    public private(set) var modifiers: VirtualModifiers = []
    /// Which of the two physical `⌘`/`⌥` keys armed the current sticky
    /// modifier. macOS treats both sides as one modifier, so the injection is
    /// shared — but the screen should only light up the key the user actually
    /// tapped, with a weaker hint on the mirror key.
    public private(set) var lastArmedModifierSide: VirtualModifierSide?
    /// Last ⇧ tap with a known timestamp, for the double-tap caps-lock gesture.
    private var lastShiftTapAt: TimeInterval?

    /// Two ⇧ taps inside this window lock caps, like the iPhone keyboard.
    public static let capsLockInterval: TimeInterval = 0.35

    public init() {}

    public init(
        mode: VirtualKeyboardMode,
        isShifted: Bool,
        isCapsLocked: Bool = false,
        modifiers: VirtualModifiers = [],
        lastArmedModifierSide: VirtualModifierSide? = nil
    ) {
        self.mode = mode
        self.isShifted = isShifted
        self.isCapsLocked = isCapsLocked
        self.modifiers = modifiers
        self.lastArmedModifierSide = lastArmedModifierSide
    }

    public mutating func reset() {
        self = Self()
    }

    /// True while a sticky modifier is armed for the next character key.
    public func isArmed(_ modifier: VirtualModifier) -> Bool {
        modifiers.contains(modifier.flags)
    }

    public func isArmed(_ flags: VirtualModifiers) -> Bool {
        !flags.isEmpty && modifiers.isSuperset(of: flags)
    }

    /// Returns the stroke to type, if the key types anything at all. Keys that
    /// only change state return `nil`.
    public mutating func press(_ key: VirtualKey) -> VirtualKeyStroke? {
        press(key, at: nil)
    }

    /// Same as `press(_:)`, but with a tap timestamp so ⇧ can lock caps on a
    /// quick double tap. `nil` keeps the plain toggle behaviour (used by tests
    /// and any caller without real timing).
    public mutating func press(_ key: VirtualKey, at timestamp: TimeInterval?) -> VirtualKeyStroke? {
        switch key {
        case .mode(let next):
            if next != mode {
                mode = next
                isShifted = false
                modifiers = []
            }
            return nil
        case .shift, .rightShift:
            handleShiftTap(at: timestamp)
            return nil
        case .capsLock:
            isCapsLocked.toggle()
            return nil
        case .modifier(let modifier, let side):
            let flag = modifier.flags
            if modifiers.contains(flag) {
                // Either side clears the shared flag, exactly like tapping the
                // same physical key twice, and no key stays lit afterwards.
                modifiers.remove(flag)
                lastArmedModifierSide = nil
            } else {
                modifiers.insert(flag)
                lastArmedModifierSide = side
            }
            return nil
        case .inputSource:
            // macOS “Select the previous input source”. Keep this independent
            // of any sticky virtual modifier so the button always means switch.
            isShifted = false
            modifiers = []
            return .key(.space, .control)
        case .tab:
            var flags = modifiers
            if isShifted { flags.insert(.shift) }
            isShifted = false
            modifiers = []
            return .key(.tab, flags)
        case .delete:
            return editingKey(.delete)
        case .returnKey:
            return editingKey(.returnKey)
        case .space:
            // " " is in the key-code table, so with ⌘/⌥/⌃ armed this becomes
            // `key(49, flags)` and forms a real chord; plain typing stays a
            // Unicode space. `⇧` carries no character of its own on the space
            // bar, but a chord still has to report `maskShift` (⌘⇧␣).
            return characterKey(" ")
        case .digit(let digit):
            // Digits only have a shift layer on the letters layout; the numpad
            // shows its own shifted characters as separate keys.
            return characterKey(Character(String(digit)), applyShift: mode == .letters)
        case .symbol(let symbol):
            guard symbol.count == 1, let character = symbol.first else { return nil }
            // Only the letters layout has a US-ANSI shift layer. The numeric and
            // symbol pads already carry the shifted characters as their own keys,
            // so `⇧` there must not remap anything — otherwise `[` and the
            // dedicated `{` key would both present themselves as `{`.
            return characterKey(character, applyShift: mode == .letters)
        case .letter(let character):
            return characterKey(character, applyCapsLock: true)
        }
    }

    /// iPhone ⇧ semantics: one tap arms a one-shot shift, a quick second tap
    /// locks caps, and a tap while caps is locked turns caps off again.
    private mutating func handleShiftTap(at timestamp: TimeInterval?) {
        if let timestamp {
            if let last = lastShiftTapAt, timestamp >= last,
               timestamp - last <= Self.capsLockInterval {
                isCapsLocked = true
                isShifted = false
                lastShiftTapAt = nil
                return
            }
            lastShiftTapAt = timestamp
        }
        if isCapsLocked {
            isCapsLocked = false
            isShifted = false
            return
        }
        isShifted.toggle()
    }

    /// One printable key. With `⇧` armed it types the US-ANSI shifted
    /// character of its base key (`⇧1` → `!`, `⇧,` → `<`, `⇧a` → `A`), and the
    /// shift is consumed by this one press.
    private mutating func characterKey(
        _ character: Character,
        applyShift: Bool = true,
        applyCapsLock: Bool = false
    ) -> VirtualKeyStroke {
        let base = Character(String(character).lowercased())
        let shifted = isShifted && applyShift
        let uppercased = applyCapsLock && (isCapsLocked != isShifted)
        let typed: Character
        if applyCapsLock {
            typed = uppercased ? Character(String(base).uppercased()) : base
        } else {
            typed = shifted ? (VirtualKeyCode.shifted(base) ?? character) : character
        }
        return produce(typed: typed, base: base, shift: applyCapsLock ? uppercased : shifted)
    }

    /// Prints through the same key-code path as a hardware keyboard. Unicode
    /// insertion bypasses input methods, so even an unmodified letter, number,
    /// punctuation mark or space must remain a physical key event. Only a
    /// character absent from the ANSI map falls back to direct Unicode text.
    private mutating func produce(typed: Character, base: Character, shift: Bool) -> VirtualKeyStroke {
        defer {
            isShifted = false
            modifiers = []
        }
        guard let code = VirtualKeyCode.forCharacter(base) else {
            // No ANSI key carries this character; type it plainly rather than
            // dropping the keystroke.
            return .text(String(typed))
        }
        var chords = modifiers
        if shift || code.requiresShift {
            chords.insert(.shift)
        }
        return .key(code, chords)
    }

    private mutating func editingKey(_ code: VirtualKeyCode) -> VirtualKeyStroke {
        let flags = modifiers
        isShifted = false
        modifiers = []
        return .key(code, flags)
    }
}

public enum VirtualKeyboardMode: String, Equatable, Sendable, CaseIterable {
    case letters
    case numeric
    case symbols

    /// Key label that switches *to* this mode.
    public var label: String {
        switch self {
        case .letters: return "ABC"
        case .numeric: return "123"
        case .symbols: return "#+="
        }
    }
}

/// Semantic identity of a key. The AppKit layer maps these to macOS virtual
/// key codes, so the geometry here stays free of input-source assumptions.
/// Which half of the bottom row a modifier key sits on. A real Mac keyboard has
/// `⌘`/`⌥` on both sides of the space bar; the two keys must stay distinct or
/// hit testing would resolve them to the same key.
public enum VirtualModifierSide: Equatable, Hashable, Sendable {
    case left
    case right
}

public enum VirtualKey: Hashable, Sendable {
    case letter(Character)
    case digit(Int)
    case symbol(String)
    case modifier(VirtualModifier, VirtualModifierSide)
    case shift
    case rightShift
    case capsLock
    case tab
    case delete
    case returnKey
    case space
    /// Sends the macOS select-previous-input-source shortcut (⌃Space).
    case inputSource
    case mode(VirtualKeyboardMode)
}

/// Key grid for the small on-screen keyboard. Rectangles use flipped local
/// coordinates (y down - the same axis AppKit gives a flipped view), so drawing
/// and hit testing share one definition.
///
/// The grid follows the iPhone 26-key layout: four rows, ten equal keys across
/// the top, the home row centered with symmetric margins, ⇧/⌫ mirrored around
/// the bottom letters, and a bottom row that keeps the Mac modifiers (`⌃ ⌥ ⌘`)
/// the TNT go screen still needs for shortcuts. The top strip doubles as the
/// input-method candidate bar while composing and as the drag handle otherwise.
public struct VirtualKeyboardLayout: Equatable, Sendable {
    /// A phone-sized panel: compact enough not to cover the working area, while
    /// the four rows remain large enough for direct touch input.
    public static let defaultSize = CGSize(width: 520, height: 240)
    public static let minimumHeight: CGFloat = 180
    /// The top strip: candidate chips while composing, drag handle otherwise.
    public static let candidateBarHeight: CGFloat = 34
    /// Drag/resize math names the strip `handleHeight`.
    public static var handleHeight: CGFloat { candidateBarHeight }
    public static let resizeGrip: CGFloat = 8
    public static let padding: CGFloat = 6
    /// The letter row is the widest: 10 equal keys.
    public static let maximumUnits: CGFloat = 10
    static let keyGap: CGFloat = 3

    public static var aspectRatio: CGFloat {
        defaultSize.width / defaultSize.height
    }

    public let bounds: CGRect
    public let mode: VirtualKeyboardMode
    public let isShifted: Bool
    public let isCapsLocked: Bool
    public let modifiers: VirtualModifiers
    public let lastArmedModifierSide: VirtualModifierSide?

    public init(
        bounds: CGRect,
        mode: VirtualKeyboardMode,
        isShifted: Bool,
        isCapsLocked: Bool = false,
        modifiers: VirtualModifiers = [],
        lastArmedModifierSide: VirtualModifierSide? = nil
    ) {
        self.bounds = bounds
        self.mode = mode
        self.isShifted = isShifted
        self.isCapsLocked = isCapsLocked
        self.modifiers = modifiers
        self.lastArmedModifierSide = lastArmedModifierSide
    }

    public var handleRect: CGRect {
        CGRect(
            x: bounds.minX,
            y: bounds.minY,
            width: bounds.width,
            height: min(Self.candidateBarHeight, bounds.height * 0.2)
        )
    }

    /// Mouse/touch button that hides the keyboard. It lives inside the top
    /// strip, but is excluded from `dragHandleRect` so clicking it never starts
    /// a move. The existing menu/settings toggle can show the keyboard again.
    public var hideButtonRect: CGRect {
        let handle = handleRect
        let height = max(0, handle.height - 6)
        let width = min(26, handle.width)
        return CGRect(
            x: handle.maxX - width - 4,
            y: handle.midY - height / 2,
            width: width,
            height: height
        )
    }

    /// Part of the top strip that moves the keyboard. The hide button gets its
    /// own hit target so both controls remain unambiguous to a mouse pointer.
    /// Candidate chips are hit-tested before this rect, so they never drag.
    public var dragHandleRect: CGRect {
        let handle = handleRect
        let hideButton = hideButtonRect
        return CGRect(
            x: handle.minX,
            y: handle.minY,
            width: max(0, hideButton.minX - handle.minX - 2),
            height: handle.height
        )
    }

    public var handleIndicatorRect: CGRect {
        let handle = dragHandleRect
        let height = min(4, handle.height * 0.25)
        let width = min(72, handle.width * 0.18)
        return CGRect(x: handle.midX - width / 2, y: handle.midY - height / 2, width: width, height: height)
    }

    public var bottomGripRect: CGRect {
        CGRect(x: bounds.minX, y: bounds.maxY - Self.resizeGrip, width: bounds.width, height: Self.resizeGrip)
    }

    /// Candidate chips across the top bar while an input method is composing.
    /// Chip `index` maps to digit key `index + 1` through the number bridge.
    public func candidateChips(for candidates: [String]) -> [(index: Int, frame: CGRect)] {
        let bar = handleRect
        let count = min(candidates.count, 9)
        guard count > 0, bar.width > 0, bar.height > 8 else { return [] }
        let left = bar.minX + Self.padding
        let right = hideButtonRect.minX - Self.padding
        let available = right - left
        guard available > 0 else { return [] }
        let spacing: CGFloat = 4
        let width = (available - spacing * CGFloat(count - 1)) / CGFloat(count)
        return (0..<count).map { index in
            let frame = CGRect(
                x: left + CGFloat(index) * (width + spacing),
                y: bar.minY + 4,
                width: width,
                height: bar.height - 8
            )
            return (index, frame)
        }
    }

    public func candidateChip(at point: CGPoint, candidates: [String]) -> Int? {
        guard !candidates.isEmpty else { return nil }
        return candidateChips(for: candidates)
            .first { $0.frame.contains(point) }?.index
    }

    public var keys: [(key: VirtualKey, frame: CGRect)] {
        switch mode {
        case .letters:
            return layoutRows(Self.letterRows, widths: Self.letterRowWidths, centeredRows: Self.letterCenteredRows)
        case .numeric:
            return layoutRows(Self.numericRows, widths: Self.numericRowWidths, centeredRows: Self.numericCenteredRows)
        case .symbols:
            return layoutRows(Self.symbolRows, widths: Self.symbolRowWidths, centeredRows: Self.symbolCenteredRows)
        }
    }

    public func frame(for key: VirtualKey) -> CGRect? {
        keys.first { $0.key == key }?.frame
    }

    public func key(at point: CGPoint) -> VirtualKey? {
        guard bounds.contains(point) else { return nil }
        if handleRect.contains(point) || bottomGripRect.contains(point) { return nil }
        return keys.first { $0.frame.contains(point) }?.key
    }

    public func label(for key: VirtualKey) -> String {
        switch key {
        case .letter(let character):
            return isCapsLocked != isShifted ? String(character).uppercased() : String(character)
        case .digit(let digit):
            guard isShifted, mode == .letters else { return String(digit) }
            let base = Character(String(digit))
            return String(VirtualKeyCode.shifted(base) ?? base)
        case .symbol(let symbol):
            guard isShifted, mode == .letters, symbol.count == 1, let base = symbol.first,
                  let shifted = VirtualKeyCode.shifted(base)
            else { return symbol }
            return String(shifted)
        case .modifier(let modifier, _): return modifier.symbol
        case .shift, .rightShift: return "⇧"
        case .capsLock: return "⇪"
        case .tab: return "⇥"
        case .delete: return "⌫"
        case .returnKey: return "↵"
        case .space: return "空格"
        case .inputSource: return "中/英"
        case .mode(let mode): return mode.label
        }
    }

    public func isSecondary(_ key: VirtualKey) -> Bool {
        switch key {
        case .shift, .rightShift, .capsLock, .tab, .delete, .returnKey,
             .modifier, .mode, .space, .inputSource:
            return true
        case .letter, .digit, .symbol:
            return false
        }
    }

    public func isHighlighted(_ key: VirtualKey) -> Bool {
        switch key {
        case .shift, .rightShift: return isShifted
        case .capsLock: return isCapsLocked
        case .modifier(let modifier, let side):
            return modifiers.contains(modifier.flags) && isArmedSide(side)
        default: return false
        }
    }

    public func isArmedHint(_ key: VirtualKey) -> Bool {
        guard case .modifier(let modifier, let side) = key else { return false }
        return modifiers.contains(modifier.flags) && !isArmedSide(side)
    }

    private func isArmedSide(_ side: VirtualModifierSide) -> Bool {
        guard let armed = lastArmedModifierSide else { return true }
        return armed == side
    }

    // MARK: - iPhone-style key tables

    /// Bottom row shared by every page: Mac modifiers on the left (TNT go is
    /// still a Mac screen, so shortcuts stay reachable), the mode key, a wide
    /// space, the input-source switch and Return on the right.
    static func iPhoneBottomRow(modeKeys: [VirtualKey]) -> [VirtualKey] {
        [
            .modifier(.control, .left),
            .modifier(.option, .left),
            .modifier(.command, .left),
        ] + modeKeys + [.space, .inputSource, .returnKey]
    }

    static let bottomRowWidths: [CGFloat] = [0.8, 0.8, 0.8, 1.1, 3.6, 1.0, 1.7]

    static let letterRows: [[VirtualKey]] = [
        Array("qwertyuiop").map { .letter($0) },
        Array("asdfghjkl").map { .letter($0) },
        [.shift] + Array("zxcvbnm").map { .letter($0) } + [.delete],
        iPhoneBottomRow(modeKeys: [.mode(.numeric)]),
    ]

    static let letterRowWidths: [[CGFloat]] = [
        Array(repeating: 1, count: 10),
        Array(repeating: 1, count: 9),
        [1.35] + Array(repeating: 1, count: 7) + [1.35],
        bottomRowWidths,
    ]

    /// The 9-key home row is centered with symmetric margins, like the phone.
    static let letterCenteredRows: Set<Int> = [1]

    /// Numeric page: digits on top, then the punctuation iPhone puts on its
    /// "123" layer, a centered small row for the densest marks plus ⌫ (the
    /// phone hides it here, but numeric editing on a Mac needs it).
    static let numericRows: [[VirtualKey]] = [
        (1...10).map { .digit($0 % 10) },
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""].map { .symbol($0) },
        [".", ",", "?", "!", "'"].map { .symbol($0) } + [.delete],
        iPhoneBottomRow(modeKeys: [.mode(.symbols)]),
    ]

    static let numericRowWidths: [[CGFloat]] = [
        Array(repeating: 1, count: 10),
        Array(repeating: 1, count: 10),
        Array(repeating: 1, count: 6),
        bottomRowWidths,
    ]

    static let numericCenteredRows: Set<Int> = [2]

    /// Symbols page (the "#+=" layer): the Mac shift pairs first, then
    /// currency/typography and a condensed row of extras incl. arrows and ⌫.
    static let symbolRows: [[VirtualKey]] = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="].map { .symbol($0) },
        ["\\", "|", "~", "€", "£", "¥", "•", "°", "…"].map { .symbol($0) },
        ["©", "®", "™", "§", "¶", "≠", "≈", "←", "→"].map { .symbol($0) } + [.delete],
        iPhoneBottomRow(modeKeys: [.mode(.letters)]),
    ]

    static let symbolRowWidths: [[CGFloat]] = [
        Array(repeating: 1, count: 10),
        Array(repeating: 1, count: 9),
        Array(repeating: 1, count: 10),
        bottomRowWidths,
    ]

    static let symbolCenteredRows: Set<Int> = [1, 2]

    // MARK: - Geometry

    /// A single unit width is shared by every page. Spread rows absorb the
    /// difference in key count into wider gaps so they end at exactly the same
    /// right edge; centered rows keep the shared gap and take symmetric side
    /// margins instead (the phone's indented home row).
    private func layoutRows(
        _ rows: [[VirtualKey]],
        widths: [[CGFloat]],
        centeredRows: Set<Int>
    ) -> [(key: VirtualKey, frame: CGRect)] {
        let top = handleRect.maxY + Self.padding
        let bottom = bounds.maxY - Self.resizeGrip - Self.padding
        let available = max(0, bottom - top)
        let rowCount = CGFloat(max(1, rows.count))
        let rowHeight = max(0, (available - Self.keyGap * (rowCount - 1)) / rowCount)
        let gridLeft = bounds.minX + Self.padding
        let gridWidth = max(0, bounds.width - Self.padding * 2)
        let unit = Self.unitWidth(fitting: gridWidth)

        var result: [(key: VirtualKey, frame: CGRect)] = []
        result.reserveCapacity(rows.reduce(0) { $0 + $1.count })

        for (rowIndex, row) in rows.enumerated() where rowIndex < widths.count {
            let rowWidths = widths[rowIndex]
            guard rowWidths.count == row.count, !row.isEmpty else { continue }
            let units = rowWidths.reduce(0, +)
            guard units > 0 else { continue }
            let contentWidth = units * unit
            let y = top + CGFloat(rowIndex) * (rowHeight + Self.keyGap)
            var x = gridLeft
            if centeredRows.contains(rowIndex) {
                x += max(0, (gridWidth - contentWidth - Self.keyGap * CGFloat(row.count - 1)) / 2)
                for (index, key) in row.enumerated() {
                    let width = unit * rowWidths[index]
                    result.append((key, CGRect(x: x, y: y, width: width, height: rowHeight)))
                    x += width + Self.keyGap
                }
            } else {
                let rowGap = row.count > 1
                    ? max(Self.keyGap, (gridWidth - contentWidth) / CGFloat(row.count - 1))
                    : 0
                for (index, key) in row.enumerated() {
                    let width = unit * rowWidths[index]
                    result.append((key, CGRect(x: x, y: y, width: width, height: rowHeight)))
                    x += width + rowGap
                }
            }
        }
        return result
    }

    static func unitWidth(fitting gridWidth: CGFloat) -> CGFloat {
        var unit = maximumUnits > 0 ? gridWidth / maximumUnits : 0
        for (rowUnits, gaps) in rowConstraints() where rowUnits > 0 {
            unit = min(unit, max(0, (gridWidth - gaps) / rowUnits))
        }
        return unit
    }

    static func rowConstraints() -> [(units: CGFloat, gaps: CGFloat)] {
        var result: [(units: CGFloat, gaps: CGFloat)] = []
        for (rows, widths) in [
            (letterRows, letterRowWidths),
            (numericRows, numericRowWidths),
            (symbolRows, symbolRowWidths),
        ] {
            for (index, row) in rows.enumerated() where index < widths.count {
                let rowWidths = widths[index]
                guard rowWidths.count == row.count, !row.isEmpty else { continue }
                let units = rowWidths.reduce(0, +)
                guard units > 0 else { continue }
                result.append((units, Self.keyGap * CGFloat(row.count - 1)))
            }
        }
        return result
    }

    static func totalUnits(mode: VirtualKeyboardMode, row: Int) -> CGFloat? {
        let widths: [[CGFloat]]
        switch mode {
        case .letters: widths = letterRowWidths
        case .numeric: widths = numericRowWidths
        case .symbols: widths = symbolRowWidths
        }
        guard widths.indices.contains(row) else { return nil }
        return widths[row].reduce(0, +)
    }
}

/// Long-press alternates for the iPhone-style keyboard: accented letters and
/// the symbol variants iOS exposes on its "123" layer. Variants follow the
/// current shift/caps case.
public enum VirtualKeyVariants {
    /// Letter key → accented variants, in iOS display order.
    public static let letterVariants: [Character: String] = [
        "a": "àáâäæãåāǎăą",
        "c": "çćčċ",
        "d": "ďð",
        "e": "èéêëēėęěẽ",
        "g": "ğġ",
        "h": "ħ",
        "i": "ìįīíïîıĩǐ",
        "k": "ķ",
        "l": "łľļ",
        "n": "ńñňņ",
        "o": "õōøœóòöôőǒ",
        "r": "ř",
        "s": "ßśšşș",
        "t": "țťþ",
        "u": "ūúùüûųůűũǔ",
        "w": "ŵ",
        "y": "ÿŷý",
        "z": "žźż",
    ]

    /// Symbol/digit key → long-press variants.
    public static let symbolVariants: [Character: String] = [
        "0": "º",
        "-": "–—•",
        "/": "\\",
        "$": "₽¥€¢£₩",
        "&": "§",
        "\"": "«»„“”",
        ".": "…",
        "?": "¿",
        "!": "¡",
        "'": "`‘’",
        "%": "‰",
        "=": "≈≠",
    ]

    /// The variants a key offers, `nil` when long-press does nothing on it.
    public static func variants(for key: VirtualKey) -> [Character]? {
        switch key {
        case .letter(let character):
            return letterVariants[character]?.map { $0 }
        case .digit(let digit):
            return symbolVariants[Character(String(digit))]?.map { $0 }
        case .symbol(let symbol):
            guard symbol.count == 1, let base = symbol.first else { return nil }
            return symbolVariants[base]?.map { $0 }
        default:
            return nil
        }
    }

    /// Matches the case a letter variant should carry. `ß` uppercases to a
    /// two-letter string in Swift, so it gets the German capital ẞ instead.
    public static func cased(_ character: Character, uppercase: Bool) -> Character {
        guard uppercase else { return character }
        if character == "ß" { return "ẞ" }
        let upper = String(character).uppercased()
        return upper.count == 1 ? Character(upper) : character
    }

    public static func cased(_ characters: [Character], uppercase: Bool) -> [Character] {
        characters.map { cased($0, uppercase: uppercase) }
    }
}

/// Geometry of the long-press popup: a strip above the held key that carries
/// the base key as its first cell (drawn pressed, like iOS) followed by the
/// variant chips. Everything is clamped into the panel, so the leftmost and
/// rightmost keys never overflow; the strip may overlay the candidate bar for
/// top-row keys, which is fine because it is drawn last and hit-tested first.
public struct VirtualKeyPopup: Equatable, Sendable {
    public struct Chip: Equatable, Sendable {
        public let character: Character
        public let frame: CGRect
        public let isBaseKey: Bool
    }

    /// What releasing a held finger picks.
    public enum Hit: Equatable, Sendable {
        case baseKey
        case variant(Character)
        case none
    }

    public let baseCharacter: Character
    public let stripFrame: CGRect
    public let chips: [Chip]

    /// Builds the popup for a held key, or `nil` when it has no variants.
    public static func build(
        keyFrame: CGRect,
        baseCharacter: Character,
        variants: [Character],
        panelBounds: CGRect
    ) -> VirtualKeyPopup? {
        guard !variants.isEmpty, keyFrame.width > 0, keyFrame.height > 0 else { return nil }
        let spacing: CGFloat = 4
        let count = variants.count + 1
        // Long variant lists (a/e/o/u carry ten) must compress their cells to
        // stay inside the panel instead of overflowing it.
        let cellWidth = min(
            keyFrame.width,
            (panelBounds.width - 4 - spacing * CGFloat(count - 1)) / CGFloat(count)
        )
        guard cellWidth > 0 else { return nil }
        let cellHeight = keyFrame.height
        let stripWidth = CGFloat(count) * cellWidth + spacing * CGFloat(count - 1)
        let stripX = max(
            panelBounds.minX + 2,
            min(keyFrame.midX - stripWidth / 2, panelBounds.maxX - stripWidth - 2)
        )
        let stripY = max(panelBounds.minY + 2, keyFrame.minY - cellHeight - spacing)
        let stripFrame = CGRect(x: stripX, y: stripY, width: stripWidth, height: cellHeight)
        var chips = [
            Chip(
                character: baseCharacter,
                frame: CGRect(x: stripX, y: stripY, width: cellWidth, height: cellHeight),
                isBaseKey: true
            )
        ]
        for (index, character) in variants.enumerated() {
            chips.append(
                Chip(
                    character: character,
                    frame: CGRect(
                        x: stripX + CGFloat(index + 1) * (cellWidth + spacing),
                        y: stripY,
                        width: cellWidth,
                        height: cellHeight
                    ),
                    isBaseKey: false
                )
            )
        }
        return VirtualKeyPopup(baseCharacter: baseCharacter, stripFrame: stripFrame, chips: chips)
    }

    /// Resolves a release point against the popup.
    public func hit(at point: CGPoint) -> Hit {
        guard let chip = chips.first(where: { $0.frame.contains(point) }) else { return .none }
        return chip.isBaseKey ? .baseKey : .variant(chip.character)
    }
}

/// Double-tap 空格 types a period, matching the iPhone "句点快捷键". Only the
/// controller can know whether an input method is composing, so the decision is
/// a pure function here and composing simply never calls it.
public enum VirtualSpaceShortcut {
    public static let interval: TimeInterval = 0.35

    public static func shouldTypePeriod(
        lastSpaceAt: TimeInterval?,
        at timestamp: TimeInterval
    ) -> Bool {
        guard let last = lastSpaceAt, timestamp >= last, timestamp - last <= interval else {
            return false
        }
        return true
    }
}
