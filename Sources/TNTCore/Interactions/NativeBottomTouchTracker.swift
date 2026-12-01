import Foundation

/// Mirrors the Dext's reserved bottom-edge session. WindowServer never receives
/// these contacts, so the main app supplies a tap when the session did not move
/// far enough to become a Dock reveal or another drag.
public struct NativeBottomTouchTracker: Sendable {
    public struct Sample: Sendable {
        public let contact: TouchContact
        public let point: InputPoint

        public init(contact: TouchContact, point: InputPoint) {
            self.contact = contact
            self.point = point
        }
    }

    private var sessionStarted = false
    private var tap: (id: UInt8, origin: InputPoint, last: InputPoint, travel: Double)?
    public private(set) var isReserved = false

    public init() {}

    /// Returns a tap location only on the release frame of an unmoved bottom
    /// contact. `nil` means either an ongoing report or no compatibility tap.
    public mutating func process(samples: [Sample]) -> InputPoint? {
        guard !samples.isEmpty else {
            defer { reset() }
            guard let tap, tap.travel < 14 else { return nil }
            return tap.last
        }

        if !sessionStarted {
            sessionStarted = true
            if samples.count == 1, let sample = samples.first,
               Double(sample.contact.y) / TouchScreenReport.maximumY >= 0.94 {
                isReserved = true
                tap = (sample.contact.id, sample.point, sample.point, 0)
            }
        }

        guard samples.count == 1, let sample = samples.first, tap?.id == sample.contact.id else {
            tap = nil
            return nil
        }
        let distance = (sample.point - tap!.origin).length
        tap = (sample.contact.id, tap!.origin, sample.point, max(tap!.travel, distance))
        return nil
    }

    public mutating func reset() {
        sessionStarted = false
        tap = nil
        isReserved = false
    }
}
