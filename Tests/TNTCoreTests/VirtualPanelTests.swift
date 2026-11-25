import CoreGraphics
import XCTest
@testable import TNTCore

final class VirtualPanelTests: XCTestCase {
    // MARK: - Screen coordinate conversion

    func testQuartzAndCocoaRectConvertBothWays() {
        let height: CGFloat = 1080
        let quartz = CGRect(x: 100, y: 20, width: 320, height: 240)
        let cocoa = ScreenCoordinateSpace.cocoaRect(fromQuartz: quartz, primaryHeight: height)
        XCTAssertEqual(cocoa, CGRect(x: 100, y: 820, width: 320, height: 240))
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

    // MARK: - Trackpad zones

    func testTrackpadZonesCoverHandleSurfaceButtonsAndGrips() {
        let layout = VirtualTrackpadLayout(bounds: CGRect(x: 0, y: 0, width: 320, height: 240))

        XCTAssertEqual(layout.zone(at: CGPoint(x: 160, y: 13)), .handle)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 160, y: 120)), .move)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 80, y: 200)), .leftButton)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 240, y: 200)), .rightButton)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 3, y: 120)), .resizeLeft)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 317, y: 120)), .resizeRight)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 160, y: 238)), .resizeBottom)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 400, y: 120)), .none)
    }

    func testTrackpadButtonRowNeverOverlapsBottomGrip() {
        let layout = VirtualTrackpadLayout(bounds: CGRect(x: 0, y: 0, width: 320, height: 240))
        XCTAssertFalse(layout.buttonRowRect.intersects(layout.bottomGripRect))
        XCTAssertFalse(layout.moveRect.intersects(layout.buttonRowRect))
        XCTAssertLessThanOrEqual(layout.moveRect.maxY, layout.buttonRowRect.minY)
    }

    func testTrackpadTopStripIsNeverAWidgetZone() {
        // The top strip must stay a pure drag handle so pressing "up there" cannot
        // accidentally click or move the pointer.
        let layout = VirtualTrackpadLayout(bounds: CGRect(x: 0, y: 0, width: 320, height: 240))
        let engineZones = [VirtualPanelZone.handle, .resizeLeft, .resizeRight, .resizeBottom]
        XCTAssertTrue(engineZones.contains(layout.zone(at: CGPoint(x: 160, y: 5))))
    }

    // MARK: - Trackpad engine

    func testSurfaceMoveProducesPointerDeltaOnly() {
        var engine = VirtualTrackpadEngine()
        let layout = VirtualTrackpadLayout(bounds: CGRect(x: 0, y: 0, width: 320, height: 240))
        XCTAssertEqual(layout.zone(at: CGPoint(x: 100, y: 100)), .move)
        XCTAssertEqual(engine.begin(zone: .move, at: CGPoint(x: 100, y: 100)), [])
        XCTAssertEqual(
            engine.move(to: CGPoint(x: 130, y: 120)),
            [.movePointer(delta: CGPoint(x: 30, y: 20))]
        )
        XCTAssertEqual(engine.end(), [])
    }

    func testButtonZonePressesAndKeepsDragging() {
        var engine = VirtualTrackpadEngine()
        XCTAssertEqual(engine.begin(zone: .leftButton, at: .zero), [.button(.left, down: true)])
        XCTAssertEqual(engine.move(to: CGPoint(x: 8, y: 0)), [.movePointer(delta: CGPoint(x: 8, y: 0))])
        XCTAssertEqual(engine.end(), [.button(.left, down: false)])
        XCTAssertEqual(engine.activeZone, .none)
    }

    func testHandleAndResizeZonesEmitNoPointerEvents() {
        for zone in [VirtualPanelZone.handle, .resizeLeft, .resizeRight, .resizeBottom] {
            var engine = VirtualTrackpadEngine()
            XCTAssertEqual(engine.begin(zone: zone, at: .zero), [])
            XCTAssertEqual(engine.move(to: CGPoint(x: 40, y: 40)), [])
            XCTAssertEqual(engine.end(), [])
        }
    }

    func testRightButtonPressAndReleaseArePaired() {
        var engine = VirtualTrackpadEngine()
        XCTAssertEqual(engine.begin(zone: .rightButton, at: .zero), [.button(.right, down: true)])
        XCTAssertEqual(engine.end(), [.button(.right, down: false)])
    }

    // MARK: - Panel resize math

    func testLeftEdgeResizeKeepsRightEdgeFixed() {
        let frame = CGRect(x: 100, y: 100, width: 320, height: 240)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .left,
            delta: CGSize(width: -40, height: 0),
            minimumSize: VirtualTrackpadLayout.minimumSize
        )
        XCTAssertEqual(resized.maxX, frame.maxX)
        XCTAssertEqual(resized.width, 360)
    }

    func testRightEdgeResizeKeepsLeftEdgeFixed() {
        let frame = CGRect(x: 100, y: 100, width: 320, height: 240)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .right,
            delta: CGSize(width: 40, height: 0),
            minimumSize: VirtualTrackpadLayout.minimumSize
        )
        XCTAssertEqual(resized.minX, frame.minX)
        XCTAssertEqual(resized.width, 360)
    }

    func testBottomEdgeResizeKeepsTopEdgeFixed() {
        let frame = CGRect(x: 100, y: 100, width: 320, height: 240)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .bottom,
            delta: CGSize(width: 0, height: 40),
            minimumSize: VirtualTrackpadLayout.minimumSize
        )
        XCTAssertEqual(resized.minY, frame.minY)
        XCTAssertEqual(resized.height, 280)
    }

    func testResizeRespectsMinimumSize() {
        let frame = CGRect(x: 100, y: 100, width: 320, height: 240)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .right,
            delta: CGSize(width: -400, height: 0),
            minimumSize: VirtualTrackpadLayout.minimumSize
        )
        XCTAssertEqual(resized.width, VirtualTrackpadLayout.minimumSize.width)
    }

    func testKeyboardResizeIsProportionalFromBottom() {
        let frame = CGRect(x: 0, y: 0, width: 560, height: 248)
        let resized = VirtualPanelResize.proportionalFromBottom(
            frame: frame,
            deltaHeight: 60,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            minimumHeight: VirtualKeyboardLayout.minimumHeight
        )
        XCTAssertEqual(resized.minY, frame.minY)
        XCTAssertEqual(resized.height, 308)
        XCTAssertEqual(resized.width, 308 * VirtualKeyboardLayout.aspectRatio)
        XCTAssertEqual(resized.width / resized.height, VirtualKeyboardLayout.aspectRatio, accuracy: 0.0001)
    }

    func testKeyboardResizeNeverDropsBelowMinimum() {
        let frame = CGRect(x: 0, y: 0, width: 560, height: 248)
        let resized = VirtualPanelResize.proportionalFromBottom(
            frame: frame,
            deltaHeight: -400,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            minimumHeight: VirtualKeyboardLayout.minimumHeight
        )
        XCTAssertEqual(resized.height, VirtualKeyboardLayout.minimumHeight)
    }

    func testDragKeepsPanelInsideVisibleBounds() {
        let frame = CGRect(x: 100, y: 200, width: 320, height: 240)
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let dragged = VirtualPanelResize.dragged(
            frame: frame,
            delta: CGSize(width: 5000, height: 5000),
            handleHeight: VirtualTrackpadLayout.handleHeight,
            visibleBounds: bounds
        )
        XCTAssertLessThanOrEqual(dragged.maxX, bounds.maxX)
        XCTAssertLessThanOrEqual(dragged.maxY, bounds.maxY)

        let draggedBack = VirtualPanelResize.dragged(
            frame: dragged,
            delta: CGSize(width: -5000, height: -5000),
            handleHeight: VirtualTrackpadLayout.handleHeight,
            visibleBounds: bounds
        )
        XCTAssertGreaterThanOrEqual(draggedBack.minX, bounds.minX)
        XCTAssertGreaterThanOrEqual(draggedBack.minY, bounds.minY)
    }

    // MARK: - Keyboard layout

    func testLetterGridHasAllTwentySixLetters() {
        let layout = VirtualKeyboardLayout(
            bounds: CGRect(x: 0, y: 0, width: 560, height: 248),
            mode: .letters,
            isShifted: false
        )
        let letters = layout.keys.compactMap { key -> Character? in
            if case .letter(let character) = key.key { return character }
            return nil
        }
        XCTAssertEqual(Set(letters), Set("abcdefghijklmnopqrstuvwxyz"))
        XCTAssertEqual(letters.count, 26)
    }

    func testLetterGridProvidesEditingAndModeKeys() {
        let layout = VirtualKeyboardLayout(
            bounds: CGRect(x: 0, y: 0, width: 560, height: 248),
            mode: .letters,
            isShifted: false
        )
        XCTAssertTrue(layout.keys.contains { $0.key == .shift })
        XCTAssertTrue(layout.keys.contains { $0.key == .delete })
        XCTAssertTrue(layout.keys.contains { $0.key == .returnKey })
        XCTAssertTrue(layout.keys.contains { $0.key == .space })
        XCTAssertTrue(layout.keys.contains { $0.key == .mode(.numeric) })
    }

    func testNumericGridHasTenDigitsAndArithmeticKeys() {
        let layout = VirtualKeyboardLayout(
            bounds: CGRect(x: 0, y: 0, width: 560, height: 248),
            mode: .numeric,
            isShifted: false
        )
        let digits = layout.keys.compactMap { key -> Int? in
            if case .digit(let value) = key.key { return value }
            return nil
        }
        XCTAssertEqual(Set(digits), Set(0...9))
        XCTAssertTrue(layout.keys.contains { $0.key == .symbol(".") })
        XCTAssertTrue(layout.keys.contains { $0.key == .symbol("-") })
        XCTAssertTrue(layout.keys.contains { $0.key == .symbol("+") })
        XCTAssertTrue(layout.keys.contains { $0.key == .delete })
        XCTAssertTrue(layout.keys.contains { $0.key == .mode(.letters) })
    }

    func testKeyHitTestingMatchesDrawnFrames() {
        let layout = VirtualKeyboardLayout(
            bounds: CGRect(x: 0, y: 0, width: 560, height: 248),
            mode: .letters,
            isShifted: false
        )
        for (key, frame) in layout.keys {
            XCTAssertEqual(layout.key(at: CGPoint(x: frame.midX, y: frame.midY)), key)
        }
    }

    func testHandleAndGripAreNotKeys() {
        let layout = VirtualKeyboardLayout(
            bounds: CGRect(x: 0, y: 0, width: 560, height: 248),
            mode: .letters,
            isShifted: false
        )
        XCTAssertNil(layout.key(at: CGPoint(x: layout.bounds.midX, y: 6)))
        XCTAssertNil(layout.key(at: CGPoint(x: layout.bounds.midX, y: layout.bounds.maxY - 4)))
    }

    func testKeysNeverOverlap() {
        for mode in [VirtualKeyboardMode.letters, .numeric] {
            let layout = VirtualKeyboardLayout(
                bounds: CGRect(x: 0, y: 0, width: 560, height: 248),
                mode: mode,
                isShifted: false
            )
            let frames = layout.keys.map(\.frame)
            for index in frames.indices {
                for other in frames.indices where other > index {
                    XCTAssertFalse(
                        frames[index].intersects(frames[other]),
                        "keys must not overlap in \(mode)"
                    )
                }
            }
        }
    }

    func testKeysStayInsideThePanelAtMinimumSize() {
        let height = VirtualKeyboardLayout.minimumHeight
        let layout = VirtualKeyboardLayout(
            bounds: CGRect(x: 0, y: 0, width: height * VirtualKeyboardLayout.aspectRatio, height: height),
            mode: .letters,
            isShifted: false
        )
        for (_, frame) in layout.keys {
            XCTAssertTrue(layout.bounds.contains(frame), "key \(frame) escaped \(layout.bounds)")
        }
    }

    func testShiftAppliesToSingleCharacterThenClears() {
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.shift))
        XCTAssertTrue(state.isShifted)
        XCTAssertEqual(state.press(.letter("a")), .text("A"))
        XCTAssertFalse(state.isShifted)
        XCTAssertEqual(state.press(.letter("b")), .text("b"))
    }

    func testModeToggleIsStickyAndClearsShift() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        XCTAssertNil(state.press(.mode(.numeric)))
        XCTAssertEqual(state.mode, .numeric)
        XCTAssertFalse(state.isShifted)
        XCTAssertEqual(state.press(.digit(5)), .text("5"))
        XCTAssertNil(state.press(.mode(.letters)))
        XCTAssertEqual(state.mode, .letters)
    }

    func testSpaceAndEditingKeysProduceStrokes() {
        var state = VirtualKeyboardState()
        XCTAssertEqual(state.press(.space), .text(" "))
        XCTAssertEqual(state.press(.delete), .delete)
        XCTAssertEqual(state.press(.returnKey), .returnKey)
    }

    func testShiftDoesNotAffectDigitsOrSymbols() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.digit(3)), .text("3"))
        XCTAssertEqual(state.press(.symbol(".")), .text("."))
    }

    // MARK: - Panel hit testing

    func testTopmostPanelWinsOverlap() {
        let frames = [
            VirtualPanelFrame(kind: .trackpad, frame: CGRect(x: 0, y: 0, width: 300, height: 200)),
            VirtualPanelFrame(kind: .keyboard, frame: CGRect(x: 100, y: 900, width: 400, height: 150)),
        ]
        let testing = VirtualPanelHitTesting(frames: frames)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 50, y: 50)), .trackpad)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 300, y: 950)), .keyboard)
        XCTAssertNil(testing.panel(at: CGPoint(x: 1000, y: 500)))
    }

    func testOverlappingPanelsResolveToTheListedLastPanel() {
        let frames = [
            VirtualPanelFrame(kind: .trackpad, frame: CGRect(x: 0, y: 0, width: 400, height: 300)),
            VirtualPanelFrame(kind: .keyboard, frame: CGRect(x: 200, y: 100, width: 400, height: 300)),
        ]
        let testing = VirtualPanelHitTesting(frames: frames)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 250, y: 150)), .keyboard)
        XCTAssertEqual(testing.panel(at: CGPoint(x: 100, y: 150)), .trackpad)
    }
}
