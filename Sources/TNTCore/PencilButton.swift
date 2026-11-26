import Foundation

public enum PencilPhysicalButton: String, Equatable, Sendable {
    /// The button on the side of the pencil body (2288 report code 01).
    case barrel
    /// The button on the top end of the pencil (2288 report code 03).
    case top
}

/// Button reports captured from Smartisan Pencil's 2288 GATT characteristic.
/// The report code identifies the physical button, not the press duration.
public enum PencilButtonEvent: Equatable, Sendable {
    case release
    case press(PencilPhysicalButton)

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
        case 0x01: self = .press(.barrel)
        case 0x03: self = .press(.top)
        default: return nil
        }
    }
}

/// Auxiliary button events delivered by characteristic 2088. The double-click
/// event belongs to the most recently reported physical button.
public enum PencilAuxiliaryButtonEvent: Equatable, Sendable {
    case clickConfirmed
    case doubleClick
    case longPressBegan
    case longPressEnded
    case other(UInt8)

    public init?(bytes: UnsafePointer<UInt8>, count: Int) {
        guard count == 1 else { return nil }
        switch bytes[0] {
        case 0x90: self = .clickConfirmed
        case 0x91: self = .doubleClick
        case 0x93: self = .longPressBegan
        case 0x94: self = .longPressEnded
        default: self = .other(bytes[0])
        }
    }
}

public enum PencilButtonGesture: String, Equatable, Sendable {
    case singleClick
    case doubleClick
    case longPress
}

public struct PencilButtonGestureEvent: Equatable, Sendable {
    public let button: PencilPhysicalButton
    public let gesture: PencilButtonGesture

    public init(button: PencilPhysicalButton, gesture: PencilButtonGesture) {
        self.button = button
        self.gesture = gesture
    }
}

/// Converts repeated presses from one physical button into single/double
/// clicks. Single clicks are delayed until the double-click interval expires.
public struct PencilButtonGestureTracker: Equatable, Sendable {
    public let doubleClickInterval: TimeInterval
    private var pendingSingleClickAt: TimeInterval?

    public init(doubleClickInterval: TimeInterval = 0.35) {
        self.doubleClickInterval = doubleClickInterval
    }

    public var hasPendingSingleClick: Bool { pendingSingleClickAt != nil }

    public mutating func handlePress(at timestamp: TimeInterval) -> [PencilButtonGesture] {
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
