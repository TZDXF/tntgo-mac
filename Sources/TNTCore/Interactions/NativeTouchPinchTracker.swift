import Foundation

/// Adds trackpad-style pinches alongside the system's direct touch stream.
/// Each report contains the full set of active touchscreen contacts.
public struct NativeTouchPinchTracker: Sendable {
    public enum Action: Equatable, Sendable {
        case magnify(Double, phase: GesturePhase, location: InputPoint)
        case system(SystemAction)
    }

    private struct Candidate: Sendable {
        let contacts: [TouchRouting.Contact]
        let center: InputPoint
        let radius: Double
        let startedAt: TimeInterval
    }

    private struct Magnification: Sendable {
        let ids: [UInt8]
        let location: InputPoint
        var radius: Double
    }

    private var candidate: Candidate?
    private var magnification: Magnification?
    private var maximumCount = 0
    private var waitForRelease = false

    public init() {}

    public mutating func reset(suppressUntilRelease: Bool = false) -> Action? {
        let end = magnification.map { Action.magnify(0, phase: .ended, location: $0.location) }
        self = Self()
        waitForRelease = suppressUntilRelease
        return end
    }

    public mutating func process(
        contacts: [TouchRouting.Contact],
        timestamp: TimeInterval,
        zoomEnabled: Bool,
        systemPinchEnabled: Bool
    ) -> [Action] {
        guard !contacts.isEmpty else {
            return reset().map { [$0] } ?? []
        }
        guard !waitForRelease else { return [] }

        let count = contacts.count
        maximumCount = max(maximumCount, count)
        let sorted = contacts.sorted { $0.id < $1.id }
        let ids = sorted.map(\.id)

        if var zoom = magnification {
            guard zoomEnabled, ids == zoom.ids else {
                return reset(suppressUntilRelease: true).map { [$0] } ?? []
            }
            let radius = (sorted[0].point - sorted[1].point).length / 2
            let delta = (max(radius, 1) - max(zoom.radius, 1)) / max(zoom.radius, 1)
            guard abs(delta) >= 0.001 else { return [] }
            zoom.radius = radius
            magnification = zoom
            return [.magnify(delta, phase: .changed, location: zoom.location)]
        }

        // A partial lift cannot turn a four-finger attempt into a two-finger zoom.
        guard count == maximumCount, Set(ids).count == count,
              (count == 2 && zoomEnabled) || (count == 4 && systemPinchEnabled) else {
            candidate = nil
            return []
        }

        let center = centroid(sorted.map(\.point))
        let radii = sorted.map { ($0.point - center).length }
        let radius = radii.reduce(0, +) / Double(count)
        guard let start = candidate, start.contacts.map(\.id) == ids else {
            candidate = Candidate(contacts: sorted, center: center, radius: radius, startedAt: timestamp)
            return []
        }

        // Fingers land one at a time. Give a four-finger chord time to form
        // before a change in its first two contacts can start a zoom.
        guard timestamp - start.startedAt >= 0.09 else { return [] }
        let change = radius - start.radius
        let translation = (center - start.center).length

        if count == 2 {
            guard start.radius >= 4, abs(change) >= max(6, start.radius * 0.07),
                  abs(change) * 2 > translation else { return [] }
            magnification = Magnification(ids: ids, location: start.center, radius: radius)
            candidate = nil
            return [
                .magnify(0, phase: .began, location: start.center),
                .magnify(max(radius, 1) / start.radius - 1, phase: .changed, location: start.center),
            ]
        }

        guard abs(change) >= max(15, start.radius * 0.16),
              abs(change) * 2 > translation else { return [] }
        // Require three fingers to move in the same radial direction. A stray
        // finger walking away from the other three also changes their mean span.
        let agreeingFingers = zip(sorted, start.contacts).filter { current, initial in
            let radial = initial.point - start.center
            let movement = current.point - initial.point
            let radialChange = (movement.x * radial.x + movement.y * radial.y) / max(radial.length, 1)
            return change > 0 ? radialChange >= 4 : radialChange <= -4
        }
        guard agreeingFingers.count >= 3 else { return [] }
        waitForRelease = true
        candidate = nil
        return [.system(change < 0 ? .launchpad : .showDesktop)]
    }
}
