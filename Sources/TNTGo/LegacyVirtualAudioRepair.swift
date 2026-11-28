import CoreAudio
import Foundation
import TNTCore

/// Moves system audio defaults away from a retired virtual device.
///
/// The first software-volume implementation installed a BlackHole-based driver
/// that exposed both an input and an output stream under the UID
/// `dev.tntgo.mac.virtualaudio`. That driver is no longer shipped, but an
/// installation can survive an app update. This repair detaches it so audio
/// keeps working and microphone input stays on the physical USB endpoint.
///
/// The current driver (`dev.tntgo.mac.softwarevolume`) is *not* repaired away:
/// it is the product's own output device, and while it is the default output the
/// app's router plays its PCM to the physical speaker.
enum LegacyVirtualAudioRepair {
    private static let legacyUID = VirtualAudioIdentity.legacyDeviceUID
    private static let legacyDriverPath = VirtualAudioIdentity.driverDirectory + "/"
        + VirtualAudioIdentity.legacyDriverBundleName
    private static let physicalUIDPrefix = VirtualAudioIdentity.physicalUIDPrefix

    /// True when the retired driver bundle is still present on disk.
    static var legacyDriverInstalled: Bool {
        FileManager.default.fileExists(atPath: legacyDriverPath)
    }

    static func restoreIfNeeded() {
        let devices = AudioDeviceLookup.allDevices()
        guard devices.contains(where: { VirtualAudioIdentity.isLegacyVirtualUID($0.uid) })
        else { return }

        let physicalOutputs = devices.filter {
            VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasOutput
        }
        let physicalInputs = devices.filter {
            VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasInput
        }

        let plan = VirtualAudioIdentity.repairPlan(
            legacyPresent: true,
            defaultOutputUID: defaultUID(kAudioHardwarePropertyDefaultOutputDevice),
            defaultInputUID: defaultUID(kAudioHardwarePropertyDefaultInputDevice),
            physicalOutputPresent: !physicalOutputs.isEmpty,
            physicalInputPresent: !physicalInputs.isEmpty,
            defaultSystemOutputUID: defaultUID(kAudioHardwarePropertyDefaultSystemOutputDevice)
        )
        if plan.restoreOutputToPhysical, let physical = physicalOutputs.first {
            try? AudioDeviceLookup.setDefaultOutput(physical.id)
        }
        if plan.restoreInputToPhysical, let physical = physicalInputs.first {
            try? AudioDeviceLookup.setDefaultInput(physical.id)
        }
    }

    private static func defaultUID(_ selector: AudioObjectPropertySelector) -> String? {
        guard let device = AudioDeviceLookup.defaultDevice(selector) else { return nil }
        return AudioDeviceLookup.string(device, selector: kAudioDevicePropertyDeviceUID)
    }
}
