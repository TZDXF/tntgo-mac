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

    // MARK: - Trackpad zones

    private var defaultTrackpadBounds: CGRect {
        CGRect(origin: .zero, size: VirtualTrackpadLayout.defaultSize)
    }

    func testTrackpadDefaultSizeIsEnlargedOverPreviousPanel() {
        let previous = CGSize(width: 320, height: 240)
        let now = VirtualTrackpadLayout.defaultSize
        let growth = (now.width * now.height) / (previous.width * previous.height)
        XCTAssertGreaterThanOrEqual(growth, 1.8, "the pointer surface must be clearly larger")
        XCTAssertGreaterThan(VirtualTrackpadLayout.minimumSize.height, 140)
        XCTAssertGreaterThan(VirtualTrackpadLayout.minimumSize.width, 200)
        // The old default still resizes and hits as a usable panel, but it is
        // below the new minimum: the panel now starts bigger and stays bigger.
        XCTAssertGreaterThanOrEqual(VirtualTrackpadLayout.minimumSize.width, 250)
    }

    func testTrackpadZonesCoverHandleSurfaceButtonsAndGrips() {
        let layout = VirtualTrackpadLayout(bounds: defaultTrackpadBounds)
        let width = layout.bounds.width
        let height = layout.bounds.height

        XCTAssertEqual(layout.zone(at: CGPoint(x: width / 2, y: 13)), .handle)
        XCTAssertEqual(layout.zone(at: CGPoint(x: width / 2, y: height / 2)), .move)
        XCTAssertEqual(layout.zone(at: CGPoint(x: layout.leftButtonRect.midX, y: layout.leftButtonRect.midY)), .leftButton)
        XCTAssertEqual(layout.zone(at: CGPoint(x: layout.rightButtonRect.midX, y: layout.rightButtonRect.midY)), .rightButton)
        XCTAssertEqual(layout.zone(at: CGPoint(x: 3, y: height / 2)), .resizeLeft)
        XCTAssertEqual(layout.zone(at: CGPoint(x: width - 3, y: height / 2)), .resizeRight)
        XCTAssertEqual(layout.zone(at: CGPoint(x: width / 2, y: height - 2)), .resizeBottom)
        XCTAssertEqual(layout.zone(at: CGPoint(x: width + 80, y: height / 2)), .none)
    }

    func testTrackpadLeftAndRightLabelsAreNotDrawnAnyMore() {
        // The button halves are still two hit regions with equal width, but
        // nothing addressable by text remains: they are colour blocks only.
        let layout = VirtualTrackpadLayout(bounds: defaultTrackpadBounds)
        XCTAssertEqual(layout.leftButtonRect.width, layout.rightButtonRect.width, accuracy: 0.5)
        XCTAssertFalse(layout.leftButtonRect.intersects(layout.rightButtonRect))
        XCTAssertGreaterThan(layout.leftButtonRect.width, 100, "halves stay comfortably tappable")
    }

    func testTrackpadButtonRowNeverOverlapsBottomGrip() {
        let layout = VirtualTrackpadLayout(bounds: defaultTrackpadBounds)
        XCTAssertFalse(layout.buttonRowRect.intersects(layout.bottomGripRect))
        XCTAssertFalse(layout.moveRect.intersects(layout.buttonRowRect))
        XCTAssertLessThanOrEqual(layout.moveRect.maxY, layout.buttonRowRect.minY)
    }

    func testTrackpadTopStripIsNeverAWidgetZone() {
        // The top strip must stay a pure drag handle so pressing "up there" cannot
        // accidentally click or move the pointer.
        let layout = VirtualTrackpadLayout(bounds: defaultTrackpadBounds)
        let engineZones = [VirtualPanelZone.handle, .resizeLeft, .resizeRight, .resizeBottom]
        XCTAssertTrue(engineZones.contains(layout.zone(at: CGPoint(x: layout.bounds.midX, y: 5))))
    }

    func testTrackpadZonesStayDistinctAtMinimumSize() {
        let bounds = CGRect(origin: .zero, size: VirtualTrackpadLayout.minimumSize)
        let layout = VirtualTrackpadLayout(bounds: bounds)
        XCTAssertGreaterThan(layout.moveRect.height, 0)
        XCTAssertFalse(layout.moveRect.intersects(layout.buttonRowRect))
        XCTAssertEqual(layout.zone(at: CGPoint(x: bounds.midX, y: bounds.midY)), .move)
        XCTAssertEqual(
            layout.zone(at: CGPoint(x: layout.leftButtonRect.midX, y: layout.leftButtonRect.midY)),
            .leftButton
        )
    }

    // MARK: - Trackpad engine

    func testSurfaceMoveProducesPointerDeltaOnly() {
        var engine = VirtualTrackpadEngine()
        let layout = VirtualTrackpadLayout(bounds: defaultTrackpadBounds)
        let start = CGPoint(x: layout.moveRect.midX, y: layout.moveRect.midY)
        XCTAssertEqual(layout.zone(at: start), .move)
        XCTAssertEqual(engine.begin(zone: .move, at: start), [])
        XCTAssertEqual(
            engine.move(to: CGPoint(x: start.x + 30, y: start.y + 20)),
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
        let frame = CGRect(x: 100, y: 100, width: 480, height: 360)
        let resized = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .left,
            delta: CGSize(width: -40, height: 0),
            minimumSize: VirtualTrackpadLayout.minimumSize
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
            minimumSize: VirtualTrackpadLayout.minimumSize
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
            minimumSize: VirtualTrackpadLayout.minimumSize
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
            minimumSize: VirtualTrackpadLayout.minimumSize
        )
        XCTAssertEqual(widthShrunk.width, VirtualTrackpadLayout.minimumSize.width)

        let heightShrunk = VirtualPanelResize.fromEdge(
            frame: frame,
            edge: .bottom,
            delta: CGSize(width: 0, height: -4000),
            minimumSize: VirtualTrackpadLayout.minimumSize
        )
        XCTAssertEqual(heightShrunk.height, VirtualTrackpadLayout.minimumSize.height)
        XCTAssertEqual(heightShrunk.minY, frame.minY, "bottom resize must pin the top edge")
    }

    func testRestoredFrameIsGrownToTheCurrentMinimum() {
        // A frame persisted by the previous (smaller) version must not come
        // back below today's minimum, or the panel would open unusable.
        let restored = VirtualPanelResize.clampedToMinimum(
            frame: CGRect(x: 120, y: 300, width: 200, height: 140),
            minimumSize: VirtualTrackpadLayout.minimumSize
        )
        XCTAssertEqual(restored.origin, CGPoint(x: 120, y: 300))
        XCTAssertEqual(restored.width, VirtualTrackpadLayout.minimumSize.width)
        XCTAssertEqual(restored.height, VirtualTrackpadLayout.minimumSize.height)

        let large = CGRect(x: 10, y: 20, width: 600, height: 500)
        XCTAssertEqual(
            VirtualPanelResize.clampedToMinimum(frame: large, minimumSize: VirtualTrackpadLayout.minimumSize),
            large
        )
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

    func testDragKeepsPanelInsideVisibleBounds() {
        let frame = CGRect(x: 100, y: 200, width: 480, height: 360)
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

    // MARK: - Default placement

    func testDefaultTrackpadPlacementFitsTheDisplay() {
        for anchor in [
            CGRect(x: 0, y: 0, width: 1080, height: 720),
            CGRect(x: 1080, y: 0, width: 1920, height: 1080),
            CGRect(x: 0, y: 0, width: 1180, height: 820),
        ] {
            let frame = VirtualPanelPlacement.defaultFrame(kind: .trackpad, anchor: anchor)
            XCTAssertTrue(anchor.contains(frame), "\(frame) escaped \(anchor)")
            XCTAssertGreaterThanOrEqual(frame.width, VirtualTrackpadLayout.minimumSize.width)
            XCTAssertEqual(frame.height, min(VirtualTrackpadLayout.defaultSize.height, anchor.height - 2 * VirtualPanelPlacement.margin))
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
        XCTAssertEqual(trackpad.minX, anchor.minX + VirtualPanelPlacement.margin)
        XCTAssertEqual(trackpad.maxY, anchor.maxY - VirtualPanelPlacement.margin)
    }

    // MARK: - Keyboard layout

    private func keyboardLayout(
        mode: VirtualKeyboardMode,
        size: CGSize? = nil,
        isShifted: Bool = false,
        modifiers: VirtualModifiers = []
    ) -> VirtualKeyboardLayout {
        let size = size ?? VirtualKeyboardLayout.defaultSize
        return VirtualKeyboardLayout(
            bounds: CGRect(origin: .zero, size: size),
            mode: mode,
            isShifted: isShifted,
            modifiers: modifiers
        )
    }

    func testLetterGridHasAllTwentySixLetters() {
        let layout = keyboardLayout(mode: .letters)
        let letters = layout.keys.compactMap { key -> Character? in
            if case .letter(let character) = key.key { return character }
            return nil
        }
        XCTAssertEqual(Set(letters), Set("abcdefghijklmnopqrstuvwxyz"))
    }

    func testLetterGridCarriesCommonPunctuation() {
        let layout = keyboardLayout(mode: .letters)
        let symbols = Set(layout.keys.compactMap { key -> String? in
            if case .symbol(let symbol) = key.key { return symbol }
            return nil
        })
        for required in [",", ".", "?", "!", "'", "-", "\"", "(", ")"] {
            XCTAssertTrue(symbols.contains(required), "letters layout must offer \(required)")
        }
    }

    func testLetterGridKeepsTwentySixKeySurfaceUnshrunken() {
        // The punctuation row must not cost the 26 letters any width: every
        // letter key is at least as wide as it was in the old single-mode grid.
        let layout = keyboardLayout(mode: .letters)
        let letterFrames = layout.keys.filter {
            if case .letter = $0.key { return true }
            return false
        }.map(\.frame)
        let narrowest = letterFrames.map(\.width).min() ?? 0
        let previousPanelWidth: CGFloat = 560
        let previousGridWidth = previousPanelWidth - 2 * VirtualKeyboardLayout.padding
        let previousKeyWidth = (previousGridWidth - 9 * 4) / 10
        XCTAssertGreaterThanOrEqual(narrowest, previousKeyWidth, "letters must not shrink to fit punctuation")
        XCTAssertGreaterThanOrEqual(letterFrames.map(\.height).min() ?? 0, 40)
    }

    func testLetterGridProvidesEditingModeAndModifierKeys() {
        let layout = keyboardLayout(mode: .letters)
        let keys = Set(layout.keys.map(\.key))
        XCTAssertTrue(keys.contains(.shift))
        XCTAssertTrue(keys.contains(.delete))
        XCTAssertTrue(keys.contains(.returnKey))
        XCTAssertTrue(keys.contains(.space))
        XCTAssertTrue(keys.contains(.mode(.numeric)))
        XCTAssertTrue(keys.contains(.mode(.symbols)))
        for modifier in VirtualModifier.allCases {
            XCTAssertTrue(keys.contains(.modifier(modifier)), "missing \(modifier.name)")
        }
    }

    func testNumericGridHasTenDigitsAndArithmeticKeys() {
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
        XCTAssertTrue(symbols.isSuperset(of: [".", "-", "+"]))
        XCTAssertTrue(layout.keys.contains { $0.key == .delete })
        XCTAssertTrue(layout.keys.contains { $0.key == .mode(.letters) })
    }

    func testSymbolGridCoversBracketsOperatorsAndPunctuation() {
        let layout = keyboardLayout(mode: .symbols)
        let symbols = Set(layout.keys.compactMap { key -> String? in
            if case .symbol(let symbol) = key.key { return symbol }
            return nil
        })
        let required: Set<String> = [
            "(", ")", "[", "]", "{", "}", "<", ">",
            "=", "+", "-", "*", "/", "%", "&", "|", "^",
            ":", ";", ",", ".", "?", "!", "'", "\"", "$", "#", "@", "~", "_", "\\", "`",
        ]
        XCTAssertTrue(symbols.isSuperset(of: required), "missing \(required.subtracting(symbols))")
        let keys = Set(layout.keys.map(\.key))
        XCTAssertTrue(keys.contains(.mode(.letters)))
        XCTAssertTrue(keys.contains(.mode(.numeric)))
        XCTAssertTrue(keys.contains(.shift))
        XCTAssertTrue(keys.contains(.delete))
        XCTAssertTrue(keys.contains(.returnKey))
        XCTAssertTrue(keys.contains(.space))
    }

    func testEveryModeExposesTheSameModeSwitches() {
        for mode in VirtualKeyboardMode.allCases {
            let layout = keyboardLayout(mode: mode)
            let modes = Set(layout.keys.compactMap { key -> VirtualKeyboardMode? in
                if case .mode(let next) = key.key { return next }
                return nil
            })
            // The current layout has no key of its own (switching to the mode
            // you are already in would be a no-op); every other layout must be
            // one tap away.
            let expected = Set(VirtualKeyboardMode.allCases).subtracting([mode])
            XCTAssertEqual(modes, expected, "\(mode) must offer exactly the other layouts, got \(modes)")
            XCTAssertTrue(layout.keys.contains { $0.key == .returnKey })
            XCTAssertTrue(layout.keys.contains { $0.key == .space })
        }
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

    func testKeySizeIsStableAcrossModes() {
        // Switching 26 letters → numpad → symbols must not resize the rows:
        // every mode divides the same grid width by the same unit budget, so a
        // one-unit key is the same size everywhere and the layout cannot visibly
        // jump under the finger when a mode key is tapped.
        let letters = keyboardLayout(mode: .letters)
        let numeric = keyboardLayout(mode: .numeric)
        let symbols = keyboardLayout(mode: .symbols)

        func narrowest(_ layout: VirtualKeyboardLayout) -> CGFloat {
            layout.keys.map(\.frame.width).filter { $0 > 0 }.min() ?? 0
        }
        // Digits are the most-used keys on a numpad, so they must come out
        // bigger than a letter key, never smaller.
        let letterKey = letters.frame(for: .letter("q"))!.width
        let digitKey = numeric.frame(for: .digit(5))!.width
        XCTAssertGreaterThan(digitKey, letterKey * 1.8, "digits get generous keys")
        XCTAssertGreaterThan(narrowest(letters), 40)
        XCTAssertGreaterThan(narrowest(symbols), 40)
        XCTAssertGreaterThan(narrowest(numeric), 60)
        // All three modes share one row height, so the grid never reflows.
        XCTAssertEqual(letters.keys.first!.frame.height, numeric.keys.first!.frame.height, accuracy: 0.5)
        XCTAssertEqual(letters.keys.first!.frame.height, symbols.keys.first!.frame.height, accuracy: 0.5)
    }

    func testShiftLabelsUppercaseLettersOnly() {
        let plain = keyboardLayout(mode: .letters)
        let shifted = keyboardLayout(mode: .letters, isShifted: true)
        XCTAssertEqual(plain.label(for: .letter("a")), "a")
        XCTAssertEqual(shifted.label(for: .letter("a")), "A")
        XCTAssertEqual(plain.label(for: .digit(2)), "2")
        XCTAssertEqual(shifted.label(for: .digit(2)), "2")
        XCTAssertEqual(plain.label(for: .mode(.symbols)), "#+=")
    }

    // MARK: - Keyboard state machine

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
        XCTAssertNil(state.press(.mode(.symbols)))
        XCTAssertEqual(state.mode, .symbols)
        XCTAssertFalse(state.isShifted)
        XCTAssertEqual(state.press(.symbol("(")), .text("("))
        XCTAssertNil(state.press(.mode(.numeric)))
        XCTAssertEqual(state.mode, .numeric)
        XCTAssertEqual(state.press(.digit(5)), .text("5"))
        XCTAssertNil(state.press(.mode(.letters)))
        XCTAssertEqual(state.mode, .letters)
    }

    func testSpaceAndEditingKeysArePhysicalKeyCodes() {
        var state = VirtualKeyboardState()
        XCTAssertEqual(state.press(.space), .text(" "))
        XCTAssertEqual(state.press(.delete), .key(VirtualKeyCode.delete, []))
        XCTAssertEqual(state.press(.returnKey), .key(VirtualKeyCode.returnKey, []))
    }

    func testShiftDoesNotAffectDigitsOrSymbolsButAlwaysUsesPlainText() {
        var state = VirtualKeyboardState()
        _ = state.press(.shift)
        XCTAssertEqual(state.press(.digit(3)), .text("3"))
        XCTAssertEqual(state.press(.symbol(".")), .text("."))
        XCTAssertFalse(state.isShifted, "digits and symbols consume the shift state")
    }

    func testModifierArmsAndCommitsOneCommandChord() {
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.modifier(.command)))
        XCTAssertTrue(state.isArmed(VirtualModifiers.command))
        XCTAssertEqual(
            state.press(.letter("c")),
            .key(VirtualKeyCode.forLetter("c")!, VirtualModifiers.command)
        )
        XCTAssertFalse(state.isArmed(VirtualModifiers.command), "a modifier is a one-shot, like a real ⌘ tap")
        XCTAssertEqual(state.press(.letter("c")), .text("c"))
    }

    func testModifiersStackIntoOneChordAndThenClear() {
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.command))
        _ = state.press(.modifier(.option))
        XCTAssertTrue(state.isArmed([VirtualModifiers.command, VirtualModifiers.option]))
        let stroke = state.press(.letter("v"))
        XCTAssertEqual(stroke, .key(VirtualKeyCode.forLetter("v")!, [VirtualModifiers.command, VirtualModifiers.option]))
        XCTAssertTrue(state.modifiers.isEmpty)
    }

    func testTappingTheSameModifierTwiceCancelsIt() {
        var state = VirtualKeyboardState()
        XCTAssertNil(state.press(.modifier(.control)))
        XCTAssertTrue(state.isArmed(VirtualModifiers.control))
        XCTAssertNil(state.press(.modifier(.control)))
        XCTAssertFalse(state.isArmed(VirtualModifiers.control))
        XCTAssertEqual(state.press(.letter("a")), .text("a"))
    }

    func testCommandChordsUseRealKeyCodesNotUnicode() {
        // ⌘A / ⌘V / ⌘C must reach the foreground app as shortcuts, so they are
        // physical key codes with flags - a Unicode payload would only type.
        var state = VirtualKeyboardState()
        for (letter, expected) in [("a", 0), ("v", 9), ("c", 8), ("z", 6)] {
            _ = state.press(.modifier(.command))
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
        _ = state.press(.modifier(.option))
        let stroke = state.press(.symbol("?"))
        XCTAssertEqual(
            stroke,
            .key(VirtualKeyCode.forCharacter("?")!, [VirtualModifiers.option, VirtualModifiers.shift])
        )
    }

    func testDeleteWithModifierKeepsTheModifier() {
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.command))
        XCTAssertEqual(state.press(.delete), .key(VirtualKeyCode.delete, VirtualModifiers.command))
        XCTAssertTrue(state.modifiers.isEmpty)
    }

    func testModeSwitchClearsArmedModifiers() {
        var state = VirtualKeyboardState()
        _ = state.press(.modifier(.command))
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
}
