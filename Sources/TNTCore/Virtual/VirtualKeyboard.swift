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
        "&": VirtualKeyCode(28, requiresShift: true),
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

/// Shift, modifier and mode state for the on-screen keyboard. Shift applies to
/// a single character; modifiers are sticky one-shots; the mode toggle is
/// sticky.
public struct VirtualKeyboardState: Equatable, Sendable {
    public private(set) var mode: VirtualKeyboardMode = .letters
    public private(set) var isShifted = false
    public private(set) var modifiers: VirtualModifiers = []
    /// Which of the two physical `⌘`/`⌥` keys armed the current sticky
    /// modifier. macOS treats both sides as one modifier, so the injection is
    /// shared — but the screen should only light up the key the user actually
    /// tapped, with a weaker hint on the mirror key.
    public private(set) var lastArmedModifierSide: VirtualModifierSide?

    public init() {}

    public init(
        mode: VirtualKeyboardMode,
        isShifted: Bool,
        modifiers: VirtualModifiers = [],
        lastArmedModifierSide: VirtualModifierSide? = nil
    ) {
        self.mode = mode
        self.isShifted = isShifted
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
        switch key {
        case .mode(let next):
            if next != mode {
                mode = next
                isShifted = false
                modifiers = []
            }
            return nil
        case .shift:
            isShifted.toggle()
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
            return characterKey(character)
        }
    }

