import CoreGraphics
import XCTest
@testable import TNTCore

final class VirtualPanelTests: XCTestCase {
    // MARK: - Screen coordinate conversion

    func testQuartzAndCocoaRectConvertBothWays() {
        let height: CGFloat = 1080
        let quartz = CGRect(x: 100, y: 20, width: 480, height: 360)
        let cocoa = ScreenCoordinateSpace.cocoaRect(fromQuartz: quartz, primaryHeight: height)
        XCTAssertEqual(cocoa, CGRect(x: 100, y: 1080 - 20 - 360, width: 480, height: 360))
        XCTAssertEqual(
            ScreenCoordinateSpace.quartzRect(fromCocoa: cocoa, primaryHeight: height),
            quartz
        )
    }

    func testPointConversionRoundTrips() {
        let height: CGFloat = 900
        let quartz = CGPoint(x: 640, y: 120)
        let cocoa = ScreenCoordinateSpace.cocoaPoint(fromQuartz: quartz, primaryHeight: height)
        XCTAssertEqual(cocoa, CGPoint(x: 640, y: 780))
        XCTAssertEqual(
            ScreenCoordinateSpace.quartzPoint(fromCocoa: cocoa, primaryHeight: height),
            quartz
        )
    }

    // MARK: - Trackpad origin and gestures

    private let trackpadOrigin = CGPoint(x: 44, y: 44)

