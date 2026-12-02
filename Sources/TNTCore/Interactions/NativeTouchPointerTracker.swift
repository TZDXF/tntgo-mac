import Foundation

/// Pointer events for system surfaces that need mouse input alongside native touch.
public enum TouchAction: Equatable, Sendable {
    case tap(InputPoint, clickCount: Int)
    case directDragStarted(InputPoint)
    case directDragChanged(InputPoint)
    case directDragEnded(InputPoint)
}

/// Emits mouse actions for a single native contact where the caller supplies
/// a compatibility route. The route is fixed at the start of the session.
public struct NativeTouchPointerTracker<Target: Sendable>: Sendable {
    public struct Sample: Sendable {
        public let contact: TouchContact
        public let point: InputPoint

        public init(contact: TouchContact, point: InputPoint) {
            self.contact = contact
            self.point = point
        }
    }

    public enum Interaction: Sendable {
        case tapOnly
        case tapAndDrag(maximumTapDuration: TimeInterval)
    }

    public struct Output: Sendable {
        public let target: Target
        public let actions: [TouchAction]
    }

    private struct Candidate: Sendable {
        let id: UInt8
        let origin: InputPoint
        let target: Target
        let interaction: Interaction
        let startedAt: TimeInterval
        var last: InputPoint
        var dragging = false

        func endDrag() -> Output? {
            guard dragging else { return nil }
            return Output(target: target, actions: [.directDragEnded(last)])
        }
    }

    private var sessionStarted = false
    private var candidate: Candidate?

    public init() {}

    public var activeTarget: Target? { candidate?.target }

    public mutating func process(
        samples: [Sample],
        timestamp: TimeInterval,
        routeForStart: (Sample) -> (target: Target, interaction: Interaction)?
    ) -> Output? {
        guard !samples.isEmpty else {
            defer { reset() }
            guard let candidate else { return nil }
            if let end = candidate.endDrag() { return end }
            if case .tapAndDrag(let maximumDuration) = candidate.interaction,
               timestamp - candidate.startedAt > maximumDuration { return nil }
            return Output(target: candidate.target, actions: [.tap(candidate.last, clickCount: 1)])
        }

        if !sessionStarted {
            sessionStarted = true
            if samples.count == 1, let sample = samples.first,
               let route = routeForStart(sample) {
                candidate = Candidate(
                    id: sample.contact.id, origin: sample.point, target: route.target,
                    interaction: route.interaction, startedAt: timestamp, last: sample.point
                )
            }
        }

        guard let current = candidate else { return nil }
        guard samples.count == 1, let sample = samples.first, current.id == sample.contact.id else {
            candidate = nil
            return current.endDrag()
        }
        guard sample.point != current.last else { return nil }
        candidate?.last = sample.point

        if current.dragging {
            return Output(target: current.target, actions: [.directDragChanged(sample.point)])
        }
        if (sample.point - current.origin).length >= 14 {
            guard case .tapAndDrag = current.interaction else {
                candidate = nil
                return nil
            }
            candidate?.dragging = true
            return Output(target: current.target, actions: [
                .directDragStarted(current.origin), .directDragChanged(sample.point),
            ])
        }
        return nil
    }

    public mutating func reset() {
        sessionStarted = false
        candidate = nil
    }
}
