import XCTest
@testable import TNTCore

/// Asserts the exact authorized command list the app hands to macOS after it
/// installs the source-built TNT Go driver and removes retired devices.
final class VirtualAudioInstallPlanTests: XCTestCase {
    private let directory = "/Library/Audio/Plug-Ins/HAL"
    private let source = "/Applications/TNT Go.app/Contents/Resources/TNTGo.driver"
    private let installed = "/Library/Audio/Plug-Ins/HAL/TNTGo.driver"

    func testDriverReplacementComparesTheDeterministicSourceFingerprint() {
        let current = "driver-source-sha256"
        XCTAssertFalse(VirtualAudioInstallPlan.requiresDriverReplacement(
            installedSourceHash: current,
            bundledSourceHash: current
        ))
        XCTAssertTrue(VirtualAudioInstallPlan.requiresDriverReplacement(
            installedSourceHash: "older-driver-source",
            bundledSourceHash: current
        ))
        XCTAssertTrue(VirtualAudioInstallPlan.requiresDriverReplacement(
            installedSourceHash: nil,
            bundledSourceHash: current
        ))
        XCTAssertFalse(VirtualAudioInstallPlan.requiresDriverReplacement(
            installedSourceHash: current,
            bundledSourceHash: nil
        ))
    }

    func testInstallReplacesTheBundleBeforeCopyingAndPreservesItsSignature() {
        let commands = VirtualAudioInstallPlan.install(
            sourcePath: source,
            driverDirectory: directory
        )
        XCTAssertTrue(commands.contains("/bin/mkdir -p '\(directory)'"))
        let removeIndex = commands.firstIndex(of: "/bin/rm -rf '\(installed)'")
        let copyIndex = commands.firstIndex(
            of: "/usr/bin/ditto '\(source)' '\(installed)'"
        )
        XCTAssertNotNil(removeIndex)
        XCTAssertNotNil(copyIndex)
        XCTAssertNotNil(removeIndex.flatMap { remove in copyIndex.map { remove < $0 } })
        XCTAssertTrue(commands.contains("/usr/sbin/chown -R root:wheel '\(installed)'"))
        XCTAssertFalse(commands.contains { $0.contains("codesign") },
                       "the linker signature must not be replaced")
        XCTAssertEqual(commands.last, "/usr/bin/killall coreaudiod")
    }

    func testInstallAlsoRemovesBothRetiredDriversButNothingElse() {
        let commands = VirtualAudioInstallPlan.install(sourcePath: source, driverDirectory: directory)
        XCTAssertTrue(commands.contains("/bin/rm -rf '\(directory)/TNTGoVirtualAudio.driver'"))
        XCTAssertTrue(commands.contains("/bin/rm -rf '\(directory)/TNTGoSoftwareVolume.driver'"))
        XCTAssertTrue(commands.contains("/bin/rm -rf '\(directory)/BlackHole2ch.driver'"))
        for command in commands where command.hasPrefix("/bin/rm") {
            let quoted = command.split(separator: " ").last.map(String.init) ?? ""
            XCTAssertTrue(quoted.hasPrefix("'\(directory)/"))
            XCTAssertFalse(quoted.contains("*"))
            XCTAssertTrue(
                quoted.hasSuffix("TNTGo.driver'")
                    || quoted.hasSuffix("BlackHole2ch.driver'")
                    || quoted.hasSuffix("TNTGoSoftwareVolume.driver'")
                    || quoted.hasSuffix("TNTGoVirtualAudio.driver'"),
                "only known product bundles are removed, got \(quoted)"
            )
        }
    }

    func testUninstallRemovesTNTGoAndEveryRetiredGeneration() {
        let commands = VirtualAudioInstallPlan.uninstall(driverDirectory: directory)
        XCTAssertEqual(commands, [
            "/bin/rm -rf '\(directory)/TNTGo.driver'",
            "/bin/rm -rf '\(directory)/TNTGoVirtualAudio.driver'",
            "/bin/rm -rf '\(directory)/TNTGoSoftwareVolume.driver'",
            "/bin/rm -rf '\(directory)/BlackHole2ch.driver'",
            "/usr/bin/killall coreaudiod",
        ])
    }

    func testAuthorizationWrapperUsesAdministratorPrivileges() {
        let script = VirtualAudioInstallPlan.authorizedAppleScript(["/bin/echo hi"])
        XCTAssertTrue(script.hasPrefix("do shell script "))
        XCTAssertTrue(script.contains("with administrator privileges"))
        XCTAssertTrue(script.contains("\"/bin/echo hi\""))
    }

    func testShellQuoteEscapesEmbeddedQuotes() {
        let quoted = VirtualAudioInstallPlan.shellQuote("a'b")
        XCTAssertEqual(quoted, "'a'\\''b'")
        XCTAssertTrue(quoted.hasSuffix("'"))
    }
}
