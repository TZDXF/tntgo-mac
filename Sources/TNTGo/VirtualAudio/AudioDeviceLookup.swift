import CoreAudio
import Foundation
import TNTCore

/// Thin Core Audio device lookup used by the software-volume router.
///
/// The app never talks to the driver directly: it finds the plug-in's device by
/// UID, reads and writes the standard device properties (default output,
/// volume, mute) and hands PCM to the physical speaker. Everything here is
/// read-only except the two default-device setters.
enum AudioDeviceLookup {
    struct Device: Sendable {
        let id: AudioDeviceID
        let uid: String?
        let name: String?
        let hasInput: Bool
        let hasOutput: Bool
        /// Transport type (`kAudioDeviceTransportTypeBuiltIn` etc.), read for the
        /// built-in-speaker fallback.
        let transport: UInt32
    }

    static func allDevices() -> [Device] {
        let ids = allDeviceIDs()
        return ids.map { id in
            Device(
                id: id,
                uid: string(id, selector: kAudioDevicePropertyDeviceUID),
                name: string(id, selector: kAudioObjectPropertyName),
                hasInput: hasStreams(id, scope: kAudioObjectPropertyScopeInput),
                hasOutput: hasStreams(id, scope: kAudioObjectPropertyScopeOutput),
                transport: transportType(id)
            )
        }
    }

    static func transportType(_ device: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
            return 0
        }
        return value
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

    /// Both system default output selectors at one point in time, so a caller
    /// that changes them can put them back exactly as they were.
    struct DefaultOutputs: Equatable, Sendable {
        let output: AudioDeviceID?
        let system: AudioDeviceID?
    }

    static func defaultOutputs() -> DefaultOutputs {
        DefaultOutputs(
            output: defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
            system: defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice)
        )
    }

    /// Restores a snapshot taken before a change. Each selector that still has
    /// a value is written; failures are ignored because this is a rollback path
    /// and the caller reports the original error anyway.
    static func restoreDefaultOutputs(_ snapshot: DefaultOutputs) {
        if let output = snapshot.output {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var value = output
            _ = AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value
            )
        }
        if let system = snapshot.system {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var value = system
            _ = AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value
            )
        }
    }

    /// The Mac's own speakers, used as a last-resort output when the TNT go
    /// speaker disappears while the virtual device is still the default: leaving
    /// the system on a device nobody consumes would silence everything.
    static func builtInOutputID(from devices: [Device] = allDevices()) -> AudioDeviceID? {
        if let speaker = devices.first(where: {
            $0.uid == VirtualAudioIdentity.builtInOutputUID && $0.hasOutput
        }) {
            return speaker.id
        }
        // Fall back to any built-in output (the UID differs on some Macs), but
        // never to an aggregate or virtual device that also claims built-in.
        return devices.first(where: { device in
            guard device.hasOutput, device.transport == kAudioDeviceTransportTypeBuiltIn else {
                return false
            }
            return device.uid?.hasPrefix("BuiltIn") == true
        })?.id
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
        // The HAL hands back an owned CFString ("the caller is responsible for
        // releasing the returned CFObject"), so `takeRetainedValue()` owns it.
        // This runs every refresh (every 2 s per device), which makes a leaked
        // reference more than theoretical.
        return value.takeRetainedValue() as String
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
