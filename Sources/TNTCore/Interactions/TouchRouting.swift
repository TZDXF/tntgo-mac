import CoreGraphics

/// Decides, per touch report, whether the frame belongs to a floating virtual
/// panel or to the native touch pipeline.
///
/// A panel takes priority so its contacts stay out of native touch handling.
/// For example, the floating keyboard's bottom row can overlap the Dock
/// reveal band. A swipe on that row belongs to the keyboard.
public enum TouchRouting {
    /// Contact currently owning a panel.
    public enum Owner: Equatable, Sendable {
        case none
        case panel(id: UInt8, panel: VirtualPanelKind)

        public var id: UInt8? {
            if case .panel(let id, _) = self { return id }
            return nil
        }
    }

    public struct State: Equatable, Sendable {
        public var owner: Owner
        public var panelAwaitingRelease: Bool

        public init(owner: Owner = .none, panelAwaitingRelease: Bool = false) {
            self.owner = owner
            self.panelAwaitingRelease = panelAwaitingRelease
        }

        public static let idle = State()
    }

    public struct Contact: Equatable, Sendable {
        public let id: UInt8
        public let point: InputPoint

        public init(id: UInt8, point: InputPoint) {
            self.id = id
            self.point = point
        }
    }

    /// The app routes only `.native` reports to the Dock and Exposé handlers.
    public enum Decision: Equatable, Sendable {
        /// The owning contact is still down: drive the panel with it.
        case panelContinue(id: UInt8)
        /// A contact started on a visible panel: it now owns the whole stream.
        case panelBegin(id: UInt8, panel: VirtualPanelKind)
        /// The owning contact lifted or was lost: release the panel gesture.
        case panelRelease(id: UInt8)
        /// Route the remaining fingers of a panel gesture away from direct touch.
        case panelDrain
        /// No panel contact: the native driver handles this report.
        case native
    }

    public static func decide(
        contacts: [Contact],
        panels: [VirtualPanelFrame],
        nativeTouchInProgress: Bool,
        state: State
    ) -> (decision: Decision, state: State) {
        var state = state

        // An already-owned panel contact keeps the stream until release.
        if let owner = state.owner.id {
            if contacts.contains(where: { $0.id == owner }) {
                return (.panelContinue(id: owner), state)
            }
            // Finish the panel gesture now and consume any remaining fingers
            // through the end of the same digitizer session.
            state.owner = .none
            state.panelAwaitingRelease = !contacts.isEmpty
            return (.panelRelease(id: owner), state)
        }

        if state.panelAwaitingRelease {
            state.panelAwaitingRelease = !contacts.isEmpty
            return (.panelDrain, state)
        }

        // A two-finger chord that includes the touch origin triggers its right-click gesture.
        if contacts.count > 1, let hit = firstTrackpadHit(contacts: contacts, panels: panels) {
            state.owner = .panel(id: hit.id, panel: .trackpad)
            return (.panelBegin(id: hit.id, panel: .trackpad), state)
        }

        // A new contact can claim a panel. An in-progress native gesture
        // keeps its route if the finger slides onto a panel.
        if !nativeTouchInProgress, let hit = firstPanelHit(contacts: contacts, panels: panels) {
            state.owner = .panel(id: hit.contact.id, panel: hit.panel)
            return (.panelBegin(id: hit.contact.id, panel: hit.panel), state)
        }

        return (.native, state)
    }

    /// The first contact whose point is inside a visible panel, plus the panel
    /// it hit — the same top-most-wins rule the panel hit tester uses.
    private static func firstPanelHit(
        contacts: [Contact],
        panels: [VirtualPanelFrame]
    ) -> (contact: Contact, panel: VirtualPanelKind)? {
        guard !panels.isEmpty else { return nil }
        let hitTesting = VirtualPanelHitTesting(frames: panels)
        for contact in contacts {
            if let panel = hitTesting.panel(at: contact.point.cgPoint) {
                return (contact, panel)
            }
        }
        return nil
    }

    private static func firstTrackpadHit(
        contacts: [Contact],
        panels: [VirtualPanelFrame]
    ) -> Contact? {
        let hitTesting = VirtualPanelHitTesting(frames: panels)
        for contact in contacts where hitTesting.panel(at: contact.point.cgPoint) == .trackpad {
            return contact
        }
        return nil
    }
}
