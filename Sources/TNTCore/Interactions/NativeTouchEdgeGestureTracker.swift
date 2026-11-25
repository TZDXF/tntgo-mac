import Foundation

/// Recognizes an upward single-finger stroke that begins at the bottom edge.
/// External USB digitizers cannot report contacts outside the active display,
/// so WindowServer may not recognize its own edge gesture for a hidden Dock.
public struct NativeTouchEdgeGestureTracker {
    private var start: (id: UInt8, x: UInt16, y: UInt16)?
    private var completed = false

    public init() {}

    public mutating func process(contacts: [TouchContact]) -> Bool {
        guard !contacts.isEmpty else {
            reset()
            return false
        }
        guard !completed, contacts.count == 1, let contact = contacts.first else {
            start = nil
            completed = true
            return false
        }
        guard let start else {
            self.start = (contact.id, contact.x, contact.y)
            return false
        }
        guard start.id == contact.id else {
            self.start = (contact.id, contact.x, contact.y)
            return false
        }

        let startY = Double(start.y) / TouchScreenReport.maximumY
        let upwardTravel = Double(start.y) - Double(contact.y)
        let horizontalTravel = abs(Double(start.x) - Double(contact.x))
        let minimumTravel = TouchScreenReport.maximumY * 0.055
        let maximumHorizontalTravel = TouchScreenReport.maximumX * 0.12

        guard startY >= 0.94 else {
            self.start = nil
            completed = true
            return false
        }
        guard upwardTravel >= minimumTravel,
              horizontalTravel <= maximumHorizontalTravel else { return false }

        self.start = nil
        completed = true
        return true
    }

    public mutating func reset() {
        start = nil
        completed = false
    }
}
