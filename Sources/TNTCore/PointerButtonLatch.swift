import Foundation

/// Thread-safe latch fed by the read-only pointer monitor and consulted by the
/// hover-repair filter tap. Keeping this separate lets hover repair recognise a
/// real held button without adding mouse-down/up events to its filtering mask,
/// which can disturb multi-click sequences in third-party apps.
public final class PointerButtonLatch: @unchecked Sendable {
    public enum Button: Hashable, Sendable {
        case left
        case right
        case other
    }

    private let lock = NSLock()
    private var downButtons: Set<Button> = []

    public init() {}

    public func set(_ button: Button, down: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if down {
            downButtons.insert(button)
        } else {
            downButtons.remove(button)
        }
    }

    public var anyButtonDown: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !downButtons.isEmpty
    }

    public func isDown(_ button: Button) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return downButtons.contains(button)
    }

    public func reset() {
        lock.lock()
        downButtons.removeAll()
        lock.unlock()
    }
}
