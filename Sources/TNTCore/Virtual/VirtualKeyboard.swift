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
}

/// What a key press ultimately posts. Kept separate from `VirtualKey` so the
/// AppKit layer never has to reason about shift, modes or modifiers.
public enum VirtualKeyStroke: Equatable, Sendable {
    /// Layout-independent typing: a Unicode payload, no modifier flags.
    case text(String)
    /// A physical key press with the given modifier flags, used for editing
    /// keys and for every `⌘`/`⌥`/`⌃` chord.
    case key(VirtualKeyCode, VirtualModifiers)
}

/// Shift, modifier and mode state for the on-screen keyboard. Shift applies to
/// a single character; modifiers are sticky one-shots; the mode toggle is
/// sticky.
public struct VirtualKeyboardState: Equatable, Sendable {
    public private(set) var mode: VirtualKeyboardMode = .letters
    public private(set) var isShifted = false
    public private(set) var modifiers: VirtualModifiers = []

    public init() {}

    public init(
        mode: VirtualKeyboardMode,
        isShifted: Bool,
        modifiers: VirtualModifiers = []
    ) {
        self.mode = mode
        self.isShifted = isShifted
        self.modifiers = modifiers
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
        case .modifier(let modifier):
            let flag = modifier.flags
            if modifiers.contains(flag) {
                modifiers.remove(flag)
            } else {
                modifiers.insert(flag)
            }
            return nil
        case .delete:
            return editingKey(.delete)
        case .returnKey:
            return editingKey(.returnKey)
        case .space:
            return produce(typed: " ", base: " ", shift: false)
        case .digit(let digit):
            return produce(typed: Character(String(digit)), base: Character(String(digit)), shift: false)
        case .symbol(let symbol):
            guard symbol.count == 1, let character = symbol.first else { return nil }
            return produce(typed: character, base: character, shift: false)
        case .letter(let character):
            let typed = isShifted ? Character(String(character).uppercased()) : character
            return produce(typed: typed, base: Character(String(character).lowercased()), shift: isShifted)
        }
    }

    /// Prints the typed character. Without `⌘`/`⌥`/`⌃` this stays a Unicode
    /// payload so the result matches the key label regardless of the active
    /// keyboard layout; with a modifier armed it must be a real key code, or
    /// the foreground app would never see the shortcut.
    private mutating func produce(typed: Character, base: Character, shift: Bool) -> VirtualKeyStroke {
        defer {
            isShifted = false
            modifiers = []
        }
        guard !modifiers.isEmpty else { return .text(String(typed)) }
        let flags = modifiers
        guard let code = VirtualKeyCode.forCharacter(base) else {
            // No ANSI key carries this character; type it plainly rather than
            // dropping the keystroke.
            return .text(String(typed))
        }
        var chords = flags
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
public enum VirtualKey: Hashable, Sendable {
    case letter(Character)
    case digit(Int)
    case symbol(String)
    case modifier(VirtualModifier)
    case shift
    case delete
    case returnKey
    case space
    case mode(VirtualKeyboardMode)
}

/// Key grid for the small on-screen keyboard. Rectangles use flipped local
/// coordinates (y down - the same axis AppKit gives a flipped view), so drawing
/// and hit testing share one definition.
///
/// Rows are measured in grid units against a fixed `maximumUnits` budget, so
/// every mode gives a key the same physical size: a ten-key letter row and a
/// four-key numpad row share one unit width. A row with fewer units is centred
/// instead of stretched.
public struct VirtualKeyboardLayout: Equatable, Sendable {
    /// Five rows: modifiers + common punctuation, qwerty, asdf, zxcv with
    /// shift/delete, then the mode/space/return row.
    public static let defaultSize = CGSize(width: 700, height: 350)
    /// 480×260 still gives ≈38 pt wide keys, above the 44 pt touch minimum
    /// only at the default size; below this the punctuation row gets unusable.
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

    public init(
        bounds: CGRect,
        mode: VirtualKeyboardMode,
        isShifted: Bool,
        modifiers: VirtualModifiers = []
    ) {
        self.bounds = bounds
        self.mode = mode
        self.isShifted = isShifted
        self.modifiers = modifiers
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
        case .letters: return layoutRows(Self.letterRows, widths: Self.letterRowWidths)
        case .numeric: return layoutRows(Self.numericRows, widths: Self.numericRowWidths)
        case .symbols: return layoutRows(Self.symbolRows, widths: Self.symbolRowWidths)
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
        case .letter(let character): return isShifted ? String(character).uppercased() : String(character)
        case .digit(let digit): return String(digit)
        case .symbol(let symbol): return symbol
        case .modifier(let modifier): return modifier.symbol
        case .shift: return isShifted ? "⇧ 大写" : "⇧"
        case .delete: return "⌫"
        case .returnKey: return "↵"
        case .space: return "空格"
        case .mode(let mode): return mode.label
        }
    }

    /// Modifier keys, editing keys, mode keys and the space bar are drawn with
    /// the dimmer "secondary" fill so the letter grid stays visually dominant.
    public func isSecondary(_ key: VirtualKey) -> Bool {
        switch key {
        case .shift, .delete, .returnKey, .modifier, .mode, .space: return true
        case .letter, .digit, .symbol: return false
        }
    }

    public func isHighlighted(_ key: VirtualKey) -> Bool {
        switch key {
        case .shift: return isShifted
        case .modifier(let modifier): return modifiers.contains(modifier.flags)
        default: return false
        }
    }

    // MARK: - Key tables

    static let letterRows: [[VirtualKey]] = [
        [
            .modifier(.command), .modifier(.option), .modifier(.control), .shift,
            .symbol(","), .symbol("."), .symbol("?"), .symbol("!"), .symbol("'"),
            .symbol("-"), .symbol("\""), .symbol("("), .symbol(")"),
        ],
        Array("qwertyuiop").map { .letter($0) },
        Array("asdfghjkl").map { .letter($0) },
        [.shift, .letter("z"), .letter("x"), .letter("c"), .letter("v"), .letter("b"),
         .letter("n"), .letter("m"), .shift, .delete],
        // The current mode has no key of its own: switching to the mode you are
        // already in would do nothing, so the two remaining layouts get the space.
        [.mode(.numeric), .mode(.symbols), .space, .returnKey],
    ]

    /// Row-relative key widths in grid units.
    static let letterRowWidths: [[CGFloat]] = [
        [0.9, 0.9, 0.9, 0.9, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8],
        Array(repeating: 1, count: 10),
        Array(repeating: 1, count: 9),
        [1.4, 1, 1, 1, 1, 1, 1, 1, 1.4, 1.4],
        [1.2, 1.2, 5.4, 2.5],
    ]

    static let numericRows: [[VirtualKey]] = [
        [.modifier(.command), .modifier(.option), .modifier(.control), .shift, .delete],
        [.digit(7), .digit(8), .digit(9), .symbol("-")],
        [.digit(4), .digit(5), .digit(6), .symbol("+")],
        [.digit(1), .digit(2), .digit(3), .symbol(".")],
        [.mode(.letters), .mode(.symbols), .digit(0), .space, .returnKey],
    ]

    /// The numpad fills the same grid width as the letter rows, so digit keys
    /// are the widest and easiest targets in the whole keyboard.
    static let numericRowWidths: [[CGFloat]] = [
        [2.0, 2.0, 2.0, 2.0, 4.0],
        [2.6, 2.6, 2.6, 4.2],
        [2.6, 2.6, 2.6, 4.2],
        [2.6, 2.6, 2.6, 4.2],
        [1.4, 1.4, 1.6, 3.1, 2.5],
    ]

    /// Bracket / operator / punctuation pad, reached from every layout through
    /// the `#+=` key.
    static let symbolRows: [[VirtualKey]] = [
        [
            .modifier(.command), .modifier(.option), .modifier(.control), .shift,
            .symbol("~"), .symbol("_"), .symbol("+"), .symbol("="), .symbol("|"),
            .symbol("\\"), .delete,
        ],
        [.symbol("["), .symbol("]"), .symbol("{"), .symbol("}"), .symbol("("),
         .symbol(")"), .symbol("<"), .symbol(">"), .symbol("&")],
        [.symbol("/"), .symbol("*"), .symbol("%"), .symbol("$"), .symbol("#"),
         .symbol("@"), .symbol("^"), .symbol(":"), .symbol(";")],
        [.symbol("."), .symbol(","), .symbol("?"), .symbol("!"), .symbol("'"),
         .symbol("\""), .symbol("-"), .symbol("`")],
        [.mode(.numeric), .mode(.letters), .space, .returnKey],
    ]

    static let symbolRowWidths: [[CGFloat]] = [
        [0.9, 0.9, 0.9, 0.9, 0.8, 0.8, 0.8, 0.8, 0.8, 0.8, 1.4],
        Array(repeating: 1, count: 9),
        Array(repeating: 1, count: 9),
        Array(repeating: 1, count: 8),
        [1.2, 1.2, 5.4, 2.5],
    ]

    // MARK: - Layout

    /// Places rows of keys between the drag handle and the bottom grip. Every
    /// mode divides the same width by the same unit budget, so keys keep their
    /// size when the layout switches.
    private func layoutRows(_ rows: [[VirtualKey]], widths: [[CGFloat]]) -> [(key: VirtualKey, frame: CGRect)] {
        let top = handleRect.maxY + Self.padding
        let bottom = bounds.maxY - Self.resizeGrip - Self.padding
        let available = max(0, bottom - top)
        let rowCount = CGFloat(max(1, rows.count))
        let rowHeight = max(0, (available - Self.keyGap * (rowCount - 1)) / rowCount)
        let gridLeft = bounds.minX + Self.padding
        let gridWidth = max(0, bounds.width - Self.padding * 2)

        // One unit width for every row and every mode: take the tightest
        // constraint any row imposes, so switching layouts never changes a
        // key's size.
        var unitWidth = Self.maximumUnits > 0 ? gridWidth / Self.maximumUnits : 0
        for (rowIndex, row) in rows.enumerated() where rowIndex < widths.count {
            let rowWidths = widths[rowIndex]
            guard rowWidths.count >= row.count, !row.isEmpty else { continue }
            let units = rowWidths.prefix(row.count).reduce(0, +)
            guard units > 0 else { continue }
            let gaps = Self.keyGap * CGFloat(row.count - 1)
            unitWidth = min(unitWidth, max(0, (gridWidth - gaps) / units))
        }

        var result: [(key: VirtualKey, frame: CGRect)] = []
        result.reserveCapacity(rows.reduce(0) { $0 + $1.count })

        for (rowIndex, row) in rows.enumerated() where rowIndex < widths.count {
            let rowWidths = widths[rowIndex]
            guard rowWidths.count >= row.count, !row.isEmpty else { continue }
            let units = rowWidths.prefix(row.count).reduce(0, +)
            guard units > 0 else { continue }
            let gaps = Self.keyGap * CGFloat(row.count - 1)
            let rowWidth = unitWidth * units + gaps
            var x = gridLeft + max(0, (gridWidth - rowWidth) / 2)
            let y = top + CGFloat(rowIndex) * (rowHeight + Self.keyGap)
            for (index, key) in row.enumerated() {
                let width = unitWidth * rowWidths[index]
                result.append((key, CGRect(x: x, y: y, width: width, height: rowHeight)))
                x += width + Self.keyGap
            }
        }
        return result
    }
}
