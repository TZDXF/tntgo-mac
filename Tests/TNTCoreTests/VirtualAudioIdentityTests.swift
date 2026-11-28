import XCTest
@testable import TNTCore

/// Rules the router and the legacy-driver migration rely on. These are pure
/// value-level tests: they decide *what* the app should do with the observed
/// audio devices, without needing a real driver or administrator access.
final class VirtualAudioIdentityTests: XCTestCase {
    func testOwnAndLegacyUIDsAreDistinct() {
        XCTAssertTrue(VirtualAudioIdentity.isOwnVirtualUID(VirtualAudioIdentity.deviceUID))
        XCTAssertTrue(VirtualAudioIdentity.isLegacyVirtualUID(VirtualAudioIdentity.legacyDeviceUID))
        XCTAssertFalse(VirtualAudioIdentity.isOwnVirtualUID(VirtualAudioIdentity.legacyDeviceUID))
        XCTAssertFalse(VirtualAudioIdentity.isLegacyVirtualUID(VirtualAudioIdentity.deviceUID))
        XCTAssertNotEqual(VirtualAudioIdentity.deviceUID, VirtualAudioIdentity.legacyDeviceUID)
    }

    func testAnyVirtualUIDMatchesBothGenerations() {
        XCTAssertTrue(VirtualAudioIdentity.isAnyVirtualUID(VirtualAudioIdentity.deviceUID))
        XCTAssertTrue(VirtualAudioIdentity.isAnyVirtualUID(VirtualAudioIdentity.legacyDeviceUID))
        XCTAssertFalse(VirtualAudioIdentity.isAnyVirtualUID("BuiltInSpeakerDevice"))
        XCTAssertFalse(VirtualAudioIdentity.isAnyVirtualUID(nil))
    }

    func testPhysicalUIDPrefixIdentifiesTheTNTGoEndpoints() {
        let output = VirtualAudioIdentity.physicalUIDPrefix + "207A388B4152:1"
        let input = VirtualAudioIdentity.physicalUIDPrefix + "207A388B4152:2"
        XCTAssertTrue(VirtualAudioIdentity.isPhysicalTNTGoUID(output))
        XCTAssertTrue(VirtualAudioIdentity.isPhysicalTNTGoUID(input))
        XCTAssertFalse(VirtualAudioIdentity.isPhysicalTNTGoUID("AppleUSBAudioEngine:Other:Speaker:1"))
        XCTAssertFalse(VirtualAudioIdentity.isPhysicalTNTGoUID(nil))
        // The virtual device must never be mistaken for the physical speaker.
        XCTAssertFalse(VirtualAudioIdentity.isPhysicalTNTGoUID(VirtualAudioIdentity.deviceUID))
    }

    // MARK: - Route decision

    func testRouteIsIdleWhenTheDefaultOutputIsNotTheVirtualDevice() {
        XCTAssertEqual(
            VirtualAudioIdentity.routeDecision(
                defaultOutputUID: "BuiltInSpeakerDevice",
                virtualDevicePresent: true,
                physicalSpeakerPresent: true
            ),
            .idle
        )
    }

    func testRouteIsIdleForTheRetiredVirtualDevice() {
        // The previous BlackHole-based device is handled by the migration
        // repair, never by the router: routing its PCM would need a virtual
        // input stream plus microphone permission.
        XCTAssertEqual(
            VirtualAudioIdentity.routeDecision(
                defaultOutputUID: VirtualAudioIdentity.legacyDeviceUID,
                virtualDevicePresent: true,
                physicalSpeakerPresent: true
            ),
            .idle
        )
    }

    func testRouteRunsWhenTheVirtualDeviceIsDefaultAndTheSpeakerIsPresent() {
        XCTAssertEqual(
            VirtualAudioIdentity.routeDecision(
                defaultOutputUID: VirtualAudioIdentity.deviceUID,
                virtualDevicePresent: true,
                physicalSpeakerPresent: true
            ),
            .run
        )
    }

    func testRouteIsBlockedWithoutTheSpeaker() {
        XCTAssertEqual(
            VirtualAudioIdentity.routeDecision(
                defaultOutputUID: VirtualAudioIdentity.deviceUID,
                virtualDevicePresent: true,
                physicalSpeakerPresent: false
            ),
            .blocked("未找到 TNT go USB 扬声器，请检查连接")
        )
    }

    func testRouteIsBlockedWithoutTheVirtualDevice() {
        // The device can disappear (driver uninstalled, coreaudiod restarted)
        // while the system default still names its UID.
        XCTAssertEqual(
            VirtualAudioIdentity.routeDecision(
                defaultOutputUID: VirtualAudioIdentity.deviceUID,
                virtualDevicePresent: false,
                physicalSpeakerPresent: true
            ),
            .blocked("未检测到 TNT Go，请重新安装驱动")
        )
    }

    // MARK: - Stopping the route must not steal the user's output

    func testQuittingWithoutRoutingLeavesTheDefaultOutputAlone() {
        // Regression for B3: launching and quitting the app without ever
        // enabling the software volume used to move the user's chosen output
        // (e.g. an HDMI display) to the TNT go speaker or the built-in speaker.
        XCTAssertFalse(
            VirtualAudioIdentity.shouldRestoreDefaultOutput(
                isRouted: false, hasActiveVirtualDevice: false
            )
        )
    }

