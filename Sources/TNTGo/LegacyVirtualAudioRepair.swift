import CoreAudio
import Foundation

/// The previous software-volume implementation installed a BlackHole device with
/// both input and output streams. It is no longer bundled, but an installation
/// can survive an app update. Move legacy defaults back to the physical TNT go
/// endpoints so audio keeps working and microphone input stays native.
enum LegacyVirtualAudioRepair {
    private static let legacyUID = "dev.tntgo.mac.virtualaudio"
    private static let physicalUIDPrefix = "AppleUSBAudioEngine:deltainno:Smartisan TNT go:"

    static func restoreIfNeeded() {
        let devices = allDeviceIDs()
        guard let legacy = devices.first(where: {
            deviceUID($0) == legacyUID
        }) else { return }

        let physicalOutputs = devices.filter {
            deviceUID($0)?.hasPrefix(physicalUIDPrefix) == true
                && hasStreams($0, scope: kAudioObjectPropertyScopeOutput)
        }
        let physicalInputs = devices.filter {
            deviceUID($0)?.hasPrefix(physicalUIDPrefix) == true
                && hasStreams($0, scope: kAudioObjectPropertyScopeInput)
        }

        if defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) == legacy,
           let physicalOutput = physicalOutputs.first {
            try? setDefaultOutput(physicalOutput)
        }
        if defaultDevice(kAudioHardwarePropertyDefaultInputDevice) == legacy,
           let physicalInput = physicalInputs.first {
            try? setDefaultDevice(kAudioHardwarePropertyDefaultInputDevice, physicalInput)
        }
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr else { return [] }
        var devices = [AudioDeviceID](
            repeating: AudioDeviceID(kAudioObjectUnknown),
            count: Int(size) / MemoryLayout<AudioDeviceID>.size
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices
        ) == noErr else { return [] }
        return devices
    }

    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        ) == noErr, device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    private static func setDefaultOutput(_ device: AudioDeviceID) throws {
        try setDefaultDevice(kAudioHardwarePropertyDefaultOutputDevice, device)
        try setDefaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice, device)
    }

    private static func setDefaultDevice(
        _ selector: AudioObjectPropertySelector,
        _ device: AudioDeviceID
    ) throws {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = device
        let result = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &device
        )
        guard result == noErr else { throw RepairError.setDefaultDevice(result) }
    }

    private static func deviceUID(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeUnretainedValue() as String
    }

    private static func hasStreams(
        _ device: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private enum RepairError: Error {
        case setDefaultDevice(OSStatus)
    }
}
