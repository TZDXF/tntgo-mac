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
        // A field filling most of the display: neither side has room, so the
        // keyboard is clamped and must still sit inside the display.
        let field = field(x: 0, y: 200, width: 1440, height: 500)
        let placement = AutoKeyboardPlacement.solve(
            fieldFrame: field,
            keyboardSize: keyboardSize,
            displayBounds: display
        )
        XCTAssertTrue(display.contains(placement.frame))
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

    func testBluetoothKeyboardCountsAndNoKeyboardDoesNot() {
        XCTAssertTrue(
            ExternalKeyboardPresence.hasExternalKeyboard([
                KeyboardDeviceInfo(product: "Magic Keyboard", transport: "Bluetooth"),
            ])
        )
        XCTAssertFalse(ExternalKeyboardPresence.hasExternalKeyboard([]))
    }
}
