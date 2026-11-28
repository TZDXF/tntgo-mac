import XCTest
@testable import TNTCore

/// Asserts the exact authorized command list the app hands to macOS on install
/// and uninstall. These run without administrator rights because they inspect the
/// plan rather than execute it.
final class VirtualAudioInstallPlanTests: XCTestCase {
    private let directory = "/Library/Audio/Plug-Ins/HAL"

    func testInstallReplacesTheBundleBeforeCopying() {
        let commands = VirtualAudioInstallPlan.install(
            sourcePath: "/Applications/TNT Go.app/Contents/Resources/TNTGoSoftwareVolume.driver",
            driverDirectory: directory
        )
        XCTAssertTrue(commands.contains("/bin/mkdir -p '\(directory)'"))

        let removeIndex = commands.firstIndex(of: "/bin/rm -rf '\(directory)/TNTGoSoftwareVolume.driver'")
        let copyIndex = commands.firstIndex(
            of: "/usr/bin/ditto '/Applications/TNT Go.app/Contents/Resources/TNTGoSoftwareVolume.driver' '\(directory)/TNTGoSoftwareVolume.driver'"
        )
        XCTAssertNotNil(removeIndex, "install must remove the installed bundle first")
        XCTAssertNotNil(copyIndex, "install must copy the bundled driver")
        XCTAssertNotNil(removeIndex.flatMap { remove in copyIndex.map { remove < $0 } },
                        "rm -rf must precede ditto, otherwise stale files break the seal")
        XCTAssertEqual(commands.last, "/usr/bin/killall coreaudiod")
    }

    func testInstallAlsoRemovesTheRetiredDriverButNothingElse() {
        let commands = VirtualAudioInstallPlan.install(sourcePath: "/tmp/new.driver",
                                                      driverDirectory: directory)
        XCTAssertTrue(commands.contains("/bin/rm -rf '\(directory)/TNTGoVirtualAudio.driver'"))
        // Only the two known bundles may be removed; no wildcard, no parent dir.
        for command in commands where command.hasPrefix("/bin/rm") {
            let quoted = command.split(separator: " ").last.map(String.init) ?? ""
            XCTAssertTrue(quoted.hasPrefix("'\(directory)/"), "removal stays inside the HAL directory")
            XCTAssertFalse(quoted.contains("*"), "no wildcard removal")
            XCTAssertTrue(
                quoted.hasSuffix("TNTGoSoftwareVolume.driver'")
                    || quoted.hasSuffix("TNTGoVirtualAudio.driver'"),
                "only the product's own bundles are removed, got \(quoted)"
            )
        }
    }

    func testUninstallRemovesBothGenerationsAndRestartsTheDaemon() {
        let commands = VirtualAudioInstallPlan.uninstall(driverDirectory: directory)
        XCTAssertEqual(commands, [
            "/bin/rm -rf '\(directory)/TNTGoSoftwareVolume.driver'",
            "/bin/rm -rf '\(directory)/TNTGoVirtualAudio.driver'",
            "/usr/bin/killall coreaudiod",
        ])
    }

    func testAuthorizationWrapperUsesAdministratorPrivileges() {
        let script = VirtualAudioInstallPlan.authorizedAppleScript(["/bin/echo hi"])
        XCTAssertTrue(script.hasPrefix("do shell script "))
        XCTAssertTrue(script.contains("with administrator privileges"))
        XCTAssertTrue(script.contains("\"/bin/echo hi\""), "the command is quoted inside the AppleScript string")
    }

    func testShellQuoteEscapesEmbeddedQuotes() {
        let quoted = VirtualAudioInstallPlan.shellQuote("a'b")
        XCTAssertEqual(quoted, "'a'\\''b'")
        // The closing quote of the shell word is still the last character.
        XCTAssertTrue(quoted.hasSuffix("'"))
    }
}
