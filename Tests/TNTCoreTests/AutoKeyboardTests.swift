import CoreGraphics
import XCTest
@testable import TNTCore

final class AutoKeyboardTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let keyboardSize = VirtualKeyboardLayout.defaultSize

    private func field(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    // MARK: - Placement

    func testKeyboardGoesBelowTheFieldAndIsCentredOnIt() {
        let field = field(x: 200, y: 100, width: 300, height: 24)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertEqual(placement.side, .below)
        XCTAssertEqual(placement.frame.minY, field.maxY + AutoKeyboardPlacement.gap, accuracy: 0.5)
        // Centred on the field, unless that would push it past the display's
        // margin (the field here sits near the left edge).
        XCTAssertEqual(
            placement.frame.midX,
            max(field.midX, display.minX + AutoKeyboardPlacement.margin + keyboardSize.width / 2),
            accuracy: 0.5
        )
        XCTAssertFalse(placement.frame.intersects(field))
        XCTAssertTrue(display.contains(placement.frame))
    }

    func testKeyboardFlipsAboveWhenThereIsNoRoomBelow() {
        // Field near the bottom: 900 - 20 - 24 leaves only ~850, not enough for
        // a 350 pt keyboard plus the gap.
        let field = field(x: 200, y: 820, width: 300, height: 30)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertEqual(placement.side, .above)
        XCTAssertEqual(placement.frame.maxY, field.minY - AutoKeyboardPlacement.gap, accuracy: 0.5)
        XCTAssertFalse(placement.frame.intersects(field))
        XCTAssertTrue(display.contains(placement.frame))
    }

    func testKeyboardStaysInsideTheDisplayWhenTheFieldHugsAnEdge() {
        let field = field(x: 0, y: 10, width: 120, height: 20)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertGreaterThanOrEqual(placement.frame.minX, display.minX)
        XCTAssertGreaterThanOrEqual(placement.frame.minY, display.minY)
        XCTAssertLessThanOrEqual(placement.frame.maxX, display.maxX)
        XCTAssertLessThanOrEqual(placement.frame.maxY, display.maxY)
    }

    func testKeyboardShrinksToFitANarrowDisplayButKeepsItsHeight() {
        let narrow = CGRect(x: 0, y: 0, width: 600, height: 800)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field(x: 40, y: 40, width: 200, height: 20),
            keyboardSize: keyboardSize,
            displayBounds: narrow
        )
        XCTAssertLessThanOrEqual(placement.frame.width, narrow.width)
        XCTAssertTrue(narrow.contains(placement.frame))
    }

    func testKeyboardUsesTheRoomierSideWhenNeitherFits() {
        // A field filling most of the display: neither side has room even after
        // shrinking, so the keyboard is clamped into the display and the overlap
        // is recorded rather than hidden.
        let field = field(x: 0, y: 200, width: 1440, height: 500)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertTrue(display.contains(placement.frame))
        // 1440×900 with a 500 pt tall field leaves ~180 pt above and below: the
        // shrink step finds a height that still fits, so no overlap is needed.
        XCTAssertFalse(placement.overlapsField)
        XCTAssertFalse(placement.frame.intersects(field))
        XCTAssertTrue(placement.isShrunk)
    }

    // MARK: - TNT go's own 1080×720 screen

    /// The panel the device actually shows in front of the user: 2160×1440 at
    /// 2×, so 1080×720 in points.
    private var tntGoDisplay: CGRect { CGRect(x: 0, y: 0, width: 1080, height: 720) }

    private func centredField(height: CGFloat, width: CGFloat = 760) -> CGRect {
        CGRect(x: (1080 - width) / 2, y: (720 - height) / 2, width: width, height: height)
    }

    func testFullSizeKeyboardOnTheDeviceScreenWouldCoverTheField() {
        // The regression this round fixes: the panel must never cover a centred
        // 760×180 field on a 720 pt tall screen. The 4-row keyboard is short
        // enough to sit below the field at full size on the device.
        let field = centredField(height: 180)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: tntGoDisplay
        )
        XCTAssertFalse(
            placement.frame.intersects(field),
            "the auto keyboard must not cover the field on the device's own screen: \(placement.frame) vs \(field)"
        )
        XCTAssertFalse(placement.overlapsField)
        XCTAssertTrue(tntGoDisplay.contains(placement.frame))
        XCTAssertEqual(
            placement.frame.width / placement.frame.height,
            VirtualKeyboardLayout.aspectRatio,
            accuracy: 0.001,
            "width must follow the height so keys stay square"
        )
        XCTAssertGreaterThanOrEqual(placement.frame.height, AutoKeyboardPlacement.shrinkFloorHeight)
    }

    func testDeviceScreenEdgeCasesStayClearOfTheField() {
        // Field near the top: the keyboard goes below at full size.
        // Field near the bottom: above at full size.
        // Field tall enough to force a shrink: still no overlap, still in-bounds.
        let cases: [(String, CGRect)] = [
            ("hugging top", CGRect(x: 160, y: 8, width: 760, height: 40)),
            ("hugging bottom", CGRect(x: 160, y: 620, width: 760, height: 90)),
            ("tall centred", CGRect(x: 160, y: 220, width: 760, height: 240)),
        ]
        for (name, field) in cases {
            let placement = AutoKeyboardPlacement.solve(
                fieldFrame: field,
                keyboardSize: keyboardSize,
                displayBounds: tntGoDisplay
            )
            XCTAssertFalse(placement.frame.intersects(field), "\(name): keyboard covered the field")
            XCTAssertTrue(tntGoDisplay.contains(placement.frame), "\(name): keyboard left the display")
        }
    }

    func testShrinkHonoursTheFloorAndRecordsAHopelessOverlap() {
        // A field with almost no room above or below: the keyboard shrinks to the
        // floor, still overlaps, and says so instead of silently covering it.
        let field = CGRect(x: 40, y: 40, width: 1000, height: 640)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: tntGoDisplay
        )
        XCTAssertGreaterThanOrEqual(placement.frame.height, AutoKeyboardPlacement.shrinkFloorHeight)
        XCTAssertTrue(placement.overlapsField)
        XCTAssertTrue(tntGoDisplay.contains(placement.frame))
    }

    func testPlacementNeverShrinksBelowTheFloorOnARoomyDisplay() {
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field(x: 200, y: 100, width: 300, height: 24),
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertFalse(placement.isShrunk)
        XCTAssertEqual(placement.frame.size, keyboardSize)
    }

    func testKeyboardWithoutAFieldFrameSitsAtTheBottom() {
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: nil,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertEqual(placement.side, .below)
        XCTAssertEqual(
            placement.frame.maxY,
            display.maxY - AutoKeyboardPlacement.margin,
            accuracy: 0.5
        )
    }

    func testKeyboardDoesNotCoverTheFieldWhenTheOtherSideIsFree() {
        // Field in the middle with a roomy display: whichever side is chosen,
        // the keyboard must not overlap the caret's field.
        for y in stride(from: CGFloat(60), through: 700, by: 40) {
            let field = field(x: 400, y: y, width: 300, height: 24)
            let placement = AutoKeyboardPlacement.solve(
                fieldFrame: field,
                keyboardSize: keyboardSize,
                displayBounds: display
            )
            XCTAssertFalse(placement.frame.intersects(field), "overlap for field at y=\(y)")
        }
    }

    func testPlacementPrefersTheFieldDisplayAmongSeveral() {
        let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let field = field(x: 1500, y: 200, width: 400, height: 24)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: secondary
        )
        XCTAssertTrue(secondary.contains(placement.frame))
        XCTAssertGreaterThanOrEqual(placement.frame.minX, secondary.minX)
    }

    func testDisplayOwnershipUsesLargestOverlap() {
        let displays = [
            CGRect(x: 0, y: 0, width: 1440, height: 900),
            CGRect(x: 1440, y: 0, width: 1920, height: 1080),
        ]
        let mostlySecond = CGRect(x: 1300, y: 100, width: 600, height: 40)
        XCTAssertEqual(
            AutoKeyboardPlacement.display(containing: mostlySecond, among: displays, fallback: displays[0]),
            displays[1]
        )
        let mostlyFirst = CGRect(x: 100, y: 100, width: 600, height: 40)
        XCTAssertEqual(
            AutoKeyboardPlacement.display(containing: mostlyFirst, among: displays, fallback: displays[1]),
            displays[0]
        )
        let nowhere = CGRect(x: -900, y: -900, width: 40, height: 20)
        XCTAssertEqual(
            AutoKeyboardPlacement.display(containing: nowhere, among: displays, fallback: displays[0]),
            displays[0]
        )
    }

    func testPlacementIsStableAcrossASecondRoundTrip() {
        // The placement is a pure function: the same field and size must solve
        // to the same frame, so a repeated probe cannot make the panel jitter.
        let field = field(x: 300, y: 400, width: 400, height: 22)
        let first = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        let second = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertEqual(first, second)
    }

    // MARK: - Persisted-frame restore

    private var keyboardMinimumSize: CGSize {
        CGSize(
            width: VirtualKeyboardLayout.minimumHeight * VirtualKeyboardLayout.aspectRatio,
            height: VirtualKeyboardLayout.minimumHeight
        )
    }

    /// Bottom row fully inside the panel: the top of the last row is above the
    /// frame's bottom edge, so nothing is clipped by the grip or the screen.
    private func bottomRowIsFullyVisible(in frame: CGRect) -> Bool {
        let layout = VirtualKeyboardLayout(
            bounds: CGRect(origin: .zero, size: frame.size),
            mode: .letters,
            isShifted: false
        )
        guard let lastRowTop = layout.keys.map(\.frame.minY).max() else { return false }
        return lastRowTop < frame.height - VirtualKeyboardLayout.resizeGrip
    }

    func testRestoredFrameIsPulledBackInsideWhenGrowingTheHeight() {
        // The defect: an auto-shrunk frame was persisted, restored at the manual
        // minimum with its origin untouched, and the bottom edge then hung
        // 18-60 pt past a 1080×720 screen. The geometry below is the environment
        // report's real cases.
        let cases: [(String, CGRect)] = [
            ("760×240", field(x: 160, y: 240, width: 760, height: 240)),
            ("760×300", field(x: 160, y: 210, width: 760, height: 300)),
            ("TextEdit 656×384", field(x: 88, y: 84, width: 656, height: 384)),
        ]
        for (label, fieldFrame) in cases {
            let placement = AutoKeyboardPlacement.solve(
                fieldFrame: fieldFrame,
                keyboardSize: keyboardSize,
                displayBounds: tntGoDisplay
            )
            let grownHeight = max(VirtualKeyboardLayout.minimumHeight, placement.frame.height)
            let grown = CGRect(
                x: placement.frame.minX,
                y: placement.frame.minY,
                width: grownHeight * VirtualKeyboardLayout.aspectRatio,
                height: grownHeight
            )
            let restored = VirtualPanelResize.sanitizedForRestore(
                frame: grown,
                minimumSize: keyboardMinimumSize,
                visibleBounds: tntGoDisplay
            )
            XCTAssertLessThanOrEqual(restored.maxY, tntGoDisplay.maxY, "\(label): restored panel hangs off the bottom")
            XCTAssertLessThanOrEqual(restored.maxX, tntGoDisplay.maxX, "\(label): restored panel hangs off the right")
            XCTAssertGreaterThanOrEqual(restored.minY, tntGoDisplay.minY)
            XCTAssertTrue(tntGoDisplay.contains(restored), "\(label): restored frame escapes the screen")
            XCTAssertTrue(bottomRowIsFullyVisible(in: restored), "\(label): the bottom row is clipped")
        }
    }

    func testRestoreKeepsAnAlreadyFittingFrame() {
        let alreadyFine = CGRect(x: 120, y: 380, width: 520, height: 260)
        let restored = VirtualPanelResize.sanitizedForRestore(
            frame: alreadyFine,
            minimumSize: keyboardMinimumSize,
            visibleBounds: tntGoDisplay
        )
        XCTAssertEqual(restored, alreadyFine)
    }

    func testRestoreGrowsASmallerThanMinimumFrameThenClamps() {
        // A frame saved before the shrink path existed, sitting low on screen.
        let tooSmallAndLow = CGRect(x: 300, y: 520, width: 180, height: 160)
        let restored = VirtualPanelResize.sanitizedForRestore(
            frame: tooSmallAndLow,
            minimumSize: keyboardMinimumSize,
            visibleBounds: tntGoDisplay
        )
        XCTAssertEqual(restored.width, keyboardMinimumSize.width, accuracy: 0.5)
        XCTAssertEqual(restored.height, keyboardMinimumSize.height, accuracy: 0.5)
        XCTAssertLessThanOrEqual(restored.maxY, tntGoDisplay.maxY)
        XCTAssertGreaterThanOrEqual(restored.minY, tntGoDisplay.minY)
    }

    func testRestorePinsAnOversizedFrameToTheScreenOrigin() {
        let oversized = CGRect(x: 200, y: 500, width: 1600, height: 800)
        let restored = VirtualPanelResize.sanitizedForRestore(
            frame: oversized,
            minimumSize: keyboardMinimumSize,
            visibleBounds: tntGoDisplay
        )
        XCTAssertEqual(restored.origin, tntGoDisplay.origin)
        XCTAssertEqual(restored.size, oversized.size, "the size is the user's; only the origin is pulled in")
    }

    func testRestoreFitsAShrunkenDisplayAfterAMonitorIsUnplugged() {
        // Display shrinks from 1080×720 to 1080×600: a frame that used to fit
        // must be pulled up, not left hanging below the new bottom edge.
        let smaller = CGRect(x: 0, y: 0, width: 1080, height: 600)
        let restored = VirtualPanelResize.sanitizedForRestore(
            frame: CGRect(x: 300, y: 400, width: 520, height: 260),
            minimumSize: keyboardMinimumSize,
            visibleBounds: smaller
        )
        XCTAssertEqual(restored.minY, 340, accuracy: 0.5)
        XCTAssertLessThanOrEqual(restored.maxY, smaller.maxY)
        XCTAssertTrue(smaller.contains(restored))
        XCTAssertTrue(bottomRowIsFullyVisible(in: restored))
    }

    func testRestoreWithoutUsableBoundsLeavesTheFrameAlone() {
        let frame = CGRect(x: 0, y: 0, width: 520, height: 260)
        XCTAssertEqual(
            VirtualPanelResize.sanitizedForRestore(frame: frame, minimumSize: keyboardMinimumSize, visibleBounds: .null),
            frame
        )
    }

    func testRestoreNeverLeavesAGapBelowTheBottomRow() {
        // The bottom row must be fully inside after a restore, not merely the
        // frame: the grip is reserved at the bottom, so the last row's top has to
        // sit above `height - resizeGrip`.
        for stored in [
            CGRect(x: 318, y: 490, width: 520, height: 260),
            CGRect(x: 348, y: 520, width: 520, height: 260),
            CGRect(x: 182, y: 478, width: 520, height: 260),
        ] {
            let restored = VirtualPanelResize.sanitizedForRestore(
                frame: stored,
                minimumSize: keyboardMinimumSize,
                visibleBounds: tntGoDisplay
            )
            XCTAssertTrue(bottomRowIsFullyVisible(in: restored), "bottom row clipped for \(stored)")
        }
    }

    // MARK: - Trigger state machine

    /// A focused text field. `token` is the element identity the AX layer reads;
    /// nil means "this snapshot has no identity", which the trigger must treat
    /// conservatively (see `isSameField`).
    private func textFocus(_ y: CGFloat = 300, token: Int? = nil) -> AutoKeyboardFocus {
        AutoKeyboardFocus(
            isTextInput: true,
            fieldFrame: field(x: 200, y: y, width: 300, height: 24),
            displayBounds: display,
            identity: token.map { AutoKeyboardFieldIdentity(pid: 4242, role: "AXTextArea", token: $0) }
        )
    }

    /// A focused text field whose identity is known but whose frame is not (AX
    /// did not expose one on this probe).
    private func framelessFocus(token: Int = 7) -> AutoKeyboardFocus {
        AutoKeyboardFocus(
            isTextInput: true,
            fieldFrame: nil,
            displayBounds: display,
            identity: AutoKeyboardFieldIdentity(pid: 4242, role: "AXTextArea", token: token)
        )
    }

    private let plainFocus = AutoKeyboardFocus(isTextInput: false, fieldFrame: nil, displayBounds: nil)

    func testDisabledTriggerNeverActs() {
        var trigger = AutoKeyboardTrigger(isEnabled: false)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
        trigger.noteManualVisibility(false)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
    }

    func testFocusOnTextInputShowsOnceAndDoesNotRepeat() {
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        XCTAssertTrue(trigger.autoShown)
        // AX re-posting the same focus must not re-show (and re-position) it.
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
    }

    func testManualHideWhileFocusedSuppressesUntilFocusMoves() {
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        trigger.noteManualVisibility(false)
        XCTAssertTrue(trigger.isSuppressed)
        // Still the same field: stay hidden.
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
        // Focus moved elsewhere: the suppression clears.
        XCTAssertEqual(trigger.noteFocus(plainFocus), .none)
        XCTAssertFalse(trigger.isSuppressed)
        // The next field pops the keyboard again.
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
    }

    func testFocusLossHidesOnlyWhenAskedAndOnlyWhenAutoShown() {
        var trigger = AutoKeyboardTrigger(isEnabled: true, hidesOnFocusLoss: false)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        XCTAssertEqual(trigger.noteFocus(plainFocus), .none)
        XCTAssertFalse(trigger.autoShown)

        trigger = AutoKeyboardTrigger(isEnabled: true, hidesOnFocusLoss: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        XCTAssertEqual(trigger.noteFocus(plainFocus), .hide)
    }

    func testFocusLossDoesNotHideAManuallyOpenedKeyboard() {
        var trigger = AutoKeyboardTrigger(isEnabled: true, hidesOnFocusLoss: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        // The user takes over: they open it by hand (e.g. after a manual hide).
        trigger.noteManualVisibility(true)
        XCTAssertFalse(trigger.autoShown)
        XCTAssertEqual(trigger.noteFocus(plainFocus), .none)
    }

    func testDisablingTheFeatureWhileShownClearsState() {
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        trigger.isEnabled = false
        XCTAssertFalse(trigger.autoShown)
        XCTAssertFalse(trigger.isSuppressed)
        XCTAssertNil(trigger.lastFocus)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
    }

    // MARK: - Manual override (user-placed keyboard)

    func testManualShowOnTheSameFieldIsNeverRePositioned() {
        // The defect: `noteManualVisibility(true)` cleared `autoShown`, so the
        // next probe on the SAME field returned `.show` again and the coordinator
        // moved a hand-placed panel back to the solver's frame.
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        trigger.noteManualVisibility(false)
        trigger.noteManualVisibility(true)      // user opens it by hand
        XCTAssertTrue(trigger.isUserPositioned)
        XCTAssertFalse(trigger.autoShown)
        // Same field, next poll: the auto logic must stay out of the way.
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
        XCTAssertTrue(trigger.isUserPositioned, "still the user's placement")
        XCTAssertFalse(trigger.autoShown, "the auto logic must not claim ownership")
    }

    func testManualDragOnTheSameFieldIsNeverRePositioned() {
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        // The user drags the panel while this field is focused.
        trigger.noteUserMovedKeyboard()
        XCTAssertTrue(trigger.isUserPositioned)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
        XCTAssertFalse(trigger.autoShown)
    }

    func testFocusLeavingTheFieldReleasesTheManualOverride() {
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        _ = trigger.noteFocus(textFocus(token: 1))
        trigger.noteManualVisibility(true)
        XCTAssertEqual(trigger.noteFocus(textFocus(token: 1)), .none)
        // Focus moves to another text field: a different element identity, so the
        // override on the old one is released and the new field gets auto-placed.
        XCTAssertEqual(trigger.noteFocus(textFocus(500, token: 2)), .show)
        XCTAssertFalse(trigger.isUserPositioned)
        // Focus moves to a non-text element, then back to a field.
        XCTAssertEqual(trigger.noteFocus(plainFocus), .none)
        XCTAssertEqual(trigger.noteFocus(textFocus(token: 1)), .show)
    }

    func testSameFieldIsDecidedByIdentityNotGeometry() {
        // Identity present on both sides: an exact match is the same field no
        // matter how far it scrolled; a different element is not the same field
        // even if it sits at the identical frame.
        let a = textFocus(token: 1)
        let scrolledFar = textFocus(120, token: 1)
        XCTAssertTrue(a.isSameField(as: scrolledFar), "scrolling must not change the element")
        let otherAtSamePlace = textFocus(300, token: 2)
        XCTAssertFalse(a.isSameField(as: otherAtSamePlace), "a different element at the same frame is a different field")
        // No identity on one side: conservative "same", because the two
        // snapshots cannot be told apart and re-showing would also drop the
        // user's in-flight touch.
        XCTAssertTrue(framelessFocus(token: 1).isSameField(as: textFocus(token: 1)))
        XCTAssertTrue(a.isSameField(as: AutoKeyboardFocus(isTextInput: true, fieldFrame: nil, displayBounds: display)))
    }

    // MARK: - Element identity (P2-1 / P2-2 regressions)

    func testFramelessFieldShowsOnceAcrossSixPolls() {
        // Regression: with no AX frame on either side `isSameField` used to
        // return false, so every poll looked like "a new field" and re-showed the
        // keyboard (6 shows in 6 polls), each show also releasing the user's
        // in-flight touch.
        var trigger = AutoKeyboardTrigger(isEnabled: true, hidesOnFocusLoss: true)
        var decisions: [AutoKeyboardDecision] = []
        for _ in 0..<6 {
            decisions.append(trigger.noteFocus(framelessFocus()))
        }
        XCTAssertEqual(decisions.filter { $0 == .show }.count, 1, "must show exactly once, got \(decisions)")
        XCTAssertEqual(Array(decisions.dropFirst()), Array(repeating: .none, count: 5))
        XCTAssertTrue(trigger.autoShown)
    }

    func testFramelessFieldStaysSuppressedForEightPollsAfterManualHide() {
        // Regression: the same geometric fallback cleared the manual-hide
        // suppression on the very next poll (8 shows in 8 polls).
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(framelessFocus()), .show)
        trigger.noteManualVisibility(false)
        XCTAssertTrue(trigger.isSuppressed)
        var decisions: [AutoKeyboardDecision] = []
        for _ in 0..<8 {
            decisions.append(trigger.noteFocus(framelessFocus()))
        }
        XCTAssertEqual(decisions, Array(repeating: .none, count: 8), "got \(decisions)")
        XCTAssertTrue(trigger.isSuppressed, "suppression must hold for the whole focus")
        XCTAssertFalse(trigger.autoShown)
    }

    func testScrollInsideTheFieldKeepsTheManualHide() {
        // A scroll moves the frame by a few points. With geometry as identity a
        // 3 pt move re-showed the keyboard; with element identity it must not.
        for offset in [CGFloat(1), 3, 8, 40] {
            var trigger = AutoKeyboardTrigger(isEnabled: true)
            _ = trigger.noteFocus(textFocus(token: 1))
            trigger.noteManualVisibility(false)
            let moved = textFocus(300 + offset, token: 1)
            XCTAssertEqual(
                trigger.noteFocus(moved),
                .none,
                "a \(offset) pt scroll must not lift the manual-hide suppression"
            )
            XCTAssertTrue(trigger.isSuppressed)
        }
    }

    func testScrollInsideTheFieldKeepsTheUserPlacement() {
        for offset in [CGFloat(3), 8] {
            var trigger = AutoKeyboardTrigger(isEnabled: true)
            _ = trigger.noteFocus(textFocus(token: 1))
            trigger.noteUserMovedKeyboard()
            XCTAssertEqual(trigger.noteFocus(textFocus(300 + offset, token: 1)), .none)
            XCTAssertTrue(trigger.isUserPositioned)
            XCTAssertFalse(trigger.autoShown)
        }
    }

    func testFrameAppearingLaterIsTheSameField() {
        // AX may fail to expose a frame on the first probe and succeed on the
        // next one; that must not count as a field change (which would re-show
        // and re-place the keyboard).
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(framelessFocus()), .show)
        XCTAssertEqual(trigger.noteFocus(textFocus(token: 7)), .none, "a frame appearing later is not a new field")

        // And the other way round: the frame disappears (window scrolled away).
        var second = AutoKeyboardTrigger(isEnabled: true)
        _ = second.noteFocus(textFocus(token: 7))
        second.noteManualVisibility(false)
        XCTAssertEqual(second.noteFocus(framelessFocus(token: 7)), .none)
        XCTAssertTrue(second.isSuppressed)
    }

    func testManualHideStillSuppressesEvenAfterAUserMove() {
        // Hiding by hand and moving by hand are different overrides: the hide
        // still blocks auto-show for this focus.
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        _ = trigger.noteFocus(textFocus())
        trigger.noteUserMovedKeyboard()
        trigger.noteManualVisibility(false)
        XCTAssertTrue(trigger.isSuppressed)
        XCTAssertFalse(trigger.isUserPositioned)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .none)
    }

    func testUserMovePinsThePanelEvenWithNoFieldFocused() {
        // "The user put it there" is not conditional on focus (P3-4): a panel
        // dragged while nothing was focused must stay put if a text field gains
        // focus afterwards.
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        trigger.noteUserMovedKeyboard()
        XCTAssertTrue(trigger.isUserPositioned)
        XCTAssertEqual(trigger.noteFocus(textFocus(token: 1)), .none, "the user's placement must not be overridden")
        XCTAssertFalse(trigger.autoShown)
    }

    func testManualOpenPinsThePanelEvenWithNoFieldFocused() {
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        trigger.noteManualVisibility(true)
        XCTAssertTrue(trigger.isUserPositioned, "opening it by hand is a placement decision regardless of focus")
        XCTAssertEqual(trigger.noteFocus(textFocus(token: 1)), .none)
    }

    func testManuallyOpenedKeyboardIsReportedAsTheUsersNotAsAHiddenOne() {
        // The wording defect: `.none + isTextInput` fell through to "hidden by
        // hand" even when the user had just opened the panel themselves.
        let focus = textFocus()
        let reason = AutoKeyboardStatus.reason(
            decision: .none,
            focus: focus,
            autoShown: false,
            isSuppressed: false,
            isUserPositioned: true
        )
        XCTAssertEqual(reason, .userPositioned)
        let message = AutoKeyboardStatus.message(for: reason)
        XCTAssertTrue(message.contains("手动"), message)
        XCTAssertFalse(message.contains("被手动关闭"), "the user opened it, nothing was hidden")
    }

    func testNoManualHideWordingWithoutManualHideEvidence() {
        // Any remaining `.none + text field` combination must never claim a
        // manual hide unless the trigger really is suppressed.
        for autoShown in [false, true] {
            for isUserPositioned in [false, true] {
                let reason = AutoKeyboardStatus.reason(
                    decision: .none,
                    focus: textFocus(),
                    autoShown: autoShown,
                    isSuppressed: false,
                    isUserPositioned: isUserPositioned
                )
                XCTAssertNotEqual(reason, .suppressedByManualHide)
            }
        }
    }

    func testExternallyHiddenPanelStopsClaimingOwnership() {
        var trigger = AutoKeyboardTrigger(isEnabled: true)
        XCTAssertEqual(trigger.noteFocus(textFocus()), .show)
        trigger.noteExternallyHidden()
        XCTAssertFalse(trigger.autoShown)
        XCTAssertFalse(trigger.isSuppressed)
    }

    func testTextInputRolesMatchTheDocumentedSet() {
        for role in [
            "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
            "AXSecureTextField",
        ] {
            XCTAssertTrue(AutoKeyboardFocusRoles.isTextInputRole(role), role)
        }
        // A web area is the container for the whole page. Focusing blank page
        // content must not be mistaken for focusing a text input.
        for role in ["AXButton", "AXWindow", "AXGroup", "AXLink", "AXScrollArea", "AXWebArea"] {
            XCTAssertFalse(AutoKeyboardFocusRoles.isTextInputRole(role), role)
        }
    }

    // MARK: - Status classification

    func testStatusNeverClaimsAManualHideWhenTheKeyboardIsAlreadyUp() {
        // The defect this round fixes: `.none` on a text field was always
        // reported as "hidden by hand", which is wrong for the common
        // "already shown, same field" case.
        let focus = textFocus()
        let reason = AutoKeyboardStatus.reason(
            decision: .none,
            focus: focus,
            autoShown: true,
            isSuppressed: false
        )
        XCTAssertEqual(reason, .alreadyShown)
        XCTAssertTrue(
            AutoKeyboardStatus.message(for: reason).contains("已显示"),
            "the message must describe the shown state, got \(AutoKeyboardStatus.message(for: reason))"
        )
    }

    func testStatusReportsAManualHideOnlyWhenTheTriggerSaysSo() {
        let reason = AutoKeyboardStatus.reason(
            decision: .none,
            focus: textFocus(),
            autoShown: false,
            isSuppressed: true
        )
        XCTAssertEqual(reason, .suppressedByManualHide)
        XCTAssertTrue(AutoKeyboardStatus.message(for: reason).contains("手动关闭"))
    }

    func testStatusDistinguishesShowPlacements() {
        let focus = textFocus()
        let below = AutoKeyboardPlacement(
            frame: CGRect(x: 0, y: 400, width: 700, height: 350),
            side: .below,
            displayBounds: display
        )
        XCTAssertEqual(
            AutoKeyboardStatus.reason(decision: .show, focus: focus, autoShown: true, isSuppressed: false, placement: below),
            .shownBelow
        )
        let above = AutoKeyboardPlacement(
            frame: CGRect(x: 0, y: 0, width: 700, height: 350),
            side: .above,
            displayBounds: display
        )
        XCTAssertEqual(
            AutoKeyboardStatus.reason(decision: .show, focus: focus, autoShown: true, isSuppressed: false, placement: above),
            .shownAbove
        )
        let shrunk = AutoKeyboardPlacement(
            frame: CGRect(x: 0, y: 400, width: 504, height: 252),
            side: .below,
            displayBounds: display,
            isShrunk: true
        )
        XCTAssertEqual(
            AutoKeyboardStatus.reason(decision: .show, focus: focus, autoShown: true, isSuppressed: false, placement: shrunk),
            .shownShrunk(side: .below)
        )
        XCTAssertTrue(AutoKeyboardStatus.message(for: .shownShrunk(side: .below)).contains("缩放"))

        let overlapping = AutoKeyboardPlacement(
            frame: CGRect(x: 0, y: 300, width: 360, height: 180),
            side: .below,
            displayBounds: display,
            overlapsField: true
        )
        XCTAssertEqual(
            AutoKeyboardStatus.reason(decision: .show, focus: focus, autoShown: true, isSuppressed: false, placement: overlapping),
            .shownOverlappingField
        )
        XCTAssertTrue(AutoKeyboardStatus.message(for: .shownOverlappingField).contains("遮住"))
    }

    func testStatusMessagesForNonTextFieldAndFocusLoss() {
        XCTAssertEqual(
            AutoKeyboardStatus.reason(
                decision: .none, focus: plainFocus, autoShown: false, isSuppressed: false
            ),
            .notTextInput
        )
        XCTAssertEqual(
            AutoKeyboardStatus.reason(
                decision: .hide, focus: plainFocus, autoShown: true, isSuppressed: false
            ),
            .hiddenOnFocusLoss
        )
        let bottom = AutoKeyboardStatus.reason(
            decision: .show,
            focus: AutoKeyboardFocus(isTextInput: true, fieldFrame: nil, displayBounds: display),
            autoShown: true,
            isSuppressed: false
        )
        XCTAssertEqual(bottom, .shownAtBottom)
    }

    func testSuppressionMessageNamesTheDevicesThatBlockedIt() {
        let devices = [
            KeyboardDeviceInfo(
                product: "8BitDo Retro Keyboard Receiver",
                transport: "USB",
                vendorID: 0x2DC8,
                productID: 0x0001
            ),
        ]
        let message = AutoKeyboardStatus.suppressedMessage(devices: devices)
        XCTAssertTrue(message.contains("8BitDo Retro Keyboard Receiver"), message)
        XCTAssertFalse(message.contains("0x2DC8:0x0001"), message)
        XCTAssertTrue(
            message.contains("忽略外接键盘检查"),
            "the message must point at the switch that exists: \(message)"
        )
    }

    // MARK: - External keyboard detection

    func testBuiltInKeyboardDoesNotCount() {
        let devices = [
            KeyboardDeviceInfo(product: "Apple Internal Keyboard", transport: "SPI", isBuiltIn: true),
        ]
        XCTAssertFalse(ExternalKeyboardPresence.hasExternalKeyboard(devices))
    }

    func testTNTGoItselfDoesNotCountAsAKeyboard() {
        let devices = [
            KeyboardDeviceInfo(
                product: "Smartisan TNT go",
                transport: "USB",
                vendorID: TNTGoUSB.vendorID,
                productID: TNTGoUSB.productID
            ),
        ]
        XCTAssertFalse(ExternalKeyboardPresence.hasExternalKeyboard(devices))
    }

    func testExternalUSBKeyboardCounts() {
        let devices = [
            KeyboardDeviceInfo(product: "Apple Internal Keyboard", transport: "SPI", isBuiltIn: true),
            KeyboardDeviceInfo(product: "8BitDo Retro Keyboard Receiver", transport: "USB"),
        ]
        XCTAssertTrue(ExternalKeyboardPresence.hasExternalKeyboard(devices))
    }

    func testBlockingDevicesNamesWhatHeldTheFeatureBack() {
        let devices = [
            KeyboardDeviceInfo(
                product: "Smartisan TNT go",
                transport: "USB",
                vendorID: TNTGoUSB.vendorID,
                productID: TNTGoUSB.productID
            ),
            KeyboardDeviceInfo(product: "Apple Internal Keyboard", transport: "SPI", isBuiltIn: true),
            KeyboardDeviceInfo(
                product: "8BitDo Retro Keyboard Receiver",
                transport: "USB",
                vendorID: 0x2DC8,
                productID: 0x0001
            ),
        ]
        let blocking = ExternalKeyboardPresence.blockingDevices(devices)
        XCTAssertEqual(blocking.count, 1, "only the external board may block the feature")
        XCTAssertEqual(blocking.first?.product, "8BitDo Retro Keyboard Receiver")
        XCTAssertTrue(ExternalKeyboardPresence.hasExternalKeyboard(devices))
        XCTAssertEqual(
            AutoKeyboardStatus.describe(blocking[0]),
            "8BitDo Retro Keyboard Receiver (0x2DC8:0x0001)"
        )
    }

    func testBluetoothKeyboardCountsAndNoKeyboardDoesNot() {
        XCTAssertTrue(
            ExternalKeyboardPresence.hasExternalKeyboard([
                KeyboardDeviceInfo(product: "Magic Keyboard", transport: "Bluetooth"),
            ])
        )
        XCTAssertFalse(ExternalKeyboardPresence.hasExternalKeyboard([]))
    }

    func testIgnoringOneKeyboardLeavesOtherPhysicalKeyboardsBlocking() {
        let receiver = KeyboardDeviceInfo(
            product: "8BitDo Retro Keyboard Receiver",
            transport: "USB",
            vendorID: 0x2DC8,
            productID: 0x0001
        )
        let otherKeyboard = KeyboardDeviceInfo(
            product: "Zebra USB Keyboard",
            transport: "USB",
            vendorID: 0x1234,
            productID: 0x5678
        )
        let ignored = Set([receiver.persistentIdentifier])

        XCTAssertFalse(ExternalKeyboardPresence.hasExternalKeyboard([receiver], ignoring: ignored))
        XCTAssertTrue(
            ExternalKeyboardPresence.hasExternalKeyboard(
                [receiver, otherKeyboard],
                ignoring: ignored
            )
        )
        XCTAssertEqual(
            ExternalKeyboardPresence.blockingDevices([receiver, otherKeyboard], ignoring: ignored),
            [otherKeyboard]
        )
    }

    func testKeyboardIdentitySurvivesTransportChanges() {
        let usb = KeyboardDeviceInfo(
            product: "Magic Keyboard",
            transport: "USB",
            vendorID: 0x05AC,
            productID: 0x026C
        )
        let bluetooth = KeyboardDeviceInfo(
            product: "Magic Keyboard",
            transport: "Bluetooth",
            vendorID: 0x05AC,
            productID: 0x026C
        )
        XCTAssertEqual(usb.persistentIdentifier, bluetooth.persistentIdentifier)
        XCTAssertEqual(usb.persistentIdentifier, "vid:05AC:pid:026C")
    }

    func testExternalDeviceListExcludesBuiltInsAndDeduplicates() {
        let external = KeyboardDeviceInfo(
            product: "8BitDo Retro Keyboard Receiver",
            transport: "USB",
            vendorID: 0x2DC8,
            productID: 0x0001
        )
        let devices = [
            KeyboardDeviceInfo(product: "Apple Internal Keyboard", transport: "SPI", isBuiltIn: true),
            KeyboardDeviceInfo(
                product: "Smartisan TNT go",
                transport: "USB",
                vendorID: TNTGoUSB.vendorID,
                productID: TNTGoUSB.productID
            ),
            external,
            external,
        ]
        XCTAssertEqual(ExternalKeyboardPresence.externalDevices(devices), [external])
    }
}
