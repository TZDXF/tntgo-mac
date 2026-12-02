import CoreGraphics
import XCTest
@testable import TNTCore

/// The routing rules that decide, per touch report, who owns the contact: a
/// floating panel or the native macOS touch driver.
///
/// The device's own screen (1080×720) is the interesting case because the
/// auto-shown keyboard's bottom row sits inside the Dock reveal band — the
/// native edge tracker would fire on a plain panel drag. See the README section
/// 「原生模式下面板优先」.
final class TouchRoutingTests: XCTestCase {
    /// The auto-shown keyboard on the device screen, as measured in the QA run:
    /// `(240, 507, 410, 205)` on a 1080×720 display.
    private let autoKeyboard = VirtualPanelFrame(
        kind: .keyboard,
        frame: CGRect(x: 240, y: 507, width: 410, height: 205)
    )

    /// A point on the keyboard's bottom row (the space row) — inside the panel
    /// and inside the Dock's edge band (bottom 6% of the screen).
    private var bottomRowPoint: InputPoint {
        InputPoint(x: 445, y: 700)
    }

    private func decide(
        contacts: [TouchRouting.Contact],
        panels: [VirtualPanelFrame] = [],
        nativeTouchInProgress: Bool = false,
        state: TouchRouting.State = .idle
    ) -> (decision: TouchRouting.Decision, state: TouchRouting.State) {
        TouchRouting.decide(
            contacts: contacts,
            panels: panels,
            nativeTouchInProgress: nativeTouchInProgress,
            state: state
        )
    }

    // MARK: - Direct touch alongside virtual panels

    func testTouchOriginStillAllowsVirtualPanelsAndOwnedContacts() {
        let origin = VirtualPanelFrame(
            kind: .trackpad,
            frame: CGRect(x: 968, y: 608, width: 88, height: 88)
        )
        let began = decide(
            contacts: [TouchRouting.Contact(id: 2, point: InputPoint(x: 1010, y: 650))],
            panels: [origin, autoKeyboard],
        )
        XCTAssertEqual(began.decision, .panelBegin(id: 2, panel: .trackpad))

        let continued = decide(
            contacts: [TouchRouting.Contact(id: 2, point: InputPoint(x: 500, y: 300))],
            panels: [origin, autoKeyboard],
            state: began.state
        )
        XCTAssertEqual(continued.decision, .panelContinue(id: 2))

        let keyboard = decide(
            contacts: [TouchRouting.Contact(id: 3, point: bottomRowPoint)],
            panels: [origin, autoKeyboard]
        )
        XCTAssertEqual(keyboard.decision, .panelBegin(id: 3, panel: .keyboard))
    }

    func testTouchOriginAcceptsAContactJustOutsideTheVisibleRing() {
        let origin = VirtualPanelFrame(
            kind: .trackpad,
            frame: CGRect(x: 968, y: 608, width: 88, height: 88)
        )
        // The centre is (1012, 652): this is 24 pt beyond the frame's left
        // edge, but still inside the origin's circular touch slop.
        let routed = decide(
            contacts: [TouchRouting.Contact(id: 2, point: InputPoint(x: 944, y: 652))],
            panels: [origin]
        )

        XCTAssertEqual(routed.decision, .panelBegin(id: 2, panel: .trackpad))
        XCTAssertEqual(routed.state.owner, .panel(id: 2, panel: .trackpad))
    }

    func testNativeTouchKeepsItsRouteWhenItSlidesOntoTheOrigin() {
        let origin = VirtualPanelFrame(kind: .trackpad, frame: CGRect(x: 944, y: 544, width: 88, height: 88))
        let contact = TouchRouting.Contact(id: 1, point: InputPoint(x: 988, y: 588))
        let routed = decide(
            contacts: [contact], panels: [origin], nativeTouchInProgress: true
        )

        XCTAssertEqual(routed.decision, .native)
    }

    func testOriginRetainsTheWholeChordUntilAllFingersLift() {
        let origin = VirtualPanelFrame(kind: .trackpad, frame: CGRect(x: 944, y: 544, width: 88, height: 88))
        let remaining = TouchRouting.Contact(id: 2, point: InputPoint(x: 500, y: 300))
        let owner = TouchRouting.State(owner: .panel(id: 1, panel: .trackpad))

        let released = decide(contacts: [remaining], panels: [origin], state: owner)
        XCTAssertEqual(released.decision, .panelRelease(id: 1))
        let held = decide(contacts: [remaining], panels: [origin], state: released.state)
        XCTAssertEqual(held.decision, .panelDrain)
        let lifted = decide(contacts: [], panels: [origin], state: held.state)
        XCTAssertEqual(lifted.decision, .panelDrain)
        XCTAssertEqual(lifted.state, .idle)
        let next = decide(contacts: [remaining], panels: [origin], state: lifted.state)
        XCTAssertEqual(next.decision, .native)
    }