    func testStoppingWhileRoutedRestoresTheDefaultOutput() {
        XCTAssertTrue(
            VirtualAudioIdentity.shouldRestoreDefaultOutput(
                isRouted: true, hasActiveVirtualDevice: true
            )
        )
        // A route that is mid-teardown but still bound to the virtual device has
        // taken the output over, so it must still be put back.
        XCTAssertTrue(
            VirtualAudioIdentity.shouldRestoreDefaultOutput(
                isRouted: false, hasActiveVirtualDevice: true
            )
        )
    }

    // MARK: - Fallback output

    func testFallbackPrefersThePhysicalSpeaker() {
        XCTAssertEqual(
            VirtualAudioIdentity.fallbackOutput(
                physicalSpeakerPresent: true, builtInSpeakerPresent: true
            ),
            .physicalTNTGo
        )
    }

    func testFallbackUsesTheBuiltInSpeakerWhenTheTNTGoIsUnplugged() {
        // The unplugged case is exactly where "stop routing" used to leave the
        // system on a virtual output with no consumer, i.e. silent.
        XCTAssertEqual(
            VirtualAudioIdentity.fallbackOutput(
                physicalSpeakerPresent: false, builtInSpeakerPresent: true
            ),
            .builtIn
        )
    }

    func testFallbackIsEmptyWhenNothingPlaysOutput() {
        XCTAssertEqual(
            VirtualAudioIdentity.fallbackOutput(
                physicalSpeakerPresent: false, builtInSpeakerPresent: false
            ),
            .none
        )
    }


    func testRetiredUIDsAreLegacyButTNTGoIsCurrent() {
        XCTAssertTrue(VirtualAudioIdentity.isLegacyVirtualUID("dev.tntgo.mac.virtualaudio"))
        XCTAssertTrue(VirtualAudioIdentity.isLegacyVirtualUID("dev.tntgo.mac.softwarevolume"))
        XCTAssertTrue(VirtualAudioIdentity.isLegacyVirtualUID("BlackHole2ch_UID"))
        XCTAssertEqual(VirtualAudioIdentity.deviceUID, "TNTGo_UID")
        XCTAssertEqual(VirtualAudioIdentity.driverBundleName, "TNTGo.driver")
    }

    // MARK: - Legacy repair

    func testRepairDoesNothingWithoutTheLegacyDevice() {
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: false,
            defaultOutputUID: VirtualAudioIdentity.legacyDeviceUID,
            defaultInputUID: VirtualAudioIdentity.legacyDeviceUID,
            physicalOutputPresent: true,
            physicalInputPresent: true
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: false, restoreInputToPhysical: false))
    }

    func testRepairRestoresBothDefaultsFromTheLegacyDevice() {
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: VirtualAudioIdentity.legacyDeviceUID,
            defaultInputUID: VirtualAudioIdentity.legacyDeviceUID,
            physicalOutputPresent: true,
            physicalInputPresent: true
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: true, restoreInputToPhysical: true))
    }

    func testRepairLeavesDefaultsAloneWhenTheyPointElsewhere() {
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: "BuiltInSpeakerDevice",
            defaultInputUID: "BuiltInMicrophoneDevice",
            physicalOutputPresent: true,
            physicalInputPresent: true
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: false, restoreInputToPhysical: false))
    }

    func testRepairKeepsTheNewDeviceAsDefault() {
        // TNT Go is a valid default output while the router
        // runs; the migration must not pull the system off it.
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: VirtualAudioIdentity.deviceUID,
            defaultInputUID: "BuiltInMicrophoneDevice",
            physicalOutputPresent: true,
            physicalInputPresent: true
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: false, restoreInputToPhysical: false))
    }

    func testRepairDoesNotSwitchToAMissingEndpoint() {
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: VirtualAudioIdentity.legacyDeviceUID,
            defaultInputUID: VirtualAudioIdentity.legacyDeviceUID,
            physicalOutputPresent: false,
            physicalInputPresent: false
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: false, restoreInputToPhysical: false))
    }

    func testRepairAlsoCoversTheSystemSoundsDevice() {
        // Alerts and UI sounds have their own default; leaving it on the retired
        // device would keep those sounds routed into a dead output.
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: "BuiltInSpeakerDevice",
            defaultInputUID: "BuiltInMicrophoneDevice",
            physicalOutputPresent: true,
            physicalInputPresent: true,
            defaultSystemOutputUID: VirtualAudioIdentity.legacyDeviceUID
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: true, restoreInputToPhysical: false))
    }

    func testRepairIgnoresTheSystemSoundsDeviceWhenItIsFine() {
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: "BuiltInSpeakerDevice",
            defaultInputUID: "BuiltInMicrophoneDevice",
            physicalOutputPresent: true,
            physicalInputPresent: true,
            defaultSystemOutputUID: "BuiltInSpeakerDevice"
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: false, restoreInputToPhysical: false))
    }

    func testRepairRestoresOnlyTheProblematicDirection() {
        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: VirtualAudioIdentity.legacyDeviceUID,
            defaultInputUID: "BuiltInMicrophoneDevice",
            physicalOutputPresent: true,
            physicalInputPresent: true
        )
        XCTAssertEqual(plan, .init(restoreOutputToPhysical: true, restoreInputToPhysical: false))
    }
}
