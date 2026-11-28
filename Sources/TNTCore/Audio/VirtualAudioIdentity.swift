import Foundation

/// Identity and routing rules for the self-hosted virtual audio device.
///
/// These constants are the contract between three places that must agree:
/// the HAL plug-in (`Audio/TNTGoSoftwareVolume`, UID and bundle ID), the app
/// side that finds the device and the physical speaker, and the migration code
/// that cleans up the BlackHole-based device shipped before this change. They
/// live here, not in the driver, so the app and the tests can reason about them
/// without loading an audio driver.
public enum VirtualAudioIdentity {
    /// Bundle identifier of the HAL plug-in inside `TNTGoSoftwareVolume.driver`.
    public static let pluginBundleIdentifier = "dev.tntgo.mac.softwarevolume"

    /// Device UID the plug-in publishes. Stable across installs so the app can
    /// find the device by UID instead of by name or index.
    public static let deviceUID = "dev.tntgo.mac.softwarevolume"

    /// User-visible device name as declared by the plug-in.
    public static let deviceName = "TNT go 软件音量"

    /// UID of the previous BlackHole-based device. The driver is no longer
    /// shipped, but an existing installation can survive an app update, so the
    /// migration path must keep recognising it.
    public static let legacyDeviceUID = "dev.tntgo.mac.virtualaudio"

    /// Bundle name of the driver this app installs.
    public static let driverBundleName = "TNTGoSoftwareVolume.driver"

    /// Bundle name of the removed BlackHole-based driver.
    public static let legacyDriverBundleName = "TNTGoVirtualAudio.driver"

    /// Where HAL plug-ins are installed; writing here needs administrator
    /// authorization.
    public static let driverDirectory = "/Library/Audio/Plug-Ins/HAL"

    /// Physical TNT go USB audio endpoints (speaker and microphone) share this
    /// UID prefix; the USB driver appends the serial and the interface number.
    public static let physicalUIDPrefix = "AppleUSBAudioEngine:deltainno:Smartisan TNT go:"

    /// UID of the Mac's own speaker, used as the last-resort output when the
    /// TNT go speaker disappears while our device is still the default.
    public static let builtInOutputUID = "BuiltInSpeakerDevice"

    public static func isOwnVirtualUID(_ uid: String?) -> Bool {
        uid == deviceUID
    }

    public static func isLegacyVirtualUID(_ uid: String?) -> Bool {
        uid == legacyDeviceUID
    }

    /// True for any UID naming a virtual device from either generation, which is
    /// what the migration repair has to pull the system defaults away from.
    public static func isAnyVirtualUID(_ uid: String?) -> Bool {
        isOwnVirtualUID(uid) || isLegacyVirtualUID(uid)
    }

    public static func isPhysicalTNTGoUID(_ uid: String?) -> Bool {
        guard let uid else { return false }
        return uid.hasPrefix(physicalUIDPrefix)
    }

    /// What the router should do when it observes the current default output.
    public enum RouteDecision: Equatable {
        /// Nothing to do: the default output is not our device.
        case idle
        /// Our device is the default output and the physical speaker is present:
        /// the route must run.
        case run
        /// Our device is the default output but the route cannot start.
        case blocked(String)
    }

    public static func routeDecision(
        defaultOutputUID: String?,
        virtualDevicePresent: Bool,
        physicalSpeakerPresent: Bool
    ) -> RouteDecision {
        guard isOwnVirtualUID(defaultOutputUID) else {
            // Includes the legacy UID: an old installation is migrated by
            // `LegacyVirtualAudioRepair`, never routed by this router.
            return .idle
        }
        guard virtualDevicePresent else {
            return .blocked("未检测到 TNT go 软件音量设备，请重新安装驱动")
        }
        guard physicalSpeakerPresent else {
            return .blocked("未找到 TNT go USB 扬声器，请检查连接")
        }
        return .run
    }

    /// Where the system output should go when the route stops. Falling back to
    /// a device nobody consumed would silence the Mac, so the physical speaker is
    /// preferred and the built-in speakers are the last resort.
    public enum FallbackOutput: Equatable {
        case physicalTNTGo
        case builtIn
        case none

        /// The device that must be present for this fallback to be usable.
        public var requiresPhysicalSpeaker: Bool {
            self == .physicalTNTGo
        }
    }

    public static func fallbackOutput(
        physicalSpeakerPresent: Bool,
        builtInSpeakerPresent: Bool
    ) -> FallbackOutput {
        if physicalSpeakerPresent { return .physicalTNTGo }
        if builtInSpeakerPresent { return .builtIn }
        return .none
    }

    /// Whether stopping the route may touch the system default output.
    ///
    /// Only an app that actually took the default output over (`isRouted`, i.e.
    /// the route is running, or a virtual device is still bound) may put it back.
    /// Merely launching and quitting the app must never rewrite the user's
    /// chosen output (an HDMI display, an external DAC), and it also must not
    /// touch the driver installation. Extracted here so the rule is testable
    /// without an audio system.
    public static func shouldRestoreDefaultOutput(
        isRouted: Bool,
        hasActiveVirtualDevice: Bool
    ) -> Bool {
        isRouted || hasActiveVirtualDevice
    }

    /// Defaults the migration repair should restore, given what is available.
    /// Kept as a value type so the migration rules are testable without
    /// touching the audio system.
    public struct RepairPlan: Equatable {
        public let restoreOutputToPhysical: Bool
        public let restoreInputToPhysical: Bool

        public init(restoreOutputToPhysical: Bool, restoreInputToPhysical: Bool) {
            self.restoreOutputToPhysical = restoreOutputToPhysical
            self.restoreInputToPhysical = restoreInputToPhysical
        }
    }

    public static func repairPlan(
        legacyPresent: Bool,
        defaultOutputUID: String?,
        defaultInputUID: String?,
        physicalOutputPresent: Bool,
        physicalInputPresent: Bool,
        // System sounds can point at a different device than the default output;
        // both are repaired together, otherwise alerts would keep playing into
        // the retired device.
        defaultSystemOutputUID: String? = nil
    ) -> RepairPlan {
        guard legacyPresent else {
            return RepairPlan(restoreOutputToPhysical: false, restoreInputToPhysical: false)
        }
        let outputStuck = isLegacyVirtualUID(defaultOutputUID)
            || isLegacyVirtualUID(defaultSystemOutputUID)
        // The legacy device exposed both streams; the microphone never came
        // from it, so an input default pointing at it must go back to the
        // physical USB microphone too.
        return RepairPlan(
            restoreOutputToPhysical: outputStuck && physicalOutputPresent,
            restoreInputToPhysical: isLegacyVirtualUID(defaultInputUID) && physicalInputPresent
        )
    }
}
