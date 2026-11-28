import CoreAudio
import Foundation

/// Thin Core Audio device lookup used by the software-volume router.
///
/// The app never talks to the driver directly: it finds the plug-in's device by
/// UID, reads and writes the standard device properties (default output,
/// volume, mute) and hands PCM to the physical speaker. Everything here is
/// read-only except the two default-device setters.
enum AudioDeviceLookup {
    struct Device {
        let id: AudioDeviceID
        let uid: String?
        let name: String?
        let hasInput: Bool
        let hasOutput: Bool
    }

    static func allDevices() -> [Device] {
        let ids = allDeviceIDs()
        return ids.map { id in
            Device(
                id: id,
                uid: string(id, selector: kAudioDevicePropertyDeviceUID),
                name: string(id, selector: kAudioObjectPropertyName),
                hasInput: hasStreams(id, scope: kAudioObjectPropertyScopeInput),
                hasOutput: hasStreams(id, scope: kAudioObjectPropertyScopeOutput)
            )
        }
    }

    static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](
            repeating: AudioDeviceID(kAudioObjectUnknown),
            count: Int(size) / MemoryLayout<AudioDeviceID>.size
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices
        ) == noErr else { return [] }
        return devices
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard result == noErr, device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    static func setDefaultOutput(_ device: AudioDeviceID) throws {
        for selector in [
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultSystemOutputDevice,
        ] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var value = device
            let result = AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                UInt32(MemoryLayout<AudioDeviceID>.size),
                &value
            )
            guard result == noErr else { throw AudioLookupError.setDefaultOutput(result) }
        }
    }

    /// Sets the default *input* device; only used by the legacy-driver repair.
    static func setDefaultInput(_ device: AudioDeviceID) throws {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = device
        let result = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &value
        )
        guard result == noErr else { throw AudioLookupError.setDefaultInput(result) }
    }

    static func string(_ device: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeUnretainedValue() as String
    }

    static func hasStreams(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    /// Localized device name for menus and status rows.
    static func displayName(of device: Device) -> String {
        device.name ?? device.uid ?? "未知音频设备"
    }

    /// Address for an output-scope device property on the main element.
    static func outputAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func hex(_ status: OSStatus) -> String {
        "0x\(String(UInt32(bitPattern: status), radix: 16))"
    }
}

enum AudioLookupError: LocalizedError {
    case setDefaultOutput(OSStatus)
    case setDefaultInput(OSStatus)

    var errorDescription: String? {
        switch self {
        case .setDefaultOutput(let status):
            return "切换默认输出失败（\(AudioDeviceLookup.hex(status))）"
        case .setDefaultInput(let status):
            return "切换默认输入失败（\(AudioDeviceLookup.hex(status))）"
        }
    }
}
