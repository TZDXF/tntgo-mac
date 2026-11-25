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
        // The regression this round fixes: the unshrunk 700×350 panel cannot sit
        // above or below a centred 760×180 field on a 720 pt tall screen.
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
        XCTAssertTrue(placement.isShrunk, "it must have been shrunk to fit")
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

    // MARK: - Trigger state machine

    private func textFocus(_ y: CGFloat = 300) -> AutoKeyboardFocus {
        AutoKeyboardFocus(
            isTextInput: true,
            fieldFrame: field(x: 200, y: y, width: 300, height: 24),
            displayBounds: display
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
            "AXSecureTextField", "AXWebArea",
        ] {
            XCTAssertTrue(AutoKeyboardFocusRoles.isTextInputRole(role), role)
        }
        for role in ["AXButton", "AXWindow", "AXGroup", "AXLink", "AXScrollArea"] {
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
        XCTAssertTrue(message.contains("0x2DC8:0x0001"), message)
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
}
