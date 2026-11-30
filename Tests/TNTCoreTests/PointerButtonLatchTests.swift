import XCTest
@testable import TNTCore

final class PointerButtonLatchTests: XCTestCase {
    func testTracksAndClearsEveryButton() {
        let latch = PointerButtonLatch()
        latch.set(.left, down: true)
        XCTAssertTrue(latch.anyButtonDown)
        latch.set(.left, down: false)
        XCTAssertFalse(latch.anyButtonDown)

        latch.set(.right, down: true)
        latch.set(.other, down: true)
        latch.set(.right, down: false)
        XCTAssertTrue(latch.anyButtonDown)
        latch.set(.other, down: false)
        XCTAssertFalse(latch.anyButtonDown)
    }

    func testResetDropsAStaleHeldButton() {
        let latch = PointerButtonLatch()
        latch.set(.left, down: true)
        latch.reset()
        XCTAssertFalse(latch.anyButtonDown)
    }
}