    func testTwoFingerChordWithOriginWinsEvenDuringAnotherTouchGesture() {
        let origin = VirtualPanelFrame(
            kind: .trackpad,
            frame: CGRect(x: 944, y: 544, width: 88, height: 88)
        )
        let routed = decide(
            contacts: [
                TouchRouting.Contact(id: 1, point: InputPoint(x: 300, y: 200)),
                TouchRouting.Contact(id: 2, point: InputPoint(x: 988, y: 588)),
            ],
            panels: [origin, autoKeyboard],
            nativeTouchInProgress: true
        )
        XCTAssertEqual(routed.decision, .panelBegin(id: 2, panel: .trackpad))
        XCTAssertEqual(routed.state.owner, .panel(id: 2, panel: .trackpad))
    }

    func testVisibleKeyboardDoesNotBlockTouchOutsideItsFrame() {
        let outside = TouchRouting.Contact(id: 4, point: InputPoint(x: 500, y: 300))
        let routed = decide(contacts: [outside], panels: [autoKeyboard])
        XCTAssertEqual(routed.decision, .native)
        XCTAssertEqual(routed.state, .idle)
    }

    // MARK: - Panel ownership ahead of the native driver

    func testPanelContactOwnsTheStreamBeforeTheNativeDriver() {
        let routed = decide(
            contacts: [TouchRouting.Contact(id: 1, point: bottomRowPoint)],
            panels: [autoKeyboard]
        )
        XCTAssertEqual(routed.decision, .panelBegin(id: 1, panel: .keyboard))
        XCTAssertEqual(routed.state.owner, .panel(id: 1, panel: .keyboard))
    }

    func testNoNativeSideEffectWhileThePanelOwnsTheContact() {
        // The keyboard's bottom row is inside the Dock
        // reveal band, so a panel drag must never reach the native branch. Every
        // report of the contact routes back to the panel.
        var state = TouchRouting.State(owner: .panel(id: 1, panel: .keyboard))
        for y in stride(from: 700, through: 620, by: -20) {
            let routed = decide(
                contacts: [TouchRouting.Contact(id: 1, point: InputPoint(x: 445, y: Double(y)))],
                panels: [autoKeyboard],
                state: state
            )
            XCTAssertEqual(routed.decision, .panelContinue(id: 1), "y=\(y) must stay on the panel")
            state = routed.state
        }
    }

    func testDockEdgeStrokeOutsideAVisiblePanelStaysNative() {
        // Native mode no longer seizes HID, so the system keeps direct touches
        // outside the panel and no synthetic mouse click is necessary.
        let routed = decide(
            contacts: [TouchRouting.Contact(id: 1, point: InputPoint(x: 900, y: 1400 / 2))],
            panels: [autoKeyboard]
        )
        XCTAssertEqual(routed.decision, .native)
    }

    /// Reproduction of the defect QA measured: the tracker alone fires for the
    /// keyboard's bottom row, and the router is what keeps that frame away from
    /// it. Both halves are asserted so a future edit to either side fails here.
    func testEdgeTrackerWouldFireOnTheKeyboardBottomRowWithoutPanelRouting() {
        // Raw digitizer coordinates: the bottom row is at ~0.95 of maximumY.
        var tracker = NativeTouchEdgeGestureTracker()
        let startY = UInt16(0.95 * TouchScreenReport.maximumY)   // ≈1367
        let travelledY = UInt16(Double(startY) - 0.055 * TouchScreenReport.maximumY - 20)
        XCTAssertFalse(tracker.process(contacts: [contact(x: 1300, y: startY)]))
        XCTAssertTrue(
            tracker.process(contacts: [contact(x: 1300, y: travelledY)]),
            "the raw stroke shape must still be a Dock reveal when no panel intercepts it"
        )

        // With the router in front, the identical contact never becomes native.
        let routed = decide(
            contacts: [TouchRouting.Contact(id: 1, point: bottomRowPoint)],
            panels: [autoKeyboard]
        )
        XCTAssertNotEqual(routed.decision, .native)
        XCTAssertEqual(routed.decision, .panelBegin(id: 1, panel: .keyboard))
    }

    func testLostContactReleasesThePanel() {
        // The owning finger simply disappears from the report (digitizer drop).
        let routed = decide(
            contacts: [TouchRouting.Contact(id: 7, point: InputPoint(x: 900, y: 100))],
            panels: [autoKeyboard],
            state: TouchRouting.State(owner: .panel(id: 1, panel: .keyboard))
        )
        XCTAssertEqual(routed.decision, .panelRelease(id: 1))
        XCTAssertEqual(routed.state.owner, TouchRouting.Owner.none)
    }

    func testEmptyReportWithNoOwnerIsHarmless() {
        let routed = decide(contacts: [])
        XCTAssertEqual(routed.decision, .native)
    }

    // MARK: - Helpers

    private func contact(id: UInt8 = 1, x: UInt16 = 1000, y: UInt16) -> TouchContact {
        TouchContact(id: id, tipSwitch: true, x: x, y: y)
    }
}
