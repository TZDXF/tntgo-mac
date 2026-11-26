import Foundation

/// Button reports captured from Smartisan Pencil's 2288 GATT characteristic.
///
/// A short press is reported as `2C 02 01 01 01` followed by an all-zero
/// release report. A long press uses `03` in the same position and is also
/// acknowledged by characteristic 2088 with `90`.
public enum PencilButtonEvent: Equatable, Sendable {
    case release
    case shortPress
    case longPress

    public init?(bytes: UnsafePointer<UInt8>, count: Int) {
        guard count >= 20 else { return nil }
        if (0..<20).allSatisfy({ bytes[$0] == 0 }) {
            self = .release
            return
        }
        guard bytes[0] == 0x2C,
              bytes[1] == 0x02,
              bytes[2] == 0x01,
              bytes[3] == 0x01,
              (5..<20).allSatisfy({ bytes[$0] == 0 }) else { return nil }
        switch bytes[4] {
        case 0x01: self = .shortPress
        case 0x03: self = .longPress
        default: return nil
        }
    }
}

public enum PencilButtonGesture: String, Equatable, Sendable {
    case singleClick
    case doubleClick
    case longPress
}

/// Converts short-press reports into single/double clicks. Single clicks are
/// deliberately delayed until the double-click interval expires.
public struct PencilButtonGestureTracker: Equatable, Sendable {
    public let doubleClickInterval: TimeInterval
    private var pendingSingleClickAt: TimeInterval?

    public init(doubleClickInterval: TimeInterval = 0.35) {
        self.doubleClickInterval = doubleClickInterval
    }

    public var hasPendingSingleClick: Bool { pendingSingleClickAt != nil }

    public mutating func handleShortPress(at timestamp: TimeInterval) -> [PencilButtonGesture] {
        if let pending = pendingSingleClickAt {
            if timestamp >= pending, timestamp - pending <= doubleClickInterval {
                pendingSingleClickAt = nil
                return [.doubleClick]
            }
            pendingSingleClickAt = timestamp
            return [.singleClick]
        }
        pendingSingleClickAt = timestamp
        return []
    }

    public mutating func handleLongPress() -> [PencilButtonGesture] {
        pendingSingleClickAt = nil
        return [.longPress]
    }

    public mutating func expirePendingSingleClick(at timestamp: TimeInterval) -> [PencilButtonGesture] {
        guard let pending = pendingSingleClickAt,
              timestamp >= pending + doubleClickInterval else { return [] }
        pendingSingleClickAt = nil
        return [.singleClick]
    }

    public mutating func reset() {
        pendingSingleClickAt = nil
    }
}
