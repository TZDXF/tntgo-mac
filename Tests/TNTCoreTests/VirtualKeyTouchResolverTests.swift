import XCTest
@testable import TNTCore

/// Drives the touch resolver through the iPhone-style gestures: commit on
/// release, slide re-targeting, the hold-123 temporary layer, long-press
/// variant popups, and the ⌫ immediate-commit exception.
final class VirtualKeyTouchResolverTests: XCTestCase {
    private func makeLayout(
        mode: VirtualKeyboardMode = .letters,
        isShifted: Bool = false,
        isCapsLocked: Bool = false
    ) -> VirtualKeyboardLayout {
        VirtualKeyboardLayout(
            bounds: CGRect(origin: .zero, size: VirtualKeyboardLayout.defaultSize),
            mode: mode,
            isShifted: isShifted,
            isCapsLocked: isCapsLocked
        )
    }

    private func point(
        of key: VirtualKey,
        in layout: VirtualKeyboardLayout
    ) -> CGPoint {
        let frame = layout.frame(for: key)!
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    // MARK: - Tap and slide

    func testTapCommitsOnTouchUpNotOnTouchDown() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        let e = point(of: .letter("e"), in: layout)
        XCTAssertEqual(
            resolver.touchDown(key: .letter("e"), layout: layout, timestamp: 10),
            [.pressStarted(.letter("e"))],
            "touch-down only highlights"
        )
        XCTAssertEqual(
            resolver.touchUp(at: e, layout: layout, timestamp: 10.1),
            [.commit(.letter("e"), 10.1)]
        )
    }