    /// One printable key. With `⇧` armed it types the US-ANSI shifted
    /// character of its base key (`⇧1` → `!`, `⇧,` → `<`, `⇧a` → `A`), and the
    /// shift is consumed by this one press.
    private mutating func characterKey(_ character: Character, applyShift: Bool = true) -> VirtualKeyStroke {
        let base = Character(String(character).lowercased())
        let shifted = isShifted && applyShift
        let typed = shifted ? (VirtualKeyCode.shifted(base) ?? character) : character
        return produce(typed: typed, base: base, shift: shifted)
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
/// Rows are measured in grid units against a fixed `maximumUnits` budget and
/// one shared unit width, so every mode gives a key the same physical size and
/// switching layouts never resizes anything under the finger. Rows start at the
/// grid's left edge like a real keyboard; a row that does not fill the budget
/// simply ends early instead of being centred or padded.
public struct VirtualKeyboardLayout: Equatable, Sendable {
    /// Five rows in the physical US-ANSI order: number row with `⌫`, qwerty
    /// with `[ ]`, home row with `; ' ↵`, the row led by the single `⇧`, then
    /// the bottom row with the layout switches and the `⌘`/`⌥`/`⌃` cluster.
    public static let defaultSize = CGSize(width: 700, height: 350)
    /// 700×260 still leaves ≈45 pt wide, 58 pt tall keys — comfortable at the
    /// smallest size the panel allows.
    public static let minimumHeight: CGFloat = 260
    public static let handleHeight: CGFloat = 20
    public static let resizeGrip: CGFloat = 8
    public static let padding: CGFloat = 7
    /// Total width of one row in grid units. Rows never exceed it, so keys
    /// keep one size across modes.
    public static let maximumUnits: CGFloat = 12
    static let keyGap: CGFloat = 4

    public static var aspectRatio: CGFloat {
        defaultSize.width / defaultSize.height
    }

    public let bounds: CGRect
    public let mode: VirtualKeyboardMode
    public let isShifted: Bool
    public let modifiers: VirtualModifiers
    /// Which `⌘`/`⌥` key was tapped last, so only it looks pressed.
    public let lastArmedModifierSide: VirtualModifierSide?

    public init(
        bounds: CGRect,
        mode: VirtualKeyboardMode,
        isShifted: Bool,
        modifiers: VirtualModifiers = [],
        lastArmedModifierSide: VirtualModifierSide? = nil
    ) {
        self.bounds = bounds
        self.mode = mode
        self.isShifted = isShifted
        self.modifiers = modifiers
        self.lastArmedModifierSide = lastArmedModifierSide
    }

    public var handleRect: CGRect {
        CGRect(
            x: bounds.minX,
            y: bounds.minY,
            width: bounds.width,
            height: min(Self.handleHeight, bounds.height * 0.2)
        )
    }

    public var handleIndicatorRect: CGRect {
        let handle = handleRect
        let height = min(5, handle.height * 0.3)
        let width = handle.width * 0.5
        return CGRect(x: handle.midX - width / 2, y: handle.midY - height / 2, width: width, height: height)
    }

    public var bottomGripRect: CGRect {
        CGRect(x: bounds.minX, y: bounds.maxY - Self.resizeGrip, width: bounds.width, height: Self.resizeGrip)
    }

    public var keys: [(key: VirtualKey, frame: CGRect)] {
        switch mode {
        case .letters:
            return layoutRows(Self.letterRows, widths: Self.letterRowWidths)
        case .numeric:
            return layoutRows(Self.numericRows, widths: Self.numericRowWidths)
        case .symbols:
            return layoutRows(Self.symbolRows, widths: Self.symbolRowWidths)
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

    /// Label shown on a key for the current shift and modifier state.
    public func label(for key: VirtualKey) -> String {
        switch key {
        case .letter(let character):
            return isShifted ? String(character).uppercased() : String(character)
        case .digit(let digit):
            guard isShifted, mode == .letters else { return String(digit) }
            let base = Character(String(digit))
            return String(VirtualKeyCode.shifted(base) ?? base)
        case .symbol(let symbol):
            // `⇧` only remaps the letters layout; the pads already show their
            // own shifted characters as dedicated keys.
            guard isShifted, mode == .letters, symbol.count == 1, let base = symbol.first,
                  let shifted = VirtualKeyCode.shifted(base)
            else { return symbol }
            return String(shifted)
        case .modifier(let modifier, _): return modifier.symbol
        case .shift:
            // Only the letters layout has a case to switch; on the pads `⇧` is
            // inert for characters, so don't promise "大写" there.
            return isShifted && mode == .letters ? "⇧ 大写" : "⇧"
        case .delete: return "⌫"
        case .returnKey: return "↵"
        case .space: return "空格"
        case .inputSource: return "中/英"
        case .mode(let mode): return mode.label
        }
    }

    /// Modifier keys, editing keys, mode keys and the space bar are drawn with
    /// the dimmer "secondary" fill so the letter grid stays visually dominant.
    public func isSecondary(_ key: VirtualKey) -> Bool {
        switch key {
        case .shift, .delete, .returnKey, .modifier, .mode, .space, .inputSource: return true
        case .letter, .digit, .symbol: return false
        }
    }

    /// Strong highlight: the key the user actually pressed is drawn brightly.
    public func isHighlighted(_ key: VirtualKey) -> Bool {
        switch key {
        case .shift: return isShifted
        case .modifier(let modifier, let side):
            return modifiers.contains(modifier.flags) && isArmedSide(side)
        default: return false
        }
    }

    /// Weak hint on the mirror key: the same modifier is armed, but the other
    /// physical key is the one that was tapped. macOS treats left/right `⌘` as
    /// one modifier, so both keys are "armed"; only one should look pressed.
    public func isArmedHint(_ key: VirtualKey) -> Bool {
        guard case .modifier(let modifier, let side) = key else { return false }
        return modifiers.contains(modifier.flags) && !isArmedSide(side)
    }

    private func isArmedSide(_ side: VirtualModifierSide) -> Bool {
        // Older state (no side recorded) lights both keys: the shared semantics
        // are still visible.
        guard let armed = lastArmedModifierSide else { return true }
        return armed == side
    }

    // MARK: - Key tables

    /// Every row is laid out from the grid's left edge and may end short of the
    /// right edge, exactly like a real keyboard whose rows end at different
    /// columns. Leftover units stay empty on the right; nothing is filled in
    /// just to square the row off.
    ///
    /// The bottom row is shared by all three layouts, in physical order:
    /// layout switches at the far left, then `⌃ ⌥ ⌘` and the input-source
    /// switch left of the space bar, then the mirrored `⌘ ⌥` pair on the right. A real Mac
    /// keyboard has `⌘`/`⌥` on both sides; `⌃` and `⇧` appear only once, on the
    /// left.
    /// `↵` belongs on this row in the layouts that have no other return key
    /// (numeric and symbol pads). The letters layout keeps its `↵` at the end of
    /// the home row, so it omits it here rather than drawing two.
    static func bottomRow(modeKeys: [VirtualKey], withReturn: Bool) -> [VirtualKey] {
        let modifiers: [VirtualKey] = [
            .modifier(.control, .left),
            .modifier(.option, .left),
            .modifier(.command, .left),
            .inputSource,
            .space,
            .modifier(.command, .right),
            .modifier(.option, .right),
        ]
        return modeKeys + modifiers + (withReturn ? [.returnKey] : [])
    }

    /// Widths shared by every layout's bottom row. The space bar keeps the same
    /// width in all three layouts so switching modes never resizes it; the
    /// letters layout simply ends its row where a real keyboard's bottom row
    /// ends, instead of stretching the space bar to fill the leftover units.
    static let bottomRowWidths: [CGFloat] = [1.2, 1.2, 0.9, 0.9, 0.9, 1.2, 2.25, 0.9, 0.9]

    /// The numeric and symbol pads add `↵` at the far right, in the units the
    /// letters layout leaves empty. `↵` is the same width there as on the
    /// letters layout's home row, and the space bar stays by far the widest
    /// target on the row.
    static let bottomRowWithReturnWidths: [CGFloat] = bottomRowWidths + [SharedKeyWidth.returnKey]

    /// Widths of a shared key in every layout, in grid units. One value per key
    /// kind so tapping `123` cannot resize `⇧` or `⌫` under the finger — the
    /// same semantic key must be the same physical size everywhere.
    public enum SharedKeyWidth {
        public static let shift: CGFloat = 1.6
        public static let delete: CGFloat = 1.5
        public static let returnKey: CGFloat = 1.65
    }

    /// Letters layout: the real US-ANSI order over five rows.
    /// - row 1: `1…0 - =` with `⌫` at the right end; shift gives `! @ # $ % ^ & * ( ) _ +`;
    /// - row 2: `q…p` plus `[ ]`;
    /// - row 3: `a…l` plus `; '` with `↵` at the right end; shift gives `: "`;
    /// - row 4: one `⇧` at the left end, then `z x c v b n m , . /`; shift gives `< > ?`;
    /// - row 5: the shared bottom row.
    static let letterRows: [[VirtualKey]] = [
        (1...10).map { .digit($0 % 10) } + [.symbol("-"), .symbol("="), .delete],
        Array("qwertyuiop").map { .letter($0) } + [.symbol("["), .symbol("]")],
        Array("asdfghjkl").map { .letter($0) } + [.symbol(";"), .symbol("'"), .returnKey],
        [.shift, .letter("z"), .letter("x"), .letter("c"), .letter("v"), .letter("b"),
         .letter("n"), .letter("m"), .symbol(","), .symbol("."), .symbol("/")],
        bottomRow(modeKeys: [.mode(.numeric), .mode(.symbols)], withReturn: false),
    ]

    /// Widths in grid units. Rows 1-3 fill the budget so `⌫` and `↵` land on the
    /// right edge; row 4 stops short by the width of the right `⇧` a compact
    /// keyboard does not carry, and that space is left empty on purpose.
    static let letterRowWidths: [[CGFloat]] = [
        Array(repeating: 0.875, count: 12) + [SharedKeyWidth.delete],
        Array(repeating: 1, count: 12),
        Array(repeating: 0.95, count: 9) + [0.9, 0.9, SharedKeyWidth.returnKey],
        [SharedKeyWidth.shift, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
        bottomRowWidths,
    ]

    /// Numeric layout: a numpad block whose modifiers sit where a real keyboard
    /// puts them — `⌫` at the right end of the first row, the single `⇧` at the
    /// left of the row above the bottom, the `⌃ ⌥ ⌘ … ⌘ ⌥` cluster on the bottom
    /// row. Digits are the widest targets in the whole keyboard and the
    /// operator column is wider still, like a numpad's tall keys.
    static let numericRows: [[VirtualKey]] = [
        [.digit(7), .digit(8), .digit(9), .symbol("-"), .delete],
        [.digit(4), .digit(5), .digit(6), .symbol("+")],
        [.digit(1), .digit(2), .digit(3), .symbol(".")],
        [.shift, .digit(0), .symbol("="), .symbol(",")],
        bottomRow(modeKeys: [.mode(.letters), .mode(.symbols)], withReturn: true),
    ]

    static let numericRowWidths: [[CGFloat]] = [
        [2.625, 2.625, 2.625, 2.625, SharedKeyWidth.delete],
        [2.6, 2.6, 2.6, 4.2],
        [2.6, 2.6, 2.6, 4.2],
        [SharedKeyWidth.shift, 4.4, 2.6, 3.4],
        bottomRowWithReturnWidths,
    ]

    /// Symbol pad, reached from every layout through `#+=`. The modifiers keep
    /// exactly the same physical places as the letter layout, so the eye and the
    /// finger find `⇧`, `⌫` and the `⌘` cluster where they expect them in every
    /// mode.
    ///
    /// Contents are the US-ANSI shifted layer plus the extras a compact
    /// keyboard cannot otherwise reach; nothing is repeated inside the pad.
    /// - row 1: `! @ # $ % ^ & * ( ) _ +` with `⌫` at the right end;
    /// - row 2: brackets and braces `[ ] { } ( ) < > | \`;
    /// - row 3: operators and punctuation `- = / ? : ; ' " ~`;
    /// - row 4: one `⇧` at the left end, then maths/currency extras;
    /// - row 5: the shared bottom row.
    static let symbolRows: [[VirtualKey]] = [
        [
            .symbol("!"), .symbol("@"), .symbol("#"), .symbol("$"), .symbol("%"),
            .symbol("^"), .symbol("&"), .symbol("*"), .symbol("("), .symbol(")"),
            .symbol("_"), .symbol("+"), .delete,
        ],
        [
            .symbol("["), .symbol("]"), .symbol("{"), .symbol("}"), .symbol("<"),
            .symbol(">"), .symbol("|"), .symbol("\\"), .symbol("~"), .symbol("\u{0060}"),
        ],
        [
            .symbol("-"), .symbol("="), .symbol("/"), .symbol("?"), .symbol(":"),
            .symbol(";"), .symbol("'"), .symbol("\""), .symbol("\u{00a1}"), .symbol("\u{00bf}"),
        ],
        [
            .shift, .symbol("\u{00b1}"), .symbol("\u{00d7}"), .symbol("\u{00f7}"),
            .symbol("\u{00a7}"), .symbol("\u{00a3}"), .symbol("\u{20ac}"), .symbol("\u{00a5}"),
            .symbol("\u{00b0}"), .symbol("\u{2190}"), .symbol("\u{2192}"),
        ],
        bottomRow(modeKeys: [.mode(.letters), .mode(.numeric)], withReturn: true),
    ]

    /// Same units as the letter layout's rows 1-4, so a one-unit key is the
    /// same size in every mode; rows that hold fewer keys simply end early.
    static let symbolRowWidths: [[CGFloat]] = [
        Array(repeating: 0.875, count: 12) + [SharedKeyWidth.delete],
        Array(repeating: 1, count: 10),
        Array(repeating: 1.2, count: 10),
        [SharedKeyWidth.shift] + Array(repeating: 1, count: 10),
        bottomRowWithReturnWidths,
    ]

    // MARK: - Layout

    /// Places rows of keys between the drag handle and the bottom grip. Every
    /// mode divides the same width by the same unit budget, so keys keep their
    /// size when the layout switches.
    private func layoutRows(
        _ rows: [[VirtualKey]],
        widths: [[CGFloat]]
    ) -> [(key: VirtualKey, frame: CGRect)] {
        let top = handleRect.maxY + Self.padding
        let bottom = bounds.maxY - Self.resizeGrip - Self.padding
        let available = max(0, bottom - top)
        let rowCount = CGFloat(max(1, rows.count))
        let rowHeight = max(0, (available - Self.keyGap * (rowCount - 1)) / rowCount)
        let gridLeft = bounds.minX + Self.padding
        let gridWidth = max(0, bounds.width - Self.padding * 2)

        // One unit width shared by every row of every mode: the tightest fit
        // across all three layouts, so tapping `123` never resizes a letter key.
        let unitWidth = Self.unitWidth(fitting: gridWidth)

        var result: [(key: VirtualKey, frame: CGRect)] = []
        result.reserveCapacity(rows.reduce(0) { $0 + $1.count })

        for (rowIndex, row) in rows.enumerated() where rowIndex < widths.count {
            let rowWidths = widths[rowIndex]
            guard rowWidths.count >= row.count, !row.isEmpty else { continue }
            let units = rowWidths.prefix(row.count).reduce(0, +)
            guard units > 0 else { continue }
            // Rows start at the grid's left edge, like a real keyboard; a row
            // that does not fill the budget simply ends early.
            var x = gridLeft
            let y = top + CGFloat(rowIndex) * (rowHeight + Self.keyGap)
            for (index, key) in row.enumerated() {
                let width = unitWidth * rowWidths[index]
                result.append((key, CGRect(x: x, y: y, width: width, height: rowHeight)))
                x += width + Self.keyGap
            }
        }
        return result
    }

    /// Width of one grid unit for a given grid width: the tightest fit across
    /// every row of every layout, so all three modes give a key the same size.
    static func unitWidth(fitting gridWidth: CGFloat) -> CGFloat {
        var unit = maximumUnits > 0 ? gridWidth / maximumUnits : 0
        for (rowUnits, gaps) in rowConstraints() where rowUnits > 0 {
            unit = min(unit, max(0, (gridWidth - gaps) / rowUnits))
        }
        return unit
    }

    /// Every row of every layout, as `(totalUnits, totalGapWidth)`. Used to pick
    /// one unit width that fits every row of every mode.
    static func rowConstraints() -> [(units: CGFloat, gaps: CGFloat)] {
        var result: [(units: CGFloat, gaps: CGFloat)] = []
        for (rows, widths) in [
            (letterRows, letterRowWidths),
            (numericRows, numericRowWidths),
            (symbolRows, symbolRowWidths),
        ] {
            for (index, row) in rows.enumerated() where index < widths.count {
                let rowWidths = widths[index]
                guard rowWidths.count >= row.count, !row.isEmpty else { continue }
                let units = rowWidths.prefix(row.count).reduce(0, +)
                guard units > 0 else { continue }
                result.append((units, Self.keyGap * CGFloat(row.count - 1)))
            }
        }
        return result
    }

    /// Total units a layout row occupies, for tests and diagnostics.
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
