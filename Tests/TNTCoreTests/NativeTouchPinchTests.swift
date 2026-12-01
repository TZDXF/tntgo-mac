import XCTest
@testable import TNTCore

final class NativeTouchPinchTests: XCTestCase {
    func testTwoFingerZoomSendsACompleteGestureAtTheInitialCenter() {
        var tracker = NativeTouchPinchTracker()
        let center = InputPoint(x: 200, y: 180)
        XCTAssertEqual(process(pair(halfWidth: 40), at: 0, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 44), at: 0.10, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 50, x: 210).reversed(), at: 0.12, in: &tracker), [
            .magnify(0, phase: .began, location: center),
            .magnify(0.25, phase: .changed, location: center),
        ])
        XCTAssertEqual(process(pair(halfWidth: 40, x: 210), at: 0.14, in: &tracker), [
            .magnify(-0.2, phase: .changed, location: center),
        ])
        XCTAssertEqual(process([pair(halfWidth: 40)[0]], at: 0.16, in: &tracker), [
            .magnify(0, phase: .ended, location: center),
        ])
        XCTAssertEqual(process([], at: 0.18, in: &tracker), [])
    }

    func testFourFingerPinchAndSpreadTriggerOnlyOncePerStroke() {
        var tracker = NativeTouchPinchTracker()
        let firstTwo = pair(halfWidth: 60)
        let wide = square(halfSide: 60)
        let narrow = square(halfSide: 35)
        XCTAssertEqual(process(firstTwo, at: 0, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 45), at: 0.05, in: &tracker), [])
        XCTAssertEqual(process(wide, at: 0.07, in: &tracker), [])
        XCTAssertEqual(process(narrow, at: 0.18, in: &tracker), [.system(.launchpad)])
        XCTAssertEqual(process(wide, at: 0.30, in: &tracker), [])
        XCTAssertEqual(process(firstTwo, at: 0.32, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 90), at: 0.43, in: &tracker), [])
        XCTAssertEqual(process([], at: 0.48, in: &tracker), [])
        XCTAssertEqual(process(narrow, at: 0.50, in: &tracker), [])
        XCTAssertEqual(process(wide, at: 0.62, in: &tracker), [.system(.showDesktop)])
    }

    func testPansAndSingleFingerMovementDoNotBecomePinches() {
        var tracker = NativeTouchPinchTracker()
        XCTAssertEqual(process(pair(halfWidth: 40), at: 0, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 40, x: 320), at: 0.12, in: &tracker), [])
        XCTAssertEqual(process([], at: 0.2, in: &tracker), [])

        let initial = square(halfSide: 60)
        XCTAssertEqual(process(initial, at: 0.3, in: &tracker), [])
        let translated = initial.map { contact($0.id, $0.point.x + 100, $0.point.y + 80) }
        XCTAssertEqual(process(translated, at: 0.42, in: &tracker), [])
        var stray = initial
        stray[0] = contact(1, 40, 20)
        XCTAssertEqual(process(stray, at: 0.45, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 60), at: 0.50, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 90), at: 0.62, in: &tracker), [])
    }

    func testChangingContactIdentityEndsZoomAndSuppressesTheRemainder() {
        var tracker = NativeTouchPinchTracker()
        _ = process(pair(halfWidth: 40), at: 0, in: &tracker)
        _ = process(pair(halfWidth: 50), at: 0.12, in: &tracker)
        let replacement = [contact(1, 130, 180), contact(3, 270, 180)]
        XCTAssertEqual(process(replacement, at: 0.14, in: &tracker), [
            .magnify(0, phase: .ended, location: InputPoint(x: 200, y: 180)),
        ])
        XCTAssertEqual(process(square(halfSide: 60), at: 0.17, in: &tracker), [])
        XCTAssertEqual(process(square(halfSide: 30), at: 0.30, in: &tracker), [])
    }

    func testResetClosesZoomAndWaitsForReleaseWhenTakingOverTouch() {
        var tracker = NativeTouchPinchTracker()
        _ = process(pair(halfWidth: 40), at: 0, in: &tracker)
        _ = process(pair(halfWidth: 50), at: 0.12, in: &tracker)
        XCTAssertEqual(tracker.reset(suppressUntilRelease: true),
                       .magnify(0, phase: .ended, location: InputPoint(x: 200, y: 180)))
        XCTAssertEqual(process(pair(halfWidth: 65), at: 0.14, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 80), at: 0.26, in: &tracker), [])
        XCTAssertEqual(process([], at: 0.28, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 40), at: 0.35, in: &tracker), [])
        XCTAssertEqual(process(pair(halfWidth: 50), at: 0.46, in: &tracker).count, 2)
    }

    func testSettingsGateTheTwoGestureFamiliesIndependently() {
        var tracker = NativeTouchPinchTracker()
        _ = process(pair(halfWidth: 40), at: 0, in: &tracker, zoom: false)
        XCTAssertEqual(process(pair(halfWidth: 60), at: 0.12, in: &tracker, zoom: false), [])
        _ = process(square(halfSide: 60), at: 0.15, in: &tracker, zoom: false)
        XCTAssertEqual(process(square(halfSide: 30), at: 0.27, in: &tracker, zoom: false), [.system(.launchpad)])
        _ = process([], at: 0.29, in: &tracker)
        _ = process(square(halfSide: 60), at: 0.35, in: &tracker, system: false)
        XCTAssertEqual(process(square(halfSide: 30), at: 0.47, in: &tracker, system: false), [])
    }

    private func process(
        _ contacts: [TouchRouting.Contact],
        at timestamp: TimeInterval,
        in tracker: inout NativeTouchPinchTracker,
        zoom: Bool = true,
        system: Bool = true
    ) -> [NativeTouchPinchTracker.Action] {
        tracker.process(contacts: contacts, timestamp: timestamp, zoomEnabled: zoom, systemPinchEnabled: system)
    }

    private func pair(halfWidth: Double, x: Double = 200) -> [TouchRouting.Contact] {
        [contact(1, x - halfWidth, 180), contact(2, x + halfWidth, 180)]
    }

    private func square(halfSide: Double) -> [TouchRouting.Contact] {
        [
            contact(1, 200 - halfSide, 180 - halfSide), contact(2, 200 + halfSide, 180 - halfSide),
            contact(3, 200 - halfSide, 180 + halfSide), contact(4, 200 + halfSide, 180 + halfSide),
        ]
    }

    private func contact(_ id: UInt8, _ x: Double, _ y: Double) -> TouchRouting.Contact {
        TouchRouting.Contact(id: id, point: InputPoint(x: x, y: y))
    }
}
