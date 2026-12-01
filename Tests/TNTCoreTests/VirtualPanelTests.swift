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

    // MARK: - Panel resize math

    func testLeftEdgeResizeKeepsRightEdgeFixed() {
        let frame = CGRect(x: 100, y: 100, width: 480, height: 360)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .left,
            delta: CGSize(width: -40, height: 0),
            minimumSize: CGSize(width: 288, height: 216)
        )
        XCTAssertEqual(resized.maxX, frame.maxX)
        XCTAssertEqual(resized.width, 520)
    }

    func testRightEdgeResizeKeepsLeftEdgeFixed() {
        let frame = CGRect(x: 100, y: 100, width: 480, height: 360)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .right,
            delta: CGSize(width: 40, height: 0),
            minimumSize: CGSize(width: 288, height: 216)
        )
        XCTAssertEqual(resized.minX, frame.minX)
        XCTAssertEqual(resized.width, 520)
    }

    func testBottomEdgeResizeKeepsTopEdgeFixed() {
        let frame = CGRect(x: 100, y: 100, width: 480, height: 360)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .bottom,
            delta: CGSize(width: 0, height: 40),
            minimumSize: CGSize(width: 288, height: 216)
        )
        XCTAssertEqual(resized.minY, frame.minY)
        XCTAssertEqual(resized.height, 400)
    }

    func testResizeRespectsMinimumSize() {
        let frame = CGRect(x: 100, y: 100, width: 480, height: 360)
        let widthShrunk = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .right,
            delta: CGSize(width: -4000, height: 0),
            minimumSize: CGSize(width: 288, height: 216)
        )
        XCTAssertEqual(widthShrunk.width, CGSize(width: 288, height: 216).width)

        let heightShrunk = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .bottom,
            delta: CGSize(width: 0, height: -4000),
            minimumSize: CGSize(width: 288, height: 216)
        )
        XCTAssertEqual(heightShrunk.height, CGSize(width: 288, height: 216).height)
        XCTAssertEqual(heightShrunk.minY, frame.minY, "bottom resize must pin the top edge")
    }

    func testRestoredFrameIsGrownToTheCurrentMinimum() {
        // A frame persisted by the previous (smaller) version must not come
        // back below today's minimum, or the panel would open unusable.
        let restored = VirtualPanelResize.clampedToMinimum(
            frame: CGRect(x: 120, y: 300, width: 200, height: 140),
            minimumSize: CGSize(width: 288, height: 216)
        )
        XCTAssertEqual(restored.origin, CGPoint(x: 120, y: 300))
        XCTAssertEqual(restored.width, CGSize(width: 288, height: 216).width)
        XCTAssertEqual(restored.height, CGSize(width: 288, height: 216).height)

        let large = CGRect(x: 10, y: 20, width: 600, height: 500)
        XCTAssertEqual(
            VirtualPanelResize.clampedToMinimum(frame: large, minimumSize: CGSize(width: 288, height: 216)),
            large
        )
    }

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

    func testKeyboardResizeIsProportionalFromBottom() {
        let frame = CGRect(origin: .zero, size: VirtualKeyboardLayout.defaultSize)
        let resized = VirtualPanelResize.proportionalFromBottom(
            frame: frame,
            deltaHeight: 60,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            minimumHeight: VirtualKeyboardLayout.minimumHeight
        )
        XCTAssertEqual(resized.minY, frame.minY)
        XCTAssertEqual(resized.height, VirtualKeyboardLayout.defaultSize.height + 60)
        XCTAssertEqual(resized.width, resized.height * VirtualKeyboardLayout.aspectRatio)
        XCTAssertEqual(resized.width / resized.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.0001)
    }

    func testKeyboardResizeNeverDropsBelowMinimum() {
        let frame = CGRect(origin: .zero, size: VirtualKeyboardLayout.defaultSize)
        let resized = VirtualPanelResize.proportionalFromBottom(
            frame: frame,
            deltaHeight: -400,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            minimumHeight: VirtualKeyboardLayout.minimumHeight
        )
        XCTAssertEqual(resized.height, VirtualKeyboardLayout.minimumHeight)
        XCTAssertEqual(resized.width / resized.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.0001)
    }

    /// The bottom-handle drag has the same invariant as the auto-placement guard:
    /// the width has the last word. Before the fix the floor was applied after the
    /// width cap and undid it, so a 320 pt wide display got a 360 pt wide panel
    /// whose right edge (368) sat 48 pt off-screen.
    func testKeyboardBottomResizeKeepsTheWidthOnANarrowDisplay() {
        let display = CGRect(x: 0, y: 0, width: 320, height: 240)
        let start = CGRect(x: 68, y: 52, width: 180, height: 120)
        let resized = VirtualPanelResize.proportionalFromBottomClamped(
            frame: start,
            deltaHeight: 30,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            minimumHeight: max(
                AutoKeyboardPlacement.shrinkFloorHeight,
                min(start.height, VirtualKeyboardLayout.minimumHeight)
            ),
            visibleBounds: display
        )
        XCTAssertLessThanOrEqual(resized.maxX, display.maxX)
        XCTAssertTrue(display.contains(resized), "\(resized) is not fully on-screen")
        XCTAssertEqual(resized.minX, start.minX, accuracy: 0.001)
        XCTAssertEqual(resized.minY, start.minY, accuracy: 0.001)
        XCTAssertEqual(
            resized.width / resized.height,
            VirtualKeyboardLayout.aspectRatio,
            accuracy: 0.001,
            "the grid must stay un-distorted"
        )
        // Width wins: the panel had to stay below the 180 pt shrink floor.
        XCTAssertLessThan(resized.height, AutoKeyboardPlacement.shrinkFloorHeight)
    }

    /// Regression guard for the drag path: a display with room for the panel
    /// keeps the same frame it got before the clamp was rewritten. The 400 pt
    /// display caps the width at 392, so the height follows the aspect ratio.
    func testKeyboardBottomResizeIsUnchangedOnRoomierDisplays() {
        let widthCappedHeight = 392 / VirtualKeyboardLayout.aspectRatio
        let cases: [(name: String, display: CGRect, start: CGRect, delta: CGFloat, height: CGFloat)] = [
            ("400×300", CGRect(x: 0, y: 0, width: 400, height: 300), CGRect(x: 8, y: 8, width: 384, height: 192), 60, widthCappedHeight),
            ("1080×720", CGRect(x: 0, y: 0, width: 1080, height: 720), CGRect(x: 288, y: 460, width: 504, height: 252), 60, 260),
        ]
        for testCase in cases {
            let resized = VirtualPanelResize.proportionalFromBottomClamped(
                frame: testCase.start,
                deltaHeight: testCase.delta,
                aspectRatio: VirtualKeyboardLayout.aspectRatio,
                minimumHeight: max(
                    AutoKeyboardPlacement.shrinkFloorHeight,
                    min(testCase.start.height, VirtualKeyboardLayout.minimumHeight)
                ),
                visibleBounds: testCase.display
            )
            XCTAssertEqual(resized.height, testCase.height, accuracy: 0.001, "\(testCase.name)")
            XCTAssertEqual(resized.minY, testCase.start.minY, accuracy: 0.001, "\(testCase.name): the top edge is pinned")
            XCTAssertLessThanOrEqual(resized.maxX, testCase.display.maxX, "\(testCase.name)")
            XCTAssertLessThanOrEqual(resized.maxY, testCase.display.maxY, "\(testCase.name)")
            XCTAssertTrue(testCase.display.contains(resized), "\(testCase.name): \(resized) is not fully on-screen")
        }
    }

    /// Shrinking a bottom-handle drag is still capped by the room below, not by
    /// the width: the last-row keys must not be pushed off the bottom edge.
    func testKeyboardBottomResizeStaysOffTheBottomEdge() {
        let display = CGRect(x: 0, y: 0, width: 1080, height: 720)
        let start = CGRect(x: 288, y: 460, width: 504, height: 252)
        let resized = VirtualPanelResize.proportionalFromBottomClamped(
            frame: start,
            deltaHeight: 400,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            minimumHeight: AutoKeyboardPlacement.shrinkFloorHeight,
            visibleBounds: display
        )
        XCTAssertEqual(resized.maxY, display.maxY, accuracy: 0.001)
        XCTAssertEqual(
            resized.width / resized.height,
            VirtualKeyboardLayout.aspectRatio,
            accuracy: 0.001
        )
    }

    func testDragKeepsPanelInsideVisibleBounds() {
        let frame = CGRect(x: 100, y: 200, width: 480, height: 360)
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let dragged = VirtualPanelResize.dragged(
            frame: frame,
            delta: CGSize(width: 5000, height: 5000),
            handleHeight: 26,
            visibleBounds: bounds
        )
        XCTAssertLessThanOrEqual(dragged.maxX, bounds.maxX)
        XCTAssertLessThanOrEqual(dragged.maxY, bounds.maxY)

        let draggedBack = VirtualPanelResize.dragged(
            frame: dragged,
            delta: CGSize(width: -5000, height: -5000),
            handleHeight: 26,
            visibleBounds: bounds
        )
        XCTAssertGreaterThanOrEqual(draggedBack.minX, bounds.minX)
        XCTAssertGreaterThanOrEqual(draggedBack.minY, bounds.minY)
    }

    // MARK: - Chrome drag delta

    /// The regression this section exists for: a chrome drag was measured in the
    /// panel window's local coordinates, but the window moves on every step of the
    /// drag, so the delta was re-based against an origin that had just moved. The
    /// panel travelled at half speed — one step moving, the next not.
    func testDragDeltaComesFromGlobalMovementNotLocalRebasing() {
        let start = CGPoint(x: 445, y: 515)
        let stroke = (1...6).map { CGPoint(x: 445, y: 515 - Double(10 * $0)) }
        var frame = CGRect(x: 240, y: 507, width: 410, height: 205)
        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 720)

        var previous = start
        var perStep: [CGFloat] = []
        for point in stroke {
            let delta = VirtualPanelDragDelta.between(previous, point)
            XCTAssertEqual(delta.height, -10, accuracy: 0.001, "every frame must move by the finger's own travel")
            frame = VirtualPanelResize.dragged(
                frame: frame,
                delta: delta,
                handleHeight: VirtualKeyboardLayout.handleHeight,
                visibleBounds: bounds
            )
            perStep.append(frame.minY)
            previous = point
        }
        XCTAssertEqual(perStep, [497, 487, 477, 467, 457, 447], "no step may be a no-op")
        XCTAssertEqual(
            frame.minY,
            start.y + VirtualPanelDragDelta.total(of: [start] + stroke).height - (515 - 507),
            accuracy: 0.001
        )
        XCTAssertEqual(507 - frame.minY, 60, accuracy: 0.001, "6 frames of -10 must total -60")
    }

    /// The same 1:1 rule downward, on a panel that still has room below it.
    func testDragDeltaDownwardIsOneToOne() {
        let start = CGPoint(x: 445, y: 300)
        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 720)
        var frame = CGRect(x: 240, y: 300, width: 410, height: 205)
        var previous = start
        var steps: [CGFloat] = []
        for i in 1...6 {
            let point = CGPoint(x: 445, y: 300 + Double(10 * i))
            let delta = VirtualPanelDragDelta.between(previous, point)
            XCTAssertEqual(delta.height, 10, accuracy: 0.001)
            frame = VirtualPanelResize.dragged(
                frame: frame,
                delta: delta,
                handleHeight: VirtualKeyboardLayout.handleHeight,
                visibleBounds: bounds
            )
            steps.append(frame.minY)
            previous = point
        }
        XCTAssertEqual(steps, [310, 320, 330, 340, 350, 360], "no step may be a no-op or scaled")
        XCTAssertEqual(frame.minY - 300, 60, accuracy: 0.001, "6 frames of +10 must total +60")
        XCTAssertLessThanOrEqual(frame.maxY, bounds.maxY)
    }

    /// Dragging the panel into the bottom edge is still clamped: the clamp absorbs
    /// the remaining finger travel instead of letting the panel leave the display,
    /// and it never moves the panel back in the opposite direction.
    func testDragIsStillClampedAtTheDisplayEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 720)
        // The keyboard already sits 8 pt above the bottom edge; its height caps
        // the lowest legal origin at 720 - 205 = 515.
        var frame = CGRect(x: 240, y: 507, width: 410, height: 205)
        var previous = CGPoint(x: 445, y: 300)
        var steps: [CGFloat] = []
        for i in 1...6 {
            let point = CGPoint(x: 445, y: 300 + Double(10 * i))
            let delta = VirtualPanelDragDelta.between(previous, point)
            frame = VirtualPanelResize.dragged(
                frame: frame,
                delta: delta,
                handleHeight: VirtualKeyboardLayout.handleHeight,
                visibleBounds: bounds
            )
            steps.append(frame.minY)
            previous = point
        }
        XCTAssertEqual(steps, [515, 515, 515, 515, 515, 515])
        XCTAssertEqual(frame.maxY, bounds.maxY, accuracy: 0.001)
        // The clamp never moves back up past where the finger started.
        XCTAssertGreaterThanOrEqual(frame.minY, 507)
    }

    /// Bottom-grip resize: the keyboard's height must follow the finger's global
    /// travel 1:1 (the width follows the aspect ratio).
    func testBottomResizeDeltaIsOneToOneInHeight() {
        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 720)
        var frame = CGRect(x: 240, y: 400, width: 410, height: 205)
        var previous = CGPoint(x: 445, y: 605)
        var heights: [CGFloat] = []
        for i in 1...6 {
            let point = CGPoint(x: 445, y: 605 + Double(10 * i))
            let delta = VirtualPanelDragDelta.between(previous, point)
            XCTAssertEqual(delta.height, 10, accuracy: 0.001)
            frame = VirtualPanelResize.proportionalFromBottomClamped(
                frame: frame,
                deltaHeight: delta.height,
                aspectRatio: VirtualKeyboardLayout.aspectRatio,
                minimumHeight: AutoKeyboardPlacement.shrinkFloorHeight,
                visibleBounds: bounds
            )
            heights.append(frame.height)
            previous = point
        }
        XCTAssertEqual(heights, [215, 225, 235, 245, 255, 265], "every frame must grow by the finger's own travel")
        XCTAssertEqual(frame.height - 205, 60, accuracy: 0.001)
        XCTAssertEqual(frame.width / frame.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.001)
        XCTAssertLessThanOrEqual(frame.maxY, bounds.maxY)
    }

    /// Resizing past the bottom edge is clamped by the room left, and shrinking is
    /// still stopped by the shrink floor — the resize must not overshoot either way.
    func testBottomResizeClampsAtTheEdgeAndTheFloor() {
        let bounds = CGRect(x: 0, y: 0, width: 1080, height: 720)
        // Growing: the keyboard sits at y=507, so 213 pt is all the room there is.
        var frame = CGRect(x: 240, y: 507, width: 410, height: 205)
        var previous = CGPoint(x: 445, y: 712)
        var heights: [CGFloat] = []
        for i in 1...6 {
            let point = CGPoint(x: 445, y: 712 + Double(10 * i))
            frame = VirtualPanelResize.proportionalFromBottomClamped(
                frame: frame,
                deltaHeight: VirtualPanelDragDelta.between(previous, point).height,
                aspectRatio: VirtualKeyboardLayout.aspectRatio,
                minimumHeight: AutoKeyboardPlacement.shrinkFloorHeight,
                visibleBounds: bounds
            )
            heights.append(frame.height)
            previous = point
        }
        XCTAssertEqual(heights, [213, 213, 213, 213, 213, 213])
        XCTAssertEqual(frame.maxY, bounds.maxY, accuracy: 0.001)
        XCTAssertEqual(frame.width / frame.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.001)

        // Shrinking: the floor stops it at `shrinkFloorHeight`, not at zero.
        var shrinking = CGRect(x: 240, y: 507, width: 410, height: 205)
        for _ in 1...6 {
            shrinking = VirtualPanelResize.proportionalFromBottomClamped(
                frame: shrinking,
                deltaHeight: -10,
                aspectRatio: VirtualKeyboardLayout.aspectRatio,
                minimumHeight: AutoKeyboardPlacement.shrinkFloorHeight,
                visibleBounds: bounds
            )
        }
        XCTAssertEqual(shrinking.height, AutoKeyboardPlacement.shrinkFloorHeight, accuracy: 0.001)
        XCTAssertEqual(shrinking.width / shrinking.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.001)
    }

    func testDragDeltaOfASingleStationaryFrameIsZero() {
        let point = CGPoint(x: 445, y: 515)
        XCTAssertEqual(VirtualPanelDragDelta.between(point, point), .zero)
        XCTAssertEqual(VirtualPanelDragDelta.total(of: []), .zero)
        XCTAssertEqual(VirtualPanelDragDelta.total(of: [point]), .zero)
        XCTAssertEqual(VirtualPanelDragDelta.total(of: [point, CGPoint(x: 445, y: 455)]).height, -60)
    }

    // MARK: - Narrow display width guard

    /// The solver only works on the field it was given; the panel's fixed aspect
    /// ratio means the height decides the width, so a display too narrow for the
    /// shrink floor must lose height rather than hang off the right edge. Before
    /// the fix the floor was applied after the width cap, undoing it: a 320 pt
    /// wide display got a 360 pt wide panel (48 pt off-screen), 360 pt got 8 pt.
    func testNarrowDisplayCapsTheWidthEvenBelowTheShrinkFloor() {
        let cases: [(name: String, display: CGRect, field: CGRect)] = [
            ("240×240", CGRect(x: 0, y: 0, width: 240, height: 240), CGRect(x: 20, y: 100, width: 160, height: 40)),
            ("250×240", CGRect(x: 0, y: 0, width: 250, height: 240), CGRect(x: 30, y: 100, width: 160, height: 40)),
        ]
        for testCase in cases {
            let solved = AutoKeyboardPlacement.solve(
                fieldFrame: testCase.field,
                keyboardSize: VirtualKeyboardLayout.defaultSize,
                displayBounds: testCase.display
            )
            let applied = AutoKeyboardPlacement.fittedToDisplay(
                frame: solved.frame,
                aspectRatio: VirtualKeyboardLayout.aspectRatio,
                bounds: testCase.display
            )
            XCTAssertLessThanOrEqual(
                applied.maxX,
                testCase.display.maxX,
                "\(testCase.name): applied \(applied) escapes the display on the right"
            )
            XCTAssertTrue(testCase.display.contains(applied), "\(testCase.name): \(applied) is not fully on-screen")
            XCTAssertEqual(applied.minX, solved.frame.minX, accuracy: 0.001)
            XCTAssertEqual(applied.minY, solved.frame.minY, accuracy: 0.001)
            XCTAssertEqual(
                applied.width / applied.height,
                VirtualKeyboardLayout.aspectRatio,
                accuracy: 0.001,
                "\(testCase.name): the grid must stay un-distorted"
            )
            XCTAssertLessThan(
                applied.height,
                AutoKeyboardPlacement.shrinkFloorHeight,
                "\(testCase.name): width must win over the floor on a display this narrow"
            )
        }
    }

    /// Regression guard: displays wide enough for the floor keep the solver's
    /// frame untouched, so the 1080×720 device screen and the 400×300 portrait
    /// case keep the sizes measured in the previous round.
    func testWidthGuardLeavesRoomierDisplaysUnchanged() {
        let cases: [(name: String, display: CGRect, field: CGRect)] = [
            ("400×300", CGRect(x: 0, y: 0, width: 400, height: 300), CGRect(x: 100, y: 210, width: 200, height: 40)),
            ("1080×720", CGRect(x: 0, y: 0, width: 1080, height: 720), CGRect(x: 160, y: 270, width: 760, height: 180)),
        ]
        for testCase in cases {
            let solved = AutoKeyboardPlacement.solve(
                fieldFrame: testCase.field,
                keyboardSize: VirtualKeyboardLayout.defaultSize,
                displayBounds: testCase.display
            )
            let applied = AutoKeyboardPlacement.fittedToDisplay(
                frame: solved.frame,
                aspectRatio: VirtualKeyboardLayout.aspectRatio,
                bounds: testCase.display
            )
            XCTAssertTrue(testCase.display.contains(applied), "\(testCase.name): \(applied) is not fully on-screen")
            XCTAssertEqual(
                applied.width / applied.height,
                VirtualKeyboardLayout.aspectRatio,
                accuracy: 0.001,
                "\(testCase.name): the width guard keeps the grid undistorted"
            )
        }
    }

    /// The floor is still the floor: with no display bounds there is no width to
    /// respect, and a solver frame below it is lifted back up as before.
    func testWidthGuardKeepsTheFloorWhenTheDisplayIsUnknown() {
        let short = CGRect(x: 40, y: 20, width: 300, height: 150)
        let applied = AutoKeyboardPlacement.fittedToDisplay(
            frame: short,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            bounds: .null
        )
        XCTAssertEqual(applied.height, AutoKeyboardPlacement.shrinkFloorHeight)
        XCTAssertEqual(applied.width, AutoKeyboardPlacement.shrinkFloorHeight * VirtualKeyboardLayout.aspectRatio)
        XCTAssertEqual(applied.origin, short.origin)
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

    func testDefaultKeyboardPlacementIsCentredAndProportional() {
        let anchor = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = VirtualPanelPlacement.defaultFrame(kind: .keyboard, anchor: anchor)
        XCTAssertEqual(frame.midX, anchor.midX, accuracy: 1)
        XCTAssertTrue(anchor.contains(frame))
        XCTAssertEqual(frame.width / frame.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.001)
        XCTAssertEqual(frame.maxY, anchor.maxY - VirtualPanelPlacement.margin)
    }

    func testDefaultPlacementShrinksOnATinyDisplayWithoutBreakingAspect() {
        let anchor = CGRect(x: 0, y: 0, width: 520, height: 400)
        let frame = VirtualPanelPlacement.defaultFrame(kind: .keyboard, anchor: anchor)
        XCTAssertLessThanOrEqual(frame.width, anchor.width)
        XCTAssertEqual(frame.width / frame.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(frame.height, VirtualKeyboardLayout.minimumHeight)
    }

    func testDefaultPlacementUsesTheAnchorOriginOnASecondaryDisplay() {
        let anchor = CGRect(x: 1080, y: 0, width: 1920, height: 1080)
        let trackpad = VirtualPanelPlacement.defaultFrame(kind: .trackpad, anchor: anchor)
        XCTAssertEqual(trackpad.maxX, anchor.maxX - VirtualPanelPlacement.trackpadRightMargin)
        XCTAssertEqual(trackpad.maxY, anchor.maxY - VirtualPanelPlacement.trackpadBottomMargin)
    }

    // MARK: - Keyboard layout

    private func keyboardLayout(
        mode: VirtualKeyboardMode,
        size: CGSize? = nil,
        isShifted: Bool = false,
        modifiers: VirtualModifiers = [],
        lastArmedModifierSide: VirtualModifierSide? = nil
    ) -> VirtualKeyboardLayout {
        let size = size ?? VirtualKeyboardLayout.defaultSize
        return VirtualKeyboardLayout(
            bounds: CGRect(origin: .zero, size: size),
            mode: mode,
            isShifted: isShifted,
            modifiers: modifiers,
            lastArmedModifierSide: lastArmedModifierSide
        )
    }

    /// A row's keys, top to bottom, grouped by row index. Rows are recognised by
    /// their y origin, so the tests can assert "which row is this key on?"
    /// without reaching into the layout's private row tables.
    private struct Row {
        let index: Int
        let keys: [VirtualKey]
        let frames: [CGRect]
    }

    private func rows(_ layout: VirtualKeyboardLayout) -> [Row] {
        var ordered: [CGFloat] = []
        for frame in layout.keys.map(\.frame) where !ordered.contains(where: { abs($0 - frame.minY) < 0.5 }) {
            ordered.append(frame.minY)
        }
        let yValues = ordered.sorted()
        return yValues.enumerated().map { index, y in
            let entries = layout.keys.filter { abs($0.frame.minY - y) < 0.5 }
            return Row(index: index, keys: entries.map(\.key), frames: entries.map(\.frame))
        }
    }

    private func rowIndex(of key: VirtualKey, in layout: VirtualKeyboardLayout) -> Int? {
        rows(layout).first { $0.keys.contains(key) }?.index
    }

    private func midpoint(_ rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX, y: rect.midY)
    }

    func testEveryLayoutRowFitsTheSharedUnitGrid() {
        for mode in VirtualKeyboardMode.allCases {
            for row in 0..<4 {
                guard let units = VirtualKeyboardLayout.totalUnits(mode: mode, row: row) else {
                    return XCTFail("missing row")
                }
                XCTAssertLessThanOrEqual(
                    units,
                    VirtualKeyboardLayout.maximumUnits + 0.001,
                    "\(mode) row \(row) must not overflow the \(VirtualKeyboardLayout.maximumUnits)-unit grid"
                )
            }
        }
    }

    func testDefaultKeyboardIsPhoneSized() {
        XCTAssertEqual(VirtualKeyboardLayout.defaultSize, CGSize(width: 520, height: 240))
        XCTAssertEqual(VirtualKeyboardLayout.minimumHeight, 180)
    }

    func testKeyboardHideButtonHasItsOwnHitTargetInsideTheHandle() {
        for size in [VirtualKeyboardLayout.defaultSize, CGSize(width: 360, height: 180)] {
            let layout = keyboardLayout(mode: .letters, size: size)
            XCTAssertTrue(layout.handleRect.contains(layout.hideButtonRect))
            XCTAssertFalse(layout.dragHandleRect.intersects(layout.hideButtonRect))
            XCTAssertTrue(layout.dragHandleRect.contains(CGPoint(x: layout.bounds.midX, y: 6)))
            XCTAssertNil(layout.key(at: CGPoint(x: layout.hideButtonRect.midX, y: layout.hideButtonRect.midY)))
            XCTAssertEqual(layout.handleIndicatorRect.midX, layout.dragHandleRect.midX, accuracy: 0.001)
        }
    }

    func testLetterRowsFollowTheIPhoneRowOrder() {
        let rows = self.rows(keyboardLayout(mode: .letters))
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[0].keys, Array("qwertyuiop").map { .letter($0) })
        XCTAssertEqual(rows[1].keys, Array("asdfghjkl").map { .letter($0) })
        XCTAssertEqual(rows[2].keys, [.shift] + Array("zxcvbnm").map { .letter($0) } + [.delete])
        XCTAssertEqual(rows[3].keys, [
            .modifier(.control, .left), .modifier(.option, .left), .modifier(.command, .left),
            .mode(.numeric), .space, .inputSource, .returnKey,
        ])
    }

    func testShiftIsTheOnlyCaseKeyOnTheLetterPage() {
        let keys = keyboardLayout(mode: .letters).keys.map(\.key)
        XCTAssertEqual(keys.filter { $0 == .shift || $0 == .rightShift }.count, 1, "single left ⇧")
        XCTAssertFalse(keys.contains(.tab), "the phone layout has no Tab key")
        XCTAssertFalse(keys.contains(.capsLock), "caps lock comes from double-tapping ⇧")
        XCTAssertFalse(keys.contains(.rightShift))
    }

    func testCenteredHomeRowHasSymmetricMargins() {
        let layout = keyboardLayout(mode: .letters)
        let homeRow = rows(layout)[1]
        let left = homeRow.frames.first!.minX
        let right = homeRow.frames.last!.maxX
        XCTAssertEqual(left - layout.bounds.minX, layout.bounds.maxX - right, accuracy: 0.01)
        // The centered row keeps the shared gap, not the spread gap.
        let gaps = zip(homeRow.frames, homeRow.frames.dropFirst()).map { $1.minX - $0.maxX }
        for gap in gaps {
            XCTAssertEqual(gap, VirtualKeyboardLayout.keyGap, accuracy: 0.01)
        }
    }

    func testSpreadRowsEndAtTheGridEdges() {
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            let right = layout.bounds.maxX - VirtualKeyboardLayout.padding
            for row in rows(layout) {
                let units = row.frames.reduce(0) { $0 + $1.width }
                let isCenteredRow = mode == .letters && row.index == 1
                    || mode == .numeric && row.index == 2
                    || mode == .symbols && (row.index == 1 || row.index == 2)
                if isCenteredRow && units < (right - layout.bounds.minX - VirtualKeyboardLayout.padding) {
                    continue // centered rows keep their margins
                }
                XCTAssertEqual(row.frames.last?.maxX ?? 0, right, accuracy: 0.01, "\(mode) row \(row.index)")
            }
        }
    }

    func testControlOptionCommandLiveOnlyOnTheBottomRow() {
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            let rows = self.rows(layout)
            for row in rows {
                let modifiers = row.keys.compactMap { key -> VirtualModifier? in
                    if case .modifier(let modifier, _) = key { return modifier }
                    return nil
                }
                if row.index != 3 {
                    XCTAssertTrue(modifiers.isEmpty, "\(mode) row \(row.index) must not carry ⌘/⌥/⌃")
                } else {
                    XCTAssertTrue(modifiers.contains(.command))
                    XCTAssertTrue(modifiers.contains(.option))
                    XCTAssertTrue(modifiers.contains(.control))
                }
            }
            // Only the left modifier cluster is shown.
            let keys = layout.keys.map(\.key)
            XCTAssertEqual(keys.filter { $0 == .modifier(.control, .left) }.count, 1)
            XCTAssertEqual(keys.filter { $0 == .modifier(.control, .right) }.count, 0, "\(mode) has no right ⌃")
            XCTAssertEqual(keys.filter { $0 == .modifier(.command, .left) }.count, 1)
            XCTAssertEqual(keys.filter { $0 == .modifier(.command, .right) }.count, 0)
            XCTAssertEqual(keys.filter { $0 == .modifier(.option, .left) }.count, 1)
            XCTAssertEqual(keys.filter { $0 == .modifier(.option, .right) }.count, 0)
        }
    }

    func testDeleteMirrorsShiftAroundTheBottomLetters() {
        let layout = keyboardLayout(mode: .letters)
        let row = rows(layout)[2]
        XCTAssertEqual(row.keys.first, .shift)
        XCTAssertEqual(row.keys.last, .delete)
        let shift = layout.frame(for: .shift)!
        let delete = layout.frame(for: .delete)!
        XCTAssertEqual(shift.width, delete.width, accuracy: 0.01, "⇧ and ⌫ share one width")
        let lettersWidth = rows(layout)[0].frames.reduce(0) { $0 + $1.width }
        XCTAssertEqual(
            shift.minX, layout.bounds.maxX - delete.maxX, accuracy: 0.01,
            "⇧ and ⌫ are symmetric around the letter block"
        )
        XCTAssertGreaterThan(lettersWidth, 0)
    }

    func testEveryPageKeepsADeleteKey() {
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            XCTAssertTrue(layout.keys.contains { $0.key == .delete }, "\(mode) needs ⌫")
        }
    }

    func testReturnSitsAtTheRightEndOfTheBottomRow() {
        for mode in VirtualKeyboardMode.allCases {
            let returnRow = rows(keyboardLayout(mode: mode)).first { $0.keys.contains(.returnKey) }
            XCTAssertEqual(returnRow?.index, 3)
            XCTAssertEqual(returnRow?.keys.last, .returnKey)
        }
    }

    func testLetterGridHasAllTwentySixLettersAndNoPunctuation() {
        let layout = keyboardLayout(mode: .letters)
        let letters = layout.keys.compactMap { key -> Character? in
            if case .letter(let character) = key.key { return character }
            return nil
        }
        XCTAssertEqual(Set(letters), Set("abcdefghijklmnopqrstuvwxyz"))
        let symbols = layout.keys.compactMap { key -> String? in
            if case .symbol(let symbol) = key.key { return symbol }
            return nil
        }
        XCTAssertTrue(symbols.isEmpty, "the phone letter grid carries no symbol keys: \(symbols)")
    }

    func testShiftedLayerMatchesTheUsKeyboardForChordCharacters() {
        // The letters grid shows no digit/symbol keys any more, but chords like
        // `⌘⇧1` still resolve through the US-ANSI shift table — the mapping
        // lives on the key codes, not on the layout.
        let shifted = keyboardLayout(mode: .letters, isShifted: true)
        for (key, character) in [(VirtualKey.letter("a"), "A"), (.letter("z"), "Z")] {
            XCTAssertEqual(shifted.label(for: key), character)
        }
        XCTAssertEqual(VirtualKeyCode.shifted("1"), "!")
        XCTAssertEqual(VirtualKeyCode.shifted("-"), "_")
        XCTAssertEqual(VirtualKeyCode.shifted("/"), "?")
    }

    func testShiftedCharacterStrokesMatchThePhysicalUsKey() {
        // Labels only prove what is drawn; the stroke is what reaches apps.
        // Lock every shifted symbol to the same physical key as its unshifted
        // base (US ANSI), so a wrong key code like `&` → 8 can never pass.
        let pairs: [(base: Character, shifted: Character, keyCode: CGKeyCode)] = [
            ("`", "~", 50), ("1", "!", 18), ("2", "@", 19), ("3", "#", 20),
            ("4", "$", 21), ("5", "%", 23), ("6", "^", 22), ("7", "&", 26),
            ("8", "*", 28), ("9", "(", 25), ("0", ")", 29), ("-", "_", 27),
            ("=", "+", 24), ("[", "{", 33), ("]", "}", 30), ("\\", "|", 42),
            (";", ":", 41), ("'", "\"", 39), (",", "<", 43), (".", ">", 47),
            ("/", "?", 44),
        ]
        for pair in pairs {
            XCTAssertEqual(
                VirtualKeyCode.forCharacter(pair.base),
                VirtualKeyCode(pair.keyCode),
                "\(pair.base) must be key \(pair.keyCode) without ⇧"
            )
            XCTAssertEqual(
                VirtualKeyCode.forCharacter(pair.shifted),
                VirtualKeyCode(pair.keyCode, requiresShift: true),
                "\(pair.shifted) must be ⇧+key \(pair.keyCode)"
            )
        }
    }

    func testShiftedLettersUppercaseAndUnmappedSymbolsStayPut() {
        let plain = keyboardLayout(mode: .letters)
        let shifted = keyboardLayout(mode: .letters, isShifted: true)
        XCTAssertEqual(plain.label(for: .letter("a")), "a")
        XCTAssertEqual(shifted.label(for: .letter("a")), "A")
        XCTAssertEqual(plain.label(for: .mode(.symbols)), "#+=")
        XCTAssertEqual(shifted.label(for: .mode(.symbols)), "#+=")
        XCTAssertEqual(shifted.label(for: .delete), "⌫")
    }

    func testShiftTypesTheShiftedCharacterAndClears() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.digit(1)), .key(VirtualKeyCode.forCharacter("1")!, .shift))
        XCTAssertFalse(state.isShifted, "⇧ is one-shot")
        XCTAssertEqual(state.press(.digit(1)), .key(VirtualKeyCode.forCharacter("1")!, []))
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.symbol(",")), .key(VirtualKeyCode.forCharacter(",")!, .shift))
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.symbol("/")), .key(VirtualKeyCode.forCharacter("/")!, .shift))
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.letter("z")), .key(VirtualKeyCode.forLetter("z")!, .shift))
    }

    func testShiftedDigitInAChordUsesThePhysicalKeyWithFlags() {
        // `⌘⇧1` must post key code 18 with ⌘+⇧, not a Unicode "!": a real
        // shortcut only fires from the physical key plus flags.
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.command, .left))
        _ = state.press(.shift)
        let stroke = state.press(.digit(1))
        XCTAssertEqual(stroke, .key(VirtualKeyCode.forCharacter("1")!, [.command, .shift]))
        XCTAssertTrue(state.modifiers.isEmpty)
        XCTAssertFalse(state.isShifted)
    }

    func testEveryLayoutOffersTheNextLayerLikeThePhone() {
        // letters → 123, 123 → #+=, #+= → ABC: the iPhone cycle, one mode key
        // per bottom row next to the modifiers.
        let expected: [VirtualKeyboardMode: VirtualKeyboardMode] = [
            .letters: .numeric, .numeric: .symbols, .symbols: .letters,
        ]
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            let modes = Set(layout.keys.compactMap { key -> VirtualKeyboardMode? in
                if case .mode(let next) = key.key { return next }
                return nil
            })
            XCTAssertEqual(modes, [expected[mode]!], "\(mode) carries exactly one mode key")
            let bottom = rows(layout).last
            XCTAssertEqual(bottom?.keys[3], .mode(expected[mode]!))
            XCTAssertEqual(bottom?.keys[5], .inputSource)
            XCTAssertEqual(bottom?.keys.last, .returnKey)
        }
    }

    func testNumericGridMatchesThePhoneNumberLayer() {
        let layout = keyboardLayout(mode: .numeric)
        let digits = layout.keys.compactMap { key -> Int? in
            if case .digit(let value) = key.key { return value }
            return nil
        }
        XCTAssertEqual(Set(digits), Set(0...9))
        let symbols = Set(layout.keys.compactMap { key -> String? in
            if case .symbol(let symbol) = key.key { return symbol }
            return nil
        })
        let required: Set<String> = ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\"", ".", ",", "?", "!", "'"]
        XCTAssertTrue(symbols.isSuperset(of: required), "missing \(required.subtracting(symbols))")
    }

    func testSymbolPadCarriesTheMacShiftPairsAndExtras() {
        let layout = keyboardLayout(mode: .symbols)
        let symbols = layout.keys.compactMap { key -> String? in
            if case .symbol(let symbol) = key.key { return symbol }
            return nil
        }
        let required: Set<String> = [
            "[", "]", "{", "}", "#", "%", "^", "*", "+", "=", "\\", "|", "~",
            "€", "£", "¥", "•", "°", "…", "©", "®", "™", "§", "¶", "≠", "≈", "←", "→",
        ]
        XCTAssertTrue(Set(symbols).isSuperset(of: required), "missing \(required.subtracting(symbols))")
        XCTAssertEqual(symbols.count, Set(symbols).count, "no duplicate symbol keys")
    }

    func testKeyHitTestingMatchesDrawnFrames() {
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            for (key, frame) in layout.keys {
                XCTAssertEqual(layout.key(at: CGPoint(x: frame.midX, y: frame.midY)), key)
            }
        }
    }

    func testHandleAndGripAreNotKeys() {
        let layout = keyboardLayout(mode: .letters)
        XCTAssertNil(layout.key(at: CGPoint(x: layout.bounds.midX, y: 6)))
        XCTAssertNil(layout.key(at: CGPoint(x: layout.bounds.midX, y: layout.bounds.maxY - 4)))
    }

    func testKeysNeverOverlap() {
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            let frames = layout.keys.map(\.frame)
            for index in frames.indices {
                for other in frames.indices where other > index {
                    XCTAssertFalse(
                        frames[index].intersects(frames[other]),
                        "keys must not overlap in \(mode): \(frames[index]) / \(frames[other])"
                    )
                }
            }
        }
    }

    func testKeysStayInsideThePanelAtEverySize() {
        for mode in VirtualKeyboardMode.allCases {
            let heights = [VirtualKeyboardLayout.minimumHeight, VirtualKeyboardLayout.defaultSize.height, 420]
            for height in heights {
                let layout = keyboardLayout(
                    mode: mode,
                    size: CGSize(width: height * VirtualKeyboardLayout.aspectRatio, height: height)
                )
                for (key, frame) in layout.keys {
                    XCTAssertTrue(
                        layout.bounds.contains(frame),
                        "\(mode) key \(key) at \(frame) escaped \(layout.bounds)"
                    )
                    XCTAssertGreaterThan(frame.width, 0)
                    XCTAssertGreaterThan(frame.height, 0)
                }
            }
        }
    }

    func testKeysStayUsableAtTheMinimumHeight() {
        let height = VirtualKeyboardLayout.minimumHeight
        let size = CGSize(width: height * VirtualKeyboardLayout.aspectRatio, height: height)
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode, size: size)
            XCTAssertGreaterThanOrEqual(layout.keys.map(\.frame.width).min() ?? 0, 14)
            XCTAssertGreaterThanOrEqual(layout.keys.map(\.frame.height).min() ?? 0, 24)
        }
    }

    func testKeySizeIsStableAcrossModes() {
        let layouts = VirtualKeyboardMode.allCases.map { keyboardLayout(mode: $0) }
        let unit = layouts[0].frame(for: .letter("q"))!.width
        for layout in layouts {
            let rowHeight = layout.keys.first!.frame.height
            XCTAssertEqual(rowHeight, layouts[0].keys.first!.frame.height, accuracy: 0.01)
            XCTAssertEqual(layout.frame(for: .space)!.width / unit, 3.6, accuracy: 0.01)
            XCTAssertEqual(layout.frame(for: .returnKey)!.width / unit, 1.7, accuracy: 0.01)
        }
        // ⇧/⌫ are wider than letters on the letters page; the pads carry them
        // as one-unit keys inside their centered rows.
        XCTAssertEqual(layouts[0].frame(for: .shift)!.width / unit, 1.35, accuracy: 0.01)
        XCTAssertEqual(layouts[0].frame(for: .delete)!.width / unit, 1.35, accuracy: 0.01)
        XCTAssertEqual(layouts[1].frame(for: .delete)!.width / unit, 1, accuracy: 0.01)
        // Every one-unit key is the same physical size on every page.
        XCTAssertEqual(layouts[1].frame(for: .digit(5))!.width, unit, accuracy: 0.01)
    }

    func testSharedKeysKeepOneWidthInEveryLayout() {
        let layouts = VirtualKeyboardMode.allCases.map { keyboardLayout(mode: $0) }
        let sharedKeys: [VirtualKey] = [
            .returnKey, .space, .inputSource,
            .modifier(.control, .left), .modifier(.option, .left), .modifier(.command, .left),
        ]
        for key in sharedKeys {
            let widths = layouts.compactMap { $0.frame(for: key)?.width }
            XCTAssertEqual(widths.count, 3, "\(key) must exist in all three layouts")
            for width in widths.dropFirst() {
                XCTAssertEqual(width, widths[0], accuracy: 0.01, "\(key) changes width across layouts")
            }
        }
    }

    func testEveryLayoutHasAReachableReturnKey() {
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            guard let frame = layout.frame(for: .returnKey) else { return XCTFail("\(mode) has no return key") }
            XCTAssertEqual(layout.key(at: CGPoint(x: frame.midX, y: frame.midY)), .returnKey)
            XCTAssertTrue(layout.bounds.contains(frame))
            XCTAssertEqual(rows(layout).first { $0.keys.contains(.returnKey) }?.keys.last, .returnKey)
        }
    }

    func testBottomRowIsTheSharedIPhoneRow() {
        let expectedMode: [VirtualKeyboardMode: VirtualKey] = [
            .letters: .mode(.numeric), .numeric: .mode(.symbols), .symbols: .mode(.letters),
        ]
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            guard let bottom = rows(layout).last else { return XCTFail("no bottom row") }
            XCTAssertEqual(bottom.keys, [
                .modifier(.control, .left), .modifier(.option, .left), .modifier(.command, .left),
                expectedMode[mode]!, .space, .inputSource, .returnKey,
            ])
            XCTAssertEqual(layout.label(for: .inputSource), "中/英")
            XCTAssertTrue(layout.isSecondary(.inputSource))
            let space = layout.frame(for: .space)!
            let widest = bottom.frames.map(\.width).max() ?? 0
            XCTAssertEqual(space.width, widest, accuracy: 0.01, "空格 is the widest bottom key")
        }
    }

    func testNoLayoutShowsTwoKeysWithTheSameLabel() {
        // Mirror `⌘`/`⌥` keys are the one intentional pair: they are two
        // physical keys for one modifier. Every other label must be unique in
        // both the shifted and the unshifted state, or the user sees two
        // identical keys and cannot tell them apart.
        let mirrorLabels: Set<String> = [
            VirtualModifier.command.symbol, VirtualModifier.option.symbol, "⇧",
        ]
        for mode in VirtualKeyboardMode.allCases {
            for isShifted in [false, true] {
                let layout = keyboardLayout(mode: mode, isShifted: isShifted)
                var byLabel: [String: Int] = [:]
                for (key, _) in layout.keys {
                    byLabel[layout.label(for: key), default: 0] += 1
                }
                let duplicates = byLabel
                    .filter { $0.value > 1 && !mirrorLabels.contains($0.key) }
                    .map(\.key)
                    .sorted()
                XCTAssertTrue(
                    duplicates.isEmpty,
                    "\(mode) \(isShifted ? "shifted" : "plain") shows duplicate labels: \(duplicates)"
                )
            }
        }
    }

    func testShiftDoesNotRemapThePadsBecauseTheyAlreadyCarryTheShiftLayer() {
        // `[` and the dedicated `{` key must not both advertise `{`: the pads
        // are built from the shifted characters already, so `⇧` there is inert
        // for character keys.
        let symbols = keyboardLayout(mode: .symbols, isShifted: true)
        XCTAssertEqual(symbols.label(for: .symbol("[")), "[")
        XCTAssertEqual(symbols.label(for: .symbol("{")), "{")
        let numeric = keyboardLayout(mode: .numeric, isShifted: true)
        XCTAssertEqual(numeric.label(for: .digit(3)), "3")
        XCTAssertEqual(numeric.label(for: .symbol("(")), "(")

        var state = VirtualKeyboardState(mode: .symbols, isShifted: true)
        XCTAssertEqual(state.press(.symbol("[")), .key(VirtualKeyCode.forCharacter("[")!, []))
        XCTAssertFalse(state.isShifted, "the press still consumes ⇧")
        state = VirtualKeyboardState(mode: .numeric, isShifted: true)
        XCTAssertEqual(state.press(.digit(3)), .key(VirtualKeyCode.forCharacter("3")!, []))
    }

    func testOnlyTheLastArmedModifierKeyLooksPressed() {
        // macOS treats left/right ⌘ as one modifier, so both keys report the
        // same armed flag. Only the one the user tapped may look pressed; the
        // mirror gets a weaker hint.
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.modifier(.command, .left)))
        XCTAssertTrue(state.isArmed(VirtualModifiers.command))
        XCTAssertEqual(state.lastArmedModifierSide, .left)

        let leftArmed = keyboardLayout(
            mode: .letters,
            modifiers: state.modifiers,
            lastArmedModifierSide: state.lastArmedModifierSide
        )
        XCTAssertTrue(leftArmed.isHighlighted(.modifier(.command, .left)))
        XCTAssertFalse(leftArmed.isHighlighted(.modifier(.command, .right)))
        XCTAssertTrue(leftArmed.isArmedHint(.modifier(.command, .right)))

        // Tapping the mirror key clears the shared flag, exactly like tapping
        // the same physical key twice.
        XCTAssertNil(state.press(.modifier(.command, .right)))
        XCTAssertFalse(state.isArmed(VirtualModifiers.command))
        XCTAssertNil(state.lastArmedModifierSide)

        // The injection semantics are untouched: either side arms ⌘.
        XCTAssertNil(state.press(.modifier(.command, .right)))
        XCTAssertEqual(state.lastArmedModifierSide, .right)
        var armed = state
        XCTAssertEqual(armed.press(.letter("c")), .key(VirtualKeyCode.forLetter("c")!, VirtualModifiers.command))
    }

    func testArmedHintOnlyAppliesToTheOtherSideOfTheSameModifier() {
        let layout = keyboardLayout(
            mode: .letters,
            modifiers: [.command, .option],
            lastArmedModifierSide: .right
        )
        XCTAssertTrue(layout.isHighlighted(.modifier(.command, .right)))
        XCTAssertTrue(layout.isHighlighted(.modifier(.option, .right)))
        XCTAssertTrue(layout.isArmedHint(.modifier(.command, .left)))
        XCTAssertTrue(layout.isArmedHint(.modifier(.option, .left)))
        XCTAssertFalse(layout.isHighlighted(.modifier(.control, .left)))
        XCTAssertFalse(layout.isArmedHint(.modifier(.control, .left)))
        // A modifier that is not armed gets neither highlight nor hint.
        XCTAssertFalse(layout.isArmedHint(.modifier(.command, .right)))
    }

    // MARK: - Long-press variants

    func testVariantTablesCoverTheIPhoneAlternates() {
        XCTAssertEqual(VirtualKeyVariants.letterVariants["e"], "èéêëēėęěẽ")
        XCTAssertEqual(VirtualKeyVariants.letterVariants["n"], "ńñňņ")
        XCTAssertEqual(VirtualKeyVariants.symbolVariants["-"], "–—•")
        XCTAssertEqual(VirtualKeyVariants.symbolVariants["$"], "₽¥€¢£₩")
        // Keys without variants answer nil instead of an empty list.
        XCTAssertNil(VirtualKeyVariants.variants(for: .letter("b")))
        XCTAssertNil(VirtualKeyVariants.variants(for: .letter("q")))
        XCTAssertNil(VirtualKeyVariants.variants(for: .space))
        // Variant sources stay in sync with what the keys can offer.
        for (character, variants) in VirtualKeyVariants.letterVariants {
            XCTAssertEqual(VirtualKeyVariants.variants(for: .letter(character)), Array(variants))
        }
        XCTAssertEqual(VirtualKeyVariants.variants(for: .digit(0)), ["º"])
        XCTAssertEqual(VirtualKeyVariants.variants(for: .symbol("/")), ["\\"])
    }

    func testVariantsFollowTheArmedCase() {
        XCTAssertEqual(VirtualKeyVariants.cased("é", uppercase: true), "É")
        XCTAssertEqual(VirtualKeyVariants.cased("é", uppercase: false), "é")
        XCTAssertEqual(VirtualKeyVariants.cased("ß", uppercase: true), "ẞ", "ß uppercases to two letters in Swift")
        let variants = VirtualKeyVariants.variants(for: .letter("s"))!.map {
            VirtualKeyVariants.cased($0, uppercase: true)
        }
        XCTAssertEqual(variants.contains("ẞ"), true)
    }

    func testPopupGeometryStaysInsideThePanel() throws {
        let layout = keyboardLayout(mode: .letters)
        for (key, frame) in layout.keys {
            let variants = VirtualKeyVariants.variants(for: key) ?? []
            guard !variants.isEmpty else { continue }
            let built = VirtualKeyPopup.build(
                keyFrame: frame,
                baseCharacter: "a",
                variants: variants,
                panelBounds: layout.bounds
            )
            let popup = try XCTUnwrap(built, "\(key) must build a popup")
            XCTAssertTrue(layout.bounds.contains(popup.stripFrame), "\(key) strip escaped the panel")
            // The base key leads the strip, variants follow; cells never overlap
            // each other, so every cell stays independently hittable.
            XCTAssertEqual(popup.chips.first?.isBaseKey, true)
            XCTAssertEqual(popup.chips.count, variants.count + 1)
            let frames = popup.chips.map(\.frame)
            // The last cell shares the strip's right edge up to float noise, so
            // containment is checked with a hair of tolerance.
            let stripWithSlack = popup.stripFrame.insetBy(dx: -0.01, dy: -0.01)
            for index in frames.indices {
                XCTAssertTrue(stripWithSlack.contains(frames[index]))
                for other in frames.indices where other > index {
                    XCTAssertFalse(frames[index].intersects(frames[other]))
                }
            }
        }
    }

    func testPopupHitTestingSelectsVariantsAndBase() {
        let layout = keyboardLayout(mode: .letters)
        let eFrame = layout.frame(for: .letter("e"))!
        let variants = VirtualKeyVariants.variants(for: .letter("e"))!
        let popup = VirtualKeyPopup.build(
            keyFrame: eFrame,
            baseCharacter: "e",
            variants: variants,
            panelBounds: layout.bounds
        )!
        XCTAssertEqual(popup.hit(at: midpoint(popup.chips[0].frame)), .baseKey)
        XCTAssertEqual(popup.hit(at: midpoint(popup.chips[1].frame)), .variant(variants[0]))
        XCTAssertEqual(popup.hit(at: midpoint(popup.chips[2].frame)), .variant(variants[1]))
        XCTAssertEqual(popup.hit(at: CGPoint(x: eFrame.midX, y: eFrame.maxY + 200)), .none)
        XCTAssertEqual(popup.hit(at: midpoint(eFrame)), .none, "the original cell is shadowed by the strip while the popup is up")
    }

    // MARK: - iPhone state gestures

    func testDoubleTapShiftLocksCaps() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift, at: 10)
        XCTAssertTrue(state.isShifted)
        XCTAssertFalse(state.isCapsLocked)
        _ = state.press(.shift, at: 10.2)
        XCTAssertTrue(state.isCapsLocked)
        XCTAssertFalse(state.isShifted, "caps lock replaces the one-shot shift")
        // Typing consumes nothing special: caps keeps uppercasing.
        XCTAssertEqual(state.press(.letter("a")), .key(VirtualKeyCode.forLetter("a")!, .shift))
        XCTAssertTrue(state.isCapsLocked)
    }

    func testSlowSecondShiftTapStaysOneShot() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift, at: 10)
        _ = state.press(.shift, at: 10.5)
        XCTAssertFalse(state.isCapsLocked)
        XCTAssertFalse(state.isShifted, "two separate taps toggle back to lowercase")
    }

    func testTappingShiftWhileCapsLockedUnlocks() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift, at: 10)
        _ = state.press(.shift, at: 10.2)
        XCTAssertTrue(state.isCapsLocked)
        _ = state.press(.shift, at: 11)
        XCTAssertFalse(state.isCapsLocked)
        XCTAssertFalse(state.isShifted, "the tap exits caps without arming shift")
    }

    func testPlainShiftPressesWithoutTimestampsKeepToggling() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        XCTAssertTrue(state.isShifted)
        _ = state.press(.shift)
        XCTAssertFalse(state.isShifted)
        XCTAssertFalse(state.isCapsLocked, "timestamps are required for the caps gesture")
    }

    // MARK: - Keyboard state machine

    func testShiftAppliesToSingleCharacterThenClears() {
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.shift))
        XCTAssertTrue(state.isShifted)
        XCTAssertEqual(state.press(.letter("a")), .key(VirtualKeyCode.forLetter("a")!, .shift))
        XCTAssertFalse(state.isShifted)
        XCTAssertEqual(state.press(.letter("b")), .key(VirtualKeyCode.forLetter("b")!, []))
    }

    func testCapsLockPersistsUntilShiftTapsOutOfIt() {
        // iPhone semantics: double-tap ⇧ locks caps, tapping ⇧ again leaves it.
        var state = VirtualKeyboardState()
        _ = state.press(.shift, at: 10)
        _ = state.press(.shift, at: 10.2)
        XCTAssertTrue(state.isCapsLocked)
        XCTAssertEqual(state.press(.letter("a")), .key(VirtualKeyCode.forLetter("a")!, .shift))
        XCTAssertTrue(state.isCapsLocked, "Caps Lock is sticky, unlike one-shot Shift")
        _ = state.press(.shift, at: 12)
        XCTAssertFalse(state.isCapsLocked)
        XCTAssertEqual(state.press(.letter("b")), .key(VirtualKeyCode.forLetter("b")!, []))
        // The explicit `.capsLock` case still toggles for callers without a
        // timestamped ⇧ (the old Mac-style entry point).
        var macStyle = VirtualKeyboardState()
        _ = macStyle.press(.capsLock)
        XCTAssertTrue(macStyle.isCapsLocked)
        XCTAssertEqual(macStyle.press(.letter("c")), .key(VirtualKeyCode.forLetter("c")!, .shift))
        _ = macStyle.press(.capsLock)
        XCTAssertFalse(macStyle.isCapsLocked)
    }

    func testTabAndRightShiftUseThePhysicalMacSemantics() {
        var state = VirtualKeyboardState()
        XCTAssertEqual(state.press(.tab), .key(.tab, []))
        XCTAssertNil(state.press(.rightShift))
        XCTAssertTrue(state.isShifted)
        XCTAssertEqual(state.press(.tab), .key(.tab, .shift))
        XCTAssertFalse(state.isShifted)
    }

    func testPlainTypingUsesPhysicalKeyEventsForInputMethods() {
        // Direct Unicode insertion prints pinyin letters instead of letting the
        // active Chinese IME compose them. Every ANSI printable key must follow
        // the hardware-key path, including space and number-row candidate keys.
        var state = VirtualKeyboardState()
        for letter in "nihao" {
            XCTAssertEqual(
                state.press(.letter(letter)),
                .key(VirtualKeyCode.forLetter(letter)!, [])
            )
        }
        XCTAssertEqual(state.press(.digit(1)), .key(VirtualKeyCode.forCharacter("1")!, []))
        XCTAssertEqual(state.press(.space), .key(.space, []))

        guard case .key(let code, let modifiers)? = state.press(.letter("n")) else {
            return XCTFail("plain typing must not use a direct Unicode payload")
        }
        let events = VirtualKeyChord.events(keyCode: code.keyCode, modifiers: modifiers)
        XCTAssertEqual(events.map(\.isDown), [true, false])
        XCTAssertTrue(events.allSatisfy { $0.keyCode == VirtualKeyCode.forLetter("n")!.keyCode })
    }

    func testModeToggleIsStickyAndClearsShift() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        XCTAssertNil(state.press(.mode(.symbols)))
        XCTAssertEqual(state.mode, .symbols)
        XCTAssertFalse(state.isShifted)
        XCTAssertEqual(state.press(.symbol("(")), .key(VirtualKeyCode.forCharacter("(")!, .shift))
        XCTAssertNil(state.press(.mode(.numeric)))
        XCTAssertEqual(state.mode, .numeric)
        XCTAssertEqual(state.press(.digit(5)), .key(VirtualKeyCode.forCharacter("5")!, []))
        XCTAssertNil(state.press(.mode(.letters)))
        XCTAssertEqual(state.mode, .letters)
    }

    func testSpaceAndEditingKeysArePhysicalKeyCodes() {
        var state = VirtualKeyboardState()
        XCTAssertEqual(state.press(.space), .key(.space, []))
        XCTAssertEqual(state.press(.delete), .key(VirtualKeyCode.delete, []))
        XCTAssertEqual(state.press(.returnKey), .key(VirtualKeyCode.returnKey, []))
    }

    func testInputSourceButtonPostsTheCapsLockKey() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        _ = state.press(.modifier(.command, .left))

        // The dedicated button is never combined with a sticky modifier. It
        // posts the real Caps Lock keycode so the system IME's "caps lock
        // switches Latin/Chinese" setting does the switching.
        XCTAssertEqual(state.press(.inputSource), .key(.capsLockKey, []))
        XCTAssertFalse(state.isShifted)
        XCTAssertTrue(state.modifiers.isEmpty)

        // It remains a one-touch action in every keyboard layout.
        for mode in VirtualKeyboardMode.allCases {
            state = VirtualKeyboardState(mode: mode, isShifted: false)
            XCTAssertEqual(state.press(.inputSource), .key(.capsLockKey, []), "\(mode)")
        }
    }

    func testCommandSpaceFormsARealChord() {
        // ⌘␣ (Spotlight) and ⌃␣ (input switching) must reach the foreground app
        // as a key chord. Before the fix " " was missing from the key-code table,
        // so ⌘ + space fell through to the Unicode payload: it typed a space and
        // silently swallowed the armed ⌘.
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.modifier(.command, .left)))
        XCTAssertEqual(state.press(.space), .key(VirtualKeyCode.space, VirtualModifiers.command))
        XCTAssertTrue(state.modifiers.isEmpty, "the chord consumes the modifier")
        XCTAssertEqual(VirtualKeyCode.forCharacter(" ")?.keyCode, VirtualKeyCode.space.keyCode)

        var control = VirtualKeyboardState()
        _ = control.press(.modifier(.control, .left))
        XCTAssertEqual(control.press(.space), .key(VirtualKeyCode.space, VirtualModifiers.control))

        // Without a modifier the space bar still uses key code 49 so an input
        // method can consume it to select a candidate.
        var plain = VirtualKeyboardState()
        XCTAssertEqual(plain.press(.space), .key(.space, []))
        // ⇧ has no shifted-space character, but the physical shift flag remains.
        var shifted = VirtualKeyboardState(mode: .letters, isShifted: true)
        XCTAssertEqual(shifted.press(.space), .key(.space, .shift))

        // But ⇧ must reach the flags when a chord is armed: ⌘⇧␣ is a shortcut.
        var commandShift = VirtualKeyboardState()
        _ = commandShift.press(.modifier(.command, .left))
        _ = commandShift.press(.shift)
        XCTAssertEqual(commandShift.press(.space), .key(VirtualKeyCode.space, [.command, .shift]))
    }

    func testSpaceChordInARealLayoutPress() {
        // The same path through the layout, so a broken label or frame lookup
        // cannot hide it: press ⌘ then the space bar key of the letters layout.
        let layout = keyboardLayout(mode: .letters)
        XCTAssertNotNil(layout.frame(for: .modifier(.command, .left)))
        XCTAssertNil(layout.frame(for: .modifier(.command, .right)))
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.modifier(.command, .left)))
        XCTAssertEqual(state.press(.space), .key(VirtualKeyCode.space, VirtualModifiers.command))
    }

    func testShiftUsesTheUsAnsiShiftLayerForDigitsAndSymbols() {
        // `⇧` is the real shift layer now: ⇧3 is `#`, ⇧. is `>`, ⇧5 is `%`.
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.digit(3)), .key(VirtualKeyCode.forCharacter("3")!, .shift))
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.symbol(".")), .key(VirtualKeyCode.forCharacter(".")!, .shift))
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.digit(5)), .key(VirtualKeyCode.forCharacter("5")!, .shift))
        XCTAssertFalse(state.isShifted, "one key consumes the shift")
        // A key with no shift mapping still types itself and clears shift.
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.symbol("#")), .key(VirtualKeyCode.forCharacter("#")!, .shift))
    }

    func testModifierArmsAndCommitsOneCommandChord() {
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.modifier(.command, .left)))
        XCTAssertTrue(state.isArmed(VirtualModifiers.command))
        XCTAssertEqual(
            state.press(.letter("c")),
            .key(VirtualKeyCode.forLetter("c")!, VirtualModifiers.command)
        )
        XCTAssertFalse(state.isArmed(VirtualModifiers.command), "a modifier is a one-shot, like a real ⌘ tap")
        XCTAssertEqual(state.press(.letter("c")), .key(VirtualKeyCode.forLetter("c")!, []))
    }

    func testModifiersStackIntoOneChordAndThenClear() {
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.command, .left))
        _ = state.press(.modifier(.option, .left))
        XCTAssertTrue(state.isArmed([VirtualModifiers.command, VirtualModifiers.option]))
        let stroke = state.press(.letter("v"))
        XCTAssertEqual(stroke, .key(VirtualKeyCode.forLetter("v")!, [VirtualModifiers.command, VirtualModifiers.option]))
        XCTAssertTrue(state.modifiers.isEmpty)
    }

    func testTappingTheSameModifierTwiceCancelsIt() {
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.modifier(.control, .left)))
        XCTAssertTrue(state.isArmed(VirtualModifiers.control))
        XCTAssertNil(state.press(.modifier(.control, .left)))
        XCTAssertFalse(state.isArmed(VirtualModifiers.control))
        XCTAssertEqual(state.press(.letter("a")), .key(VirtualKeyCode.forLetter("a")!, []))
    }

    func testCommandChordsUseRealKeyCodesNotUnicode() {
        // ⌘A / ⌘V / ⌘C must reach the foreground app as shortcuts, so they are
        // physical key codes with flags - a Unicode payload would only type.
        var state = VirtualKeyboardState()
        for (letter, expected) in [("a", 0), ("v", 9), ("c", 8), ("z", 6)] {
            _ = state.press(.modifier(.command, .left))
            let stroke = state.press(.letter(Character(letter)))
            guard case .key(let code, let flags)? = stroke else {
                return XCTFail("⌘\(letter) must be a key event")
            }
            XCTAssertEqual(code.keyCode, UInt16(expected))
            XCTAssertEqual(flags, VirtualModifiers.command)
        }
    }

    func testShiftedPunctuationInAChordCarriesShiftFlagOnlyOnce() {
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.option, .left))
        let stroke = state.press(.symbol("?"))
        XCTAssertEqual(
            stroke,
            .key(VirtualKeyCode.forCharacter("?")!, [VirtualModifiers.option, VirtualModifiers.shift])
        )
    }

    func testDeleteWithModifierKeepsTheModifier() {
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.command, .left))
        XCTAssertEqual(state.press(.delete), .key(VirtualKeyCode.delete, VirtualModifiers.command))
        XCTAssertTrue(state.modifiers.isEmpty)
    }

    func testModeSwitchClearsArmedModifiers() {
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.command, .left))
        _ = state.press(.mode(.numeric))
        XCTAssertFalse(state.isArmed(VirtualModifiers.command))
    }

    // MARK: - Chord event plan

    func testCommandChordHoldsAndReleasesTheModifierKey() {
        let events = VirtualKeyChord.events(keyCode: 8, modifiers: [.command])
        // hold ⌘ → c down → c up → release ⌘
        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events[0].keyCode, VirtualKeyChord.commandKey)
        XCTAssertTrue(events[0].isDown)
        XCTAssertEqual(events[0].flags, .maskCommand)
        XCTAssertEqual(events[1].keyCode, 8)
        XCTAssertTrue(events[1].isDown)
        XCTAssertEqual(events[1].flags, .maskCommand)
        XCTAssertEqual(events[2].keyCode, 8)
        XCTAssertFalse(events[2].isDown)
        XCTAssertEqual(events[2].flags, .maskCommand)
        XCTAssertEqual(events[3].keyCode, VirtualKeyChord.commandKey)
        XCTAssertFalse(events[3].isDown)
        XCTAssertEqual(events[3].flags, [])
    }

    func testStackedModifiersAreHeldAndReleasedInReverse() {
        let events = VirtualKeyChord.events(keyCode: 0, modifiers: [.command, .shift])
        XCTAssertEqual(events.count, 6)
        XCTAssertEqual(events[0].keyCode, VirtualKeyChord.shiftKey)
        XCTAssertEqual(events[0].flags, .maskShift)
        XCTAssertEqual(events[1].keyCode, VirtualKeyChord.commandKey)
        XCTAssertEqual(events[1].flags, [.maskShift, .maskCommand])
        XCTAssertEqual(events[2].keyCode, 0)
        XCTAssertEqual(events[2].flags, [.maskShift, .maskCommand])
        XCTAssertEqual(events[4].keyCode, VirtualKeyChord.commandKey)
        XCTAssertEqual(events[4].flags, .maskShift)
        XCTAssertEqual(events[5].keyCode, VirtualKeyChord.shiftKey)
        XCTAssertEqual(events[5].flags, [])
    }

    func testPlainKeyPressHasNoModifierEvents() {
        let events = VirtualKeyChord.events(keyCode: 36, modifiers: [])
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].isDown, true)
        XCTAssertEqual(events[1].isDown, false)
        XCTAssertEqual(events[0].flags, [])
    }

    func testModifierOrderMatchesMacOS() {
        let codes = VirtualKeyChord.deviceModifiers(for: [.control, .option, .shift, .command]).map(\.0)
        XCTAssertEqual(codes, [
            VirtualKeyChord.controlKey, VirtualKeyChord.optionKey,
            VirtualKeyChord.shiftKey, VirtualKeyChord.commandKey,
        ])
    }

    func testRealKeyCodesForCommandShortcuts() {
        // kVK_ANSI_C = 8, kVK_ANSI_V = 9, kVK_ANSI_A = 0, kVK_ANSI_Z = 6.
        XCTAssertEqual(VirtualKeyCode.forLetter("c")?.keyCode, 8)
        XCTAssertEqual(VirtualKeyCode.forLetter("v")?.keyCode, 9)
        XCTAssertEqual(VirtualKeyCode.forLetter("a")?.keyCode, 0)
        XCTAssertEqual(VirtualKeyCode.forLetter("z")?.keyCode, 6)
        XCTAssertEqual(VirtualKeyCode.returnKey.keyCode, 36)
        XCTAssertEqual(VirtualKeyCode.delete.keyCode, 51)
        XCTAssertEqual(VirtualKeyCode.forCharacter("?")?.requiresShift, true)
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