    func testTrackpadIsACompactOriginWithOnlyAMoveZone() {
        let size = VirtualTrackpadLayout.defaultSize
        XCTAssertEqual(size.width, size.height)
        XCTAssertEqual(size, VirtualTrackpadLayout.minimumSize)
        let layout = VirtualTrackpadLayout(bounds: CGRect(origin: .zero, size: size))
        XCTAssertEqual(layout.origin, trackpadOrigin)
        XCTAssertEqual(layout.zone(at: layout.origin), .move)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 1, y: 1)), .move)
        XCTAssertEqual(layout.zone(at: CGPoint(x: -1, y: 44)), .none)
    }

    func testOriginCanBePickedUpWithinCircularTouchSlop() {
        let frame = CGRect(origin: CGPoint(x: 900, y: 500), size: VirtualTrackpadLayout.defaultSize)
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let edgeSlop = VirtualTrackpadLayout.touchHitSlop

        XCTAssertTrue(VirtualTrackpadLayout.touchHitAreaContains(
            CGPoint(x: centre.x + VirtualTrackpadLayout.diameter / 2 + edgeSlop, y: centre.y),
            frame: frame
        ))
        XCTAssertFalse(VirtualTrackpadLayout.touchHitAreaContains(
            CGPoint(x: centre.x + VirtualTrackpadLayout.diameter / 2 + edgeSlop + 0.01, y: centre.y),
            frame: frame
        ))
        XCTAssertFalse(VirtualTrackpadLayout.touchHitAreaContains(
            CGPoint(x: centre.x + 70, y: centre.y + 70),
            frame: frame
        ), "the expanded hit area must not acquire the corners of a bounding square")
    }

    func testOriginFrameCanCentreItselfOnTheInitialContact() {
        let layout = VirtualTrackpadLayout(
            bounds: CGRect(origin: .zero, size: VirtualTrackpadLayout.defaultSize)
        )
        let contact = CGPoint(x: 300, y: 240)
        let frame = layout.frame(centeredAt: contact)

        XCTAssertEqual(frame.size, VirtualTrackpadLayout.defaultSize)
        XCTAssertEqual(CGPoint(x: frame.midX, y: frame.midY), contact)
    }

    func testCentreIndicatorFollowsDirectionAndStaysInsideTheRing() {
        let layout = VirtualTrackpadLayout(bounds: CGRect(origin: .zero, size: VirtualTrackpadLayout.defaultSize))
        XCTAssertEqual(layout.indicatorOffset(for: CGSize(width: 8, height: 0)), CGSize(width: 8, height: 0))
        XCTAssertEqual(layout.indicatorOffset(for: CGSize(width: 0, height: -8)), CGSize(width: 0, height: -8))

        let diagonal = layout.indicatorOffset(for: CGSize(width: 100, height: 100))
        XCTAssertEqual(diagonal.width, diagonal.height, accuracy: 0.001)
        XCTAssertEqual(hypot(diagonal.width, diagonal.height), 22, accuracy: 0.001)
        XCTAssertGreaterThan(diagonal.width, 0)
        XCTAssertGreaterThan(diagonal.height, 0)
        XCTAssertEqual(layout.indicatorOffset(for: .zero), .zero)
    }

    func testOriginDragMovesPointerWithoutClicking() {
        var engine = VirtualTrackpadEngine()
        XCTAssertEqual(engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0), [])
        XCTAssertEqual(engine.move(to: CGPoint(x: 49, y: 46)), [], "tap slop must not move the pointer")
        XCTAssertEqual(engine.move(to: CGPoint(x: 74, y: 66)), [
            .movePointer(delta: CGPoint(x: 25, y: 20)),
        ])
        XCTAssertEqual(engine.contactOffset, CGSize(width: 30, height: 22))
        XCTAssertEqual(engine.end(timestamp: 0.2), [])
        XCTAssertEqual(engine.interaction, .idle)
        XCTAssertEqual(engine.contactOffset, .zero)
    }

    func testSingleAndDoubleTapEmitMatchingClickStates() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        XCTAssertEqual(engine.end(timestamp: 0.1), [
            .button(.left, down: true, clickCount: 1),
            .button(.left, down: false, clickCount: 1),
        ])

        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0.2)
        XCTAssertEqual(engine.end(timestamp: 0.28), [
            .button(.left, down: true, clickCount: 2),
            .button(.left, down: false, clickCount: 2),
        ])
    }

    func testDoubleTapIntervalExpiryReturnsToSingleClick() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.end(timestamp: 0.1)
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0.5)
        XCTAssertEqual(engine.end(timestamp: 0.6), [
            .button(.left, down: true, clickCount: 1),
            .button(.left, down: false, clickCount: 1),
        ])
    }

    func testTripleTapEmitsClickStateThreeThenStartsANewSequence() {
        var engine = VirtualTrackpadEngine()
        let expected = [
            (1, [
                VirtualPointerAction.button(.left, down: true, clickCount: 1),
                .button(.left, down: false, clickCount: 1),
            ]),
            (2, [
                VirtualPointerAction.button(.left, down: true, clickCount: 2),
                .button(.left, down: false, clickCount: 2),
            ]),
            (3, [
                VirtualPointerAction.button(.left, down: true, clickCount: 3),
                .button(.left, down: false, clickCount: 3),
            ]),
        ]
        for (index, pair) in expected.enumerated() {
            let start = Double(index) * 0.2
            _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: start)
            XCTAssertEqual(engine.end(timestamp: start + 0.1), pair.1, "click \(pair.0)")
        }

        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0.7)
        XCTAssertEqual(engine.end(timestamp: 0.8), [
            .button(.left, down: true, clickCount: 1),
            .button(.left, down: false, clickCount: 1),
        ], "a triple click completes the sequence instead of leaking click state into the next tap")
    }

    func testDoubleTapMoveStartsNormalDragForWindowsAndSelection() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.end(timestamp: 0.1)
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0.2)

        XCTAssertEqual(engine.move(to: CGPoint(x: 50, y: 44)), [])
        XCTAssertEqual(engine.move(to: CGPoint(x: 70, y: 60)), [
            .button(.left, down: true, clickCount: 1),
            .movePointer(delta: CGPoint(x: 20, y: 16)),
        ])
        XCTAssertEqual(engine.interaction, .doubleTapDrag)
        XCTAssertEqual(engine.move(to: CGPoint(x: 90, y: 60)), [
            .movePointer(delta: CGPoint(x: 20, y: 0)),
        ])
        XCTAssertEqual(engine.end(timestamp: 0.4), [
            .button(.left, down: false, clickCount: 1),
        ])
    }

    func testLongPressIsDrivenByTickAndCanDragSelection() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        XCTAssertEqual(engine.tick(timestamp: 0.44), [])
        XCTAssertEqual(engine.tick(timestamp: 0.46), [
            .button(.left, down: true, clickCount: 1),
        ])
        XCTAssertEqual(engine.interaction, .longPress)
        XCTAssertEqual(engine.tick(timestamp: 0.5), [], "long press must not repeat mouse-down")
        XCTAssertEqual(engine.move(to: CGPoint(x: 74, y: 64)), [
            .movePointer(delta: CGPoint(x: 30, y: 20)),
        ])
        XCTAssertEqual(engine.end(timestamp: 0.6), [
            .button(.left, down: false, clickCount: 1),
        ])
    }

    func testSecondContactLongPressAlsoStartsNormalDrag() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.end(timestamp: 0.1)
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0.2)
        XCTAssertEqual(engine.tick(timestamp: 0.66), [
            .button(.left, down: true, clickCount: 1),
        ])
        XCTAssertEqual(engine.move(to: CGPoint(x: 74, y: 64)), [
            .movePointer(delta: CGPoint(x: 30, y: 20)),
        ])
        XCTAssertEqual(engine.end(timestamp: 0.8), [
            .button(.left, down: false, clickCount: 1),
        ])
    }

    func testLongPressWithoutMovementStillReleasesCleanly() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.tick(timestamp: 0.5)
        XCTAssertEqual(engine.end(timestamp: 0.7), [
            .button(.left, down: false, clickCount: 1),
        ])
        XCTAssertEqual(engine.activeZone, .none)
    }

    func testFiveSecondHoldReleasesLeftButtonAndEntersRepositioning() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        XCTAssertEqual(engine.tick(timestamp: 0.45), [.button(.left, down: true, clickCount: 1)])
        XCTAssertEqual(engine.tick(timestamp: 4.99), [])
        XCTAssertEqual(engine.interaction, .longPress)
        XCTAssertEqual(engine.tick(timestamp: 5), [.button(.left, down: false, clickCount: 1)])
        XCTAssertEqual(engine.interaction, .repositioning)
        XCTAssertEqual(engine.tick(timestamp: 5.02), [])
        XCTAssertEqual(engine.move(to: CGPoint(x: 90, y: 44)), [])
        XCTAssertEqual(engine.secondaryTouch(), [])
        XCTAssertEqual(engine.end(timestamp: 5.2), [])
        XCTAssertEqual(engine.interaction, .idle)

        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 5.3)
        XCTAssertEqual(engine.end(timestamp: 5.4), [
            .button(.left, down: true, clickCount: 1),
            .button(.left, down: false, clickCount: 1),
        ])
    }

    func testLongPressDragCannotRepositionEvenWhenFingerReturnsToStart() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.tick(timestamp: 0.45)
        _ = engine.move(to: CGPoint(x: 90, y: 44))
        _ = engine.move(to: trackpadOrigin)

        XCTAssertEqual(engine.tick(timestamp: 5), [])
        XCTAssertEqual(engine.interaction, .longPress)
        XCTAssertEqual(engine.end(timestamp: 5.2), [.button(.left, down: false, clickCount: 1)])
    }

    func testSecondPhysicalContactTriggersOneRightClickAndCancelsTapAndHold() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        XCTAssertEqual(engine.secondaryTouch(), [
            .button(.right, down: true, clickCount: 1),
            .button(.right, down: false, clickCount: 1),
        ])
        XCTAssertEqual(engine.secondaryTouch(), [], "one chord must not repeat on every HID frame")
        XCTAssertEqual(engine.tick(timestamp: 0.6), [])
        engine.secondaryTouchEnded()
        XCTAssertEqual(engine.tick(timestamp: 5), [])
        XCTAssertEqual(engine.interaction, .touching)
        XCTAssertEqual(engine.end(timestamp: 5.2), [])
    }

    func testSecondPhysicalContactReleasesLongPressBeforeRightClick() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.tick(timestamp: 0.5)
        XCTAssertEqual(engine.secondaryTouch(), [
            .button(.left, down: false, clickCount: 1),
            .button(.right, down: true, clickCount: 1),
            .button(.right, down: false, clickCount: 1),
        ])
        XCTAssertEqual(engine.end(timestamp: 0.7), [])
    }

    func testSecondaryTapsRightClickAgainWhilePrimaryKeepsMoving() {
        var engine = VirtualTrackpadEngine()
        let rightClick: [VirtualPointerAction] = [
            .button(.right, down: true, clickCount: 1),
            .button(.right, down: false, clickCount: 1),
        ]
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.move(to: CGPoint(x: 74, y: 44))

        XCTAssertEqual(engine.secondaryTouch(), rightClick)
        XCTAssertEqual(engine.secondaryTouch(), [], "holding the second finger must not repeat")
        engine.secondaryTouchEnded()
        XCTAssertEqual(engine.move(to: CGPoint(x: 94, y: 54)), [
            .movePointer(delta: CGPoint(x: 20, y: 10)),
        ])
        XCTAssertEqual(engine.secondaryTouch(), rightClick, "a new tap re-arms without lifting the origin finger")
        engine.secondaryTouchEnded()
        XCTAssertEqual(engine.end(timestamp: 0.8), [])
    }

    func testMovementCancelsLongPressAndPreviousTapCandidate() {
        var engine = VirtualTrackpadEngine()
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0)
        _ = engine.end(timestamp: 0.1)
        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 0.2)
        _ = engine.move(to: CGPoint(x: 90, y: 44))
        XCTAssertEqual(engine.tick(timestamp: 0.8), [])
        XCTAssertEqual(engine.end(timestamp: 0.8), [
            .button(.left, down: false, clickCount: 1),
        ], "the second-contact stroke is already a normal drag")

        _ = engine.begin(zone: .move, at: trackpadOrigin, timestamp: 1.0)
        _ = engine.move(to: CGPoint(x: 90, y: 44))
        XCTAssertEqual(engine.tick(timestamp: 1.6), [])
        XCTAssertEqual(engine.end(timestamp: 1.6), [])
    }

    // MARK: - Panel frame recovery

    /// Recovery for a frame saved on a display that has since shrunk or moved.
    /// The regression that started this: on a secondary display whose bounds
    /// minX is far from zero, a panel pushed below the screen could never be
    /// pulled back, and a panel whose bottom edge merely hung off the display
    /// was never corrected at all.
    func testStrayPanelIsPulledFullyBackIntoTheDisplay() {
        let display = CGRect(x: 1440, y: 0, width: 1080, height: 720)
        let size = CGSize(width: 520, height: 260)

        // Entirely below the display (y beyond maxY).
        let below = VirtualPanelResize.clampedToVisible(
            frame: CGRect(origin: CGPoint(x: 1500, y: 1456), size: size),
            visibleBounds: display
        )
        XCTAssertNotNil(below)
        XCTAssertTrue(display.insetBy(dx: -16, dy: -16).contains(below!), "\(below!) still off-screen")
        XCTAssertEqual(below!.maxY, display.maxY)
        XCTAssertEqual(below!.minY, display.maxY - size.height)

        // Only the bottom edge hangs off; the top is still inside.
        let bottomOut = VirtualPanelResize.clampedToVisible(
            frame: CGRect(origin: CGPoint(x: 1500, y: 480), size: size),
            visibleBounds: display
        )
        XCTAssertEqual(bottomOut?.maxY, display.maxY, "the bottom row must stay reachable")
        XCTAssertTrue(display.contains(bottomOut!), "\(bottomOut!) is not fully on-screen")

        // A panel that fits is left untouched (no per-refresh setFrame churn).
        let inside = CGRect(origin: CGPoint(x: 1500, y: 300), size: size)
        XCTAssertNil(VirtualPanelResize.clampedToVisible(frame: inside, visibleBounds: display))
    }

    func testStrayPanelClampsToEdgesOnLeftAndOversizedCases() {
        let display = CGRect(x: 1440, y: 0, width: 1080, height: 720)
        let size = CGSize(width: 520, height: 260)

        // Slid past the left edge of the secondary display.
        let left = VirtualPanelResize.clampedToVisible(
            frame: CGRect(origin: CGPoint(x: 1300, y: 300), size: size),
            visibleBounds: display
        )
        XCTAssertEqual(left?.minX, display.minX + 16)

        // Taller than the display: pinned to the inset origin so the top (the
        // drag handle) stays visible; full containment is impossible.
        let oversized = VirtualPanelResize.clampedToVisible(
            frame: CGRect(origin: CGPoint(x: 1500, y: -400), size: CGSize(width: 520, height: 900)),
            visibleBounds: display
        )
        XCTAssertEqual(oversized?.minY, 16)
        XCTAssertEqual(oversized?.minX, 1500, "x already fits and must not move")
    }

    // MARK: - Default placement

    func testDefaultTrackpadPlacementFitsTheDisplay() {
        for anchor in [
            CGRect(x: 0, y: 0, width: 1080, height: 720),
            CGRect(x: 1080, y: 0, width: 1920, height: 1080),
            CGRect(x: 0, y: 0, width: 1180, height: 820),
        ] {
            let frame = VirtualPanelPlacement.defaultFrame(kind: .trackpad, anchor: anchor)
            XCTAssertTrue(anchor.contains(frame), "\(frame) escaped \(anchor)")
            XCTAssertEqual(frame.size, VirtualTrackpadLayout.defaultSize)
            XCTAssertEqual(frame.maxX, anchor.maxX - VirtualPanelPlacement.trackpadRightMargin)
            XCTAssertEqual(frame.maxY, anchor.maxY - VirtualPanelPlacement.trackpadBottomMargin)
        }
    }

    func testDefaultPlacementUsesTheAnchorOriginOnASecondaryDisplay() {
        let anchor = CGRect(x: 1080, y: 0, width: 1920, height: 1080)
        let trackpad = VirtualPanelPlacement.defaultFrame(kind: .trackpad, anchor: anchor)
        XCTAssertEqual(trackpad.maxX, anchor.maxX - VirtualPanelPlacement.trackpadRightMargin)
        XCTAssertEqual(trackpad.maxY, anchor.maxY - VirtualPanelPlacement.trackpadBottomMargin)
    }

    // MARK: - Panel hit testing

    func testTopmostPanelWinsOverlap() {
        let frames = [
            VirtualPanelFrame(kind: .trackpad, frame: CGRect(x: 0, y: 0, width: 480, height: 360)),
            VirtualPanelFrame(kind: .keyboard, frame: CGRect(x: 100, y: 900, width: 700, height: 350)),
        ]
        let testing = VirtualPanelHitTesting(frames: frames)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 50, y: 50)), .trackpad)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 300, y: 950)), .keyboard)
        XCTAssertNil(testing.panel(at: CGPoint(x: 1000, y: 500)))
    }

    func testOverlappingPanelsResolveToTheListedLastPanel() {
        let frames = [
            VirtualPanelFrame(kind: .trackpad, frame: CGRect(x: 0, y: 0, width: 480, height: 360)),
            VirtualPanelFrame(kind: .keyboard, frame: CGRect(x: 200, y: 100, width: 700, height: 350)),
        ]
        let testing = VirtualPanelHitTesting(frames: frames)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 250, y: 150)), .keyboard)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 100, y: 150)), .trackpad)
    }

    func testEmptyHitTestingClaimsNothing() {
        XCTAssertNil(VirtualPanelHitTesting(frames: []).panel(at: .zero))
    }

    func testTrackpadProximityHitDoesNotStealKeyboardOnTop() {
        let frames = [
            VirtualPanelFrame(kind: .trackpad, frame: CGRect(x: 100, y: 100, width: 88, height: 88)),
            VirtualPanelFrame(kind: .keyboard, frame: CGRect(x: 160, y: 144, width: 400, height: 200)),
        ]
        let testing = VirtualPanelHitTesting(frames: frames)

        XCTAssertEqual(testing.panel(at: CGPoint(x: 180, y: 180)), .keyboard)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 60, y: 144)), .trackpad)
        XCTAssertNil(testing.panel(at: CGPoint(x: 20, y: 144)))
    }
}
