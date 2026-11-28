import CoreGraphics

/// Decides, per touch report, whether the frame belongs to a floating virtual
/// panel, to the native touch pipeline, or to the compat-mode touch pipeline.
///
/// The router exists because two independent touch owners can be active at the
/// same time: the floating panels (a virtual overlay driven by our own HID
/// reports) and macOS's native touch driver (which, on macOS 27, delivers
/// `.direct` contacts and reveals the Dock on bottom-edge upward strokes). The
/// panel hit test therefore has to run **before** the native branch, and a
/// frame driven by a panel contact must not run any native side effect: on the
/// device's own 1080×720 screen the auto-shown keyboard's bottom row sits inside
/// the Dock reveal band, so feeding that contact to the edge-gesture tracker
/// would drag the Dock out instead of moving the panel.
///
/// Pure by design: the caller owns the real state (`virtualTouch` /
/// `touchSuppressedUntilRelease` in `AppModel`), passes it in, and stores the
/// state this call returns. That keeps every ordering rule unit-testable.
public enum TouchRouting {
    /// Contact currently owning a panel, mirrored from `AppModel.virtualTouch`.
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
        public var suppressedUntilRelease: Bool

        public init(owner: Owner = .none, suppressedUntilRelease: Bool = false) {
            self.owner = owner
            self.suppressedUntilRelease = suppressedUntilRelease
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

    /// What the caller should do for this report. `.panel*` cases never run a
    /// native side effect (edge gesture, pointer visibility) — that is the whole
    /// point of the enum.
    public enum Decision: Equatable, Sendable {
        /// Touch processing is off: drop the report before either normal touch pipeline.
        case ignored
        /// The owning contact is still down: drive the panel with it.
        case panelContinue(id: UInt8)
        /// A contact started on a visible panel: it now owns the whole stream.
        case panelBegin(id: UInt8, panel: VirtualPanelKind)
        /// The owning contact lifted or was lost: release it and clean up only
        /// the panel side (never the compat pipeline's suppression flag).
        case panelRelease(id: UInt8)
        /// No panel contact: the native driver handles this report.
        case native
        /// Compat pipeline is suppressed until release, and the contact is still
        /// down: drop the report.
        case suppressed
        /// The suppressed contact lifted: post its release and stop suppressing.
        case suppressedRelease
        /// Normal compat-mode touch pipeline.
        case pipeline
    }

    public static func decide(
        contacts: [Contact],
        panels: [VirtualPanelFrame],
        touchEnabled: Bool,
        nativeTouchActive: Bool,
        pipelineInProgress: Bool,
        state: State
    ) -> (decision: Decision, state: State) {
        var state = state

        // 1. Touch processing off wins over everything, including the native
        //    driver: turning the touchscreen feature off must silence revealDock.
        guard touchEnabled else {
            return (.ignored, state)
        }

        // 2. An already-owned panel contact keeps the stream, and is checked
        //    before the native branch and before the suppression flag.
        if let owner = state.owner.id {
            if contacts.contains(where: { $0.id == owner }) {
                return (.panelContinue(id: owner), state)
            }
            // Owning finger lifted or was lost. Directed cleanup: clear the owner
            // and the stale suppression flag (the panel contact never entered the
            // native or compat pipeline, so suppressing the next frame for it
            // would only swallow a subsequent panel drag). The caller must NOT
            // run `resetTouch()` here — that would also tear down the native
            // pointer/edge state a panel contact never touched.
            state.owner = .none
            state.suppressedUntilRelease = false
            return (.panelRelease(id: owner), state)
        }

        // 3. A two-finger chord including the touch origin always belongs to the
        //    origin, even if the other finger started a compat gesture first.
        //    The caller releases that gesture and turns the chord into right-click.
        if contacts.count > 1, let hit = firstTrackpadHit(contacts: contacts, panels: panels) {
            state.owner = .panel(id: hit.id, panel: .trackpad)
            return (.panelBegin(id: hit.id, panel: .trackpad), state)
        }

        // 4. A fresh contact on a visible panel takes ownership, ahead of the
        //    native driver. An in-flight compat gesture keeps its contacts
        //    (`pipelineInProgress`): hijacking a pan that already started would
        //    drop its touches mid-gesture. Extra contacts in the same frame are
        //    dropped by the caller, which is what "the panel owns the stream"
        //    means.
        if !pipelineInProgress, let hit = firstPanelHit(contacts: contacts, panels: panels) {
            state.owner = .panel(id: hit.contact.id, panel: hit.panel)
            return (.panelBegin(id: hit.contact.id, panel: hit.panel), state)
        }

        // 5. Showing a floating panel must not disable direct touch elsewhere
        //    on the screen. In particular, a keyboard shown for a text field
        //    must still let the user tap outside that field to resign focus.
        //    The same applies while the touch origin is visible.

        // 6. In native mode the HID remains nonexclusive, so macOS can handle
        //    direct touches outside the panel without synthetic mouse events
        //    (and without making the pointer visible). Compat mode owns HID.
        if nativeTouchActive {
            return (.native, state)
        }

        // 7. Compat-mode suppression, only when no panel contact is involved.
        if state.suppressedUntilRelease {
            if contacts.isEmpty {
                state.suppressedUntilRelease = false
                return (.suppressedRelease, state)
            }
            return (.suppressed, state)
        }

        return (.pipeline, state)
    }

    /// Native direct touch must keep receiving HID reports while a panel is
    /// visible. Only the compat pipeline needs exclusive capture to avoid a
    /// second copy of its synthetic mouse input.
    public static func shouldSeizeTouchScreen(
        virtualPanelVisible: Bool,
        nativeTouchActive: Bool
    ) -> Bool {
        virtualPanelVisible && !nativeTouchActive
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
