import XCTest
@testable import TNTCore

final class PointerButtonRecoveryTests: XCTestCase {
    func testIdleStateReleasesNothing() {
        XCTAssertEqual(PointerButtonRecovery.strandedDigitizerButtons(pressed: 0), [])
    }

    func testPhysicalButtonsAreLeftToTheEventPoster() {
        XCTAssertEqual(PointerButtonRecovery.strandedDigitizerButtons(pressed: 0b111), [])
    }

    func testReportsObservedStrandedContactBit29() {
        XCTAssertEqual(PointerButtonRecovery.strandedDigitizerButtons(pressed: 536_870_912), [29])
    }

    func testPhysicalButtonDoesNotMaskStrandedContact() {
        let pressed = 1 | (1 << 29)
        XCTAssertEqual(PointerButtonRecovery.strandedDigitizerButtons(pressed: pressed), [29])
    }

    func testReportsEveryStrandedContactInOrder() {
        let pressed = (1 << 3) | (1 << 5) | (1 << 62)
        XCTAssertEqual(PointerButtonRecovery.strandedDigitizerButtons(pressed: pressed), [3, 5, 62])
    }
}
