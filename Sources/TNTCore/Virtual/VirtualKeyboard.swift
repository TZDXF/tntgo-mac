import CoreGraphics
import Foundation

/// What a key press ultimately types. Kept separate from `VirtualKey` so the
/// AppKit layer never has to reason about shift or keyboard modes.
public enum VirtualKeyStroke: Equatable, Sendable {
    case text(String)
    case delete
    case returnKey
}

/// Shift and number/letter mode for the on-screen keyboard. Shift applies to a
/// single character key press, then clears; the mode toggle is sticky.
public struct VirtualKeyboardState: Equatable, Sendable {
    public private(set) var mode: VirtualKeyboardMode = .letters
    public private(set) var isShifted = false

    public init() {}

    public init(mode: VirtualKeyboardMode, isShifted: Bool) {
        self.mode = mode
        self.isShifted = isShifted
    }

    public mutating func reset() {
        self = Self()
    }

    /// Returns the stroke to type, if the key types anything at all. Keys that
    /// only change state return `nil`.
    public mutating func press(_ key: VirtualKey) -> VirtualKeyStroke? {
        switch key {
        case .mode(let next):
            mode = next
            isShifted = false
            return nil
        case .shift:
            isShifted.toggle()
            return nil
        case .delete:
            return .delete
        case .returnKey:
            return .returnKey
        case .space:
            return .text(" ")
        case .digit(let digit):
            return .text(String(digit))
        case .symbol(let symbol):
            return .text(symbol)
        case .letter(let character):
            let text = isShifted ? String(character).uppercased() : String(character)
            isShifted = false
            return .text(text)
        }
    }
}

public enum VirtualKeyboardMode: String, Equatable, Sendable {
    case letters
    case numeric
}

/// Semantic identity of a key. The AppKit layer maps these to macOS virtual
/// key codes, so the geometry here stays free of input-source assumptions.
public enum VirtualKey: Hashable, Sendable {
    case letter(Character)
    case digit(Int)
    case symbol(String)
    case shift
    case delete
    case returnKey
    case space
    case mode(VirtualKeyboardMode)
}

/// Key grid for the small on-screen keyboard. Rectangles use flipped local
/// coordinates (y down - the same axis AppKit gives a flipped view), so drawing
/// and hit testing share one definition.
public struct VirtualKeyboardLayout: Equatable, Sendable {
    public static let defaultSize = CGSize(width: 560, height: 248)
    public static let minimumHeight: CGFloat = 168
    public static let handleHeight: CGFloat = 20
    public static let resizeGrip: CGFloat = 8
    public static let padding: CGFloat = 7
    static let keyGap: CGFloat = 4

    public static var aspectRatio: CGFloat {
        defaultSize.width / defaultSize.height
    }

    public let bounds: CGRect
    public let mode: VirtualKeyboardMode
    public let isShifted: Bool

    public init(bounds: CGRect, mode: VirtualKeyboardMode, isShifted: Bool) {
        self.bounds = bounds
        self.mode = mode
        self.isShifted = isShifted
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

    /// Label shown on a key for the current shift state.
    public func label(for key: VirtualKey) -> String {
        switch key {
        case .letter(let character): return isShifted ? String(character).uppercased() : String(character)
        case .digit(let digit): return String(digit)
        case .symbol(let symbol): return symbol
        case .shift: return isShifted ? "⇧ 大写" : "⇧"
        case .delete: return "⌫"
        case .returnKey: return "↵"
        case .space: return "空格"
        case .mode(.numeric): return "123"
        case .mode(.letters): return "ABC"
        }
    }

    // MARK: - Key tables

    static let letterRows: [[VirtualKey]] = [
        Array("qwertyuiop").map { .letter($0) },
        Array("asdfghjkl").map { .letter($0) },
        [.shift, .letter("z"), .letter("x"), .letter("c"), .letter("v"), .letter("b"), .letter("n"), .letter("m"), .delete],
        [.mode(.numeric), .space, .returnKey],
    ]

    /// Row-relative key widths in grid units. Rows are measured against the
    /// widest row (ten units), so a nine-key row keeps the same key width and
    /// sits centred rather than stretching its keys to fill the grid.
    static let letterRowWidths: [[CGFloat]] = [
        Array(repeating: 1, count: 10),
        Array(repeating: 1, count: 9),
        [1.5, 1, 1, 1, 1, 1, 1, 1, 1.5],
        [2, 5, 3],
    ]

    static let numericRows: [[VirtualKey]] = [
        [.digit(7), .digit(8), .digit(9), .delete],
        [.digit(4), .digit(5), .digit(6), .symbol("-")],
        [.digit(1), .digit(2), .digit(3), .symbol("+")],
        [.mode(.letters), .digit(0), .symbol("."), .returnKey],
    ]

    static let numericRowWidths: [[CGFloat]] = Array(repeating: [1, 1, 1, 1], count: 4)

    // MARK: - Layout

    /// Places rows of keys between the drag handle and the bottom grip. All
    /// rows share one unit width so columns line up; a row with fewer units is
    /// centred instead of stretched.
    private func layoutRows(_ rows: [[VirtualKey]], widths: [[CGFloat]]) -> [(key: VirtualKey, frame: CGRect)] {
        let top = handleRect.maxY + Self.padding
        let bottom = bounds.maxY - Self.resizeGrip - Self.padding
        let available = max(0, bottom - top)
        let rowCount = CGFloat(max(1, rows.count))
        let rowHeight = max(0, (available - Self.keyGap * (rowCount - 1)) / rowCount)
        let gridLeft = bounds.minX + Self.padding
        let gridWidth = max(0, bounds.width - Self.padding * 2)

        let widestUnits = widths.reduce(0) { max($0, $1.reduce(0, +)) }
        let widestKeys = rows.map(\.count).max() ?? 1
        let unitWidth = widestUnits > 0
            ? max(0, (gridWidth - Self.keyGap * CGFloat(max(0, widestKeys - 1))) / widestUnits)
            : 0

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