    func testSlideRetargetsThePendingKey() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        resolver.touchDown(key: .letter("q"), layout: layout, timestamp: 10)
        let actions = resolver.touchMoved(
            to: point(of: .letter("w"), in: layout),
            layout: layout
        )
        XCTAssertEqual(actions, [.pressStarted(.letter("w"))])
        XCTAssertEqual(
            resolver.touchUp(at: point(of: .letter("w"), in: layout), layout: layout, timestamp: 10.3),
            [.commit(.letter("w"), 10.3)],
            "release types the key under the finger, not the one it started on"
        )
    }

    func testSlidingIntoDeadSpaceCancelsThePendingKey() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        resolver.touchDown(key: .letter("q"), layout: layout, timestamp: 10)
        let dead = CGPoint(x: layout.bounds.midX, y: layout.bounds.maxY - 4)
        XCTAssertEqual(resolver.touchMoved(to: dead, layout: layout), [.pressEnded])
        XCTAssertEqual(resolver.touchUp(at: dead, layout: layout, timestamp: 10.3), [.pressEnded])
    }

    func testTouchDownOnDeadSpaceDoesNothing() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        let dead = CGPoint(x: layout.bounds.midX, y: layout.bounds.maxY - 4)
        XCTAssertEqual(resolver.touchDown(key: nil, layout: layout, timestamp: 10), [])
        XCTAssertEqual(resolver.touchUp(at: dead, layout: layout, timestamp: 10.2), [])
    }

    // MARK: - Delete

    func testDeleteCommitsImmediatelyAndRepeatStopsOnLeave() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        XCTAssertEqual(
            resolver.touchDown(key: .delete, layout: layout, timestamp: 10),
            [.pressStarted(.delete), .deleteStarted],
            "⌫ fires on touch-down so the repeat timer can start"
        )
        // Re-entering ⌫ after sliding away must not fire twice.
        XCTAssertEqual(
            resolver.touchMoved(to: point(of: .delete, in: layout), layout: layout),
            []
        )
        XCTAssertEqual(
            resolver.touchMoved(to: point(of: .letter("a"), in: layout), layout: layout),
            [.deleteStopped, .pressStarted(.letter("a"))]
        )
        XCTAssertEqual(
            resolver.touchUp(at: point(of: .letter("a"), in: layout), layout: layout, timestamp: 10.4),
            [.commit(.letter("a"), 10.4)]
        )
    }

    func testDeleteTapStopsTheRepeatOnReleaseWithoutSecondCommit() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        resolver.touchDown(key: .delete, layout: layout, timestamp: 10)
        XCTAssertEqual(
            resolver.touchUp(at: point(of: .delete, in: layout), layout: layout, timestamp: 10.2),
            [.deleteStopped]
        )
    }

    // MARK: - Hold-123 temporary layer

    func testHoldingModeKeyPreviewsTheTargetLayerAndSlidesCommitAndRevert() {
        var resolver = VirtualKeyTouchResolver()
        let letters = makeLayout()
        let numeric = VirtualKeyboardLayout(
            bounds: letters.bounds,
            mode: .numeric,
            isShifted: false
        )
        XCTAssertEqual(
            resolver.touchDown(key: .mode(.numeric), layout: letters, timestamp: 10),
            [.tempLayer(.numeric), .pressStarted(.mode(.numeric))]
        )
        // The finger re-hits against the previewed numeric layer.
        XCTAssertEqual(
            resolver.touchMoved(to: point(of: .digit(5), in: numeric), layout: letters),
            [.pressStarted(.digit(5))]
        )
        XCTAssertEqual(
            resolver.touchUp(at: point(of: .digit(5), in: numeric), layout: letters, timestamp: 10.4),
            [.tempLayer(nil), .commitAndRevertMode(.digit(5), 10.4)]
        )
    }

    func testReleasingTheModeKeyItselfSwitchesSticky() {
        var resolver = VirtualKeyTouchResolver()
        let letters = makeLayout()
        resolver.touchDown(key: .mode(.numeric), layout: letters, timestamp: 10)
        XCTAssertEqual(
            resolver.touchUp(
                at: point(of: .mode(.numeric), in: letters),
                layout: letters,
                timestamp: 10.2
            ),
            [.tempLayer(nil), .commit(.mode(.numeric), 10.2)]
        )
    }

    func testSlidingAcrossModeKeysInsideTempLayerKeepsThePressedKeyPinned() {
        var resolver = VirtualKeyTouchResolver()
        let letters = makeLayout()
        let numeric = VirtualKeyboardLayout(bounds: letters.bounds, mode: .numeric, isShifted: false)
        resolver.touchDown(key: .mode(.numeric), layout: letters, timestamp: 10)
        // The numeric layer's mode key is #+=; sliding over it must not
        // re-target, because the pressed 123 key keeps its sticky meaning.
        XCTAssertEqual(resolver.touchMoved(to: point(of: .mode(.symbols), in: numeric), layout: letters), [])
        XCTAssertEqual(
            resolver.touchUp(at: point(of: .mode(.symbols), in: numeric), layout: letters, timestamp: 10.3),
            [.tempLayer(nil), .commit(.mode(.numeric), 10.3)]
        )
    }

    func testTempLayerWorksFromTheNumericLayerToo() {
        var resolver = VirtualKeyTouchResolver()
        let numeric = makeLayout(mode: .numeric)
        let symbols = VirtualKeyboardLayout(bounds: numeric.bounds, mode: .symbols, isShifted: false)
        XCTAssertEqual(
            resolver.touchDown(key: .mode(.symbols), layout: numeric, timestamp: 10),
            [.tempLayer(.symbols), .pressStarted(.mode(.symbols))]
        )
        resolver.touchMoved(to: point(of: .symbol("["), in: symbols), layout: numeric)
        XCTAssertEqual(
            resolver.touchUp(at: point(of: .symbol("["), in: symbols), layout: numeric, timestamp: 10.3),
            [.tempLayer(nil), .commitAndRevertMode(.symbol("["), 10.3)]
        )
    }

    // MARK: - Long-press popup

    func testLongPressRaisesPopupAndVariantCommits() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        resolver.touchDown(key: .letter("e"), layout: layout, timestamp: 10)
        let actions = resolver.longPressFired(layout: layout)
        guard case .popupShown(let popup) = actions.first else {
            return XCTFail("expected popupShown, got \(actions)")
        }
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(popup.baseCharacter, "e")
        XCTAssertEqual(popup.chips.count, 10, "base cell + nine è-variants")
        // Slide onto the first variant chip.
        let chip = popup.chips[1]
        XCTAssertEqual(
            resolver.touchMoved(to: midpoint(chip.frame), layout: layout),
            [.popupHighlighted(popup.chips[1].character)]
        )
        XCTAssertEqual(
            resolver.touchUp(at: midpoint(chip.frame), layout: layout, timestamp: 10.8),
            [.popupHidden, .commitVariant(popup.chips[1].character)]
        )
    }

    func testPopupVariantsFollowShiftCase() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout(isShifted: true)
        resolver.touchDown(key: .letter("s"), layout: layout, timestamp: 10)
        guard case .popupShown(let popup) = resolver.longPressFired(layout: layout).first else {
            return XCTFail("expected popupShown")
        }
        XCTAssertEqual(popup.baseCharacter, "S")
        XCTAssertTrue(popup.chips.contains { $0.character == "ẞ" })
        XCTAssertFalse(popup.chips.contains { $0.character == "ß" })
    }

    func testPopupReleaseOnBaseCellTypesTheKeyAndOutsideCancels() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        resolver.touchDown(key: .letter("e"), layout: layout, timestamp: 10)
        guard case .popupShown(let popup) = resolver.longPressFired(layout: layout).first else {
            return XCTFail("expected popupShown")
        }
        XCTAssertEqual(
            resolver.touchUp(at: midpoint(popup.chips[0].frame), layout: layout, timestamp: 10.9),
            [.popupHidden, .commit(.letter("e"), 10.9)]
        )

        var second = VirtualKeyTouchResolver()
        second.touchDown(key: .letter("e"), layout: layout, timestamp: 20)
        guard case .popupShown(let popup2) = second.longPressFired(layout: layout).first else {
            return XCTFail("expected popupShown")
        }
        let below = CGPoint(x: popup2.stripFrame.midX, y: popup2.stripFrame.maxY + 200)
        XCTAssertEqual(
            second.touchUp(at: below, layout: layout, timestamp: 20.9),
            [.popupHidden, .pressEnded],
            "releasing outside the popup cancels"
        )
    }

    func testLongPressDoesNothingOnKeysWithoutVariantsOrWhileTempLayerIsUp() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        resolver.touchDown(key: .letter("q"), layout: layout, timestamp: 10)
        XCTAssertEqual(resolver.longPressFired(layout: layout), [], "q has no variants")

        var modeResolver = VirtualKeyTouchResolver()
        modeResolver.touchDown(key: .mode(.numeric), layout: layout, timestamp: 10)
        XCTAssertEqual(
            modeResolver.longPressFired(layout: layout),
            [],
            "the mode key never raises a popup"
        )
    }

    func testCancelDropsTheTouchAndStopsDeleteRepeat() {
        var resolver = VirtualKeyTouchResolver()
        let layout = makeLayout()
        resolver.touchDown(key: .delete, layout: layout, timestamp: 10)
        XCTAssertEqual(resolver.cancel(), [.deleteStopped])

        var popupResolver = VirtualKeyTouchResolver()
        popupResolver.touchDown(key: .letter("e"), layout: layout, timestamp: 10)
        popupResolver.longPressFired(layout: layout)
        XCTAssertEqual(popupResolver.cancel(), [.popupHidden])
        XCTAssertEqual(popupResolver.phase, .idle)
    }

    private func midpoint(_ rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }
}
