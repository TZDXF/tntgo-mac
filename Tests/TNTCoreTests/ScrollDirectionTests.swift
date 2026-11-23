import XCTest
@testable import TNTCore

final class ScrollDirectionTests: XCTestCase {
    func testDirectionIsIndependentForEachInputDevice() {
        let natural = true
        let trackpadSign = ScrollDirectionResolver.sign(naturalScroll: natural, reversed: false)
        let touchSign = ScrollDirectionResolver.sign(naturalScroll: natural, reversed: true)
        XCTAssertEqual(trackpadSign, 1)
        XCTAssertEqual(touchSign, -1)
        XCTAssertEqual(trackpadSign, -touchSign)

        XCTAssertEqual(ScrollDirectionResolver.sign(naturalScroll: false, reversed: false), -1)
        XCTAssertEqual(ScrollDirectionResolver.sign(naturalScroll: false, reversed: true), 1)
    }
}
