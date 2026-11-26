import XCTest
@testable import TNTCore

final class PencilIdentityTests: XCTestCase {
    func testMatchesExactNameAndCommonVariants() {
        XCTAssertTrue(PencilDeviceIdentity.matches(name: "Smartisan Pencil"))
        XCTAssertTrue(PencilDeviceIdentity.matches(name: "  smartisan pencil  "))
        XCTAssertTrue(PencilDeviceIdentity.matches(name: "SMARTISAN PENCIL"))
        XCTAssertTrue(PencilDeviceIdentity.matches(name: "Smartisan Pencil-1234"))
    }

    func testRejectsUnrelatedOrEmptyNames() {
        XCTAssertFalse(PencilDeviceIdentity.matches(name: ""))
        XCTAssertFalse(PencilDeviceIdentity.matches(name: "Smartisan TNT go"))
        XCTAssertFalse(PencilDeviceIdentity.matches(name: "Apple Pencil"))
        XCTAssertFalse(PencilDeviceIdentity.matches(name: "Walle-8856A60171EC"))
    }
}
