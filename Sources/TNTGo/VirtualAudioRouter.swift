@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import OSLog
import TNTAudioRouterC

/// Routes the virtual loopback input to the physical TNT go USB speaker.
/// Volume and mute are applied by the virtual driver before samples reach this
/// engine, so the ring buffer deliberately passes samples unchanged.
@MainActor
final class VirtualAudioRouter {
    static let virtualUID = "dev.tntgo.mac.virtualaudio"
    static let physicalUIDPrefix = "AppleUSBAudioEngine:deltainno:Smartisan TNT go:"

    private(set) var virtualOutputAvailable = false
    private(set) var isVirtualOutputActive = false
    private(set) var physicalOutputAvailable = false
    private(set) var lastError: String?

    private var nativeRouter: TNTAudioRouterRef?
    private var activeVirtualID: AudioDeviceID?
    private var activePhysicalID: AudioDeviceID?
    private var permissionRequestInFlight = false

    var canOfferVirtualOutput: Bool {
        physicalOutputAvailable && !isVirtualOutputActive
    }

    func refresh() {
        let devices = CoreAudioDevices.allDeviceIDs()
        let virtualID = devices.first {
            CoreAudioDevices.string(for: $0, selector: kAudioDevicePropertyDeviceUID) == Self.virtualUID
                && CoreAudioDevices.hasStreams($0, scope: kAudioObjectPropertyScopeInput)
                && CoreAudioDevices.hasStreams($0, scope: kAudioObjectPropertyScopeOutput)
        }
        let physicalID = devices.first {
            CoreAudioDevices.string(for: $0, selector: kAudioDevicePropertyDeviceUID)?
                .hasPrefix(Self.physicalUIDPrefix) == true
                && CoreAudioDevices.hasStreams($0, scope: kAudioObjectPropertyScopeOutput)
        }
        virtualOutputAvailable = virtualID != nil
        physicalOutputAvailable = physicalID != nil

        guard let defaultOutput = CoreAudioDevices.defaultOutputID(),
              let virtualID,
              defaultOutput == virtualID else {
            isVirtualOutputActive = false
            lastError = nil
            stopEngine()
            return
        }
        guard let physicalID else {
            isVirtualOutputActive = true
            lastError = "未找到 TNT go USB 扬声器，请检查连接"
            stopEngine()
            return
        }
        guard Self.microphonePermissionGranted else {
            isVirtualOutputActive = true
            lastError = "需要麦克风权限以读取虚拟声卡回环音频"
            stopEngine()
            requestMicrophonePermissionIfNeeded()
            return
        }
        if nativeRouter != nil,
           activeVirtualID == virtualID, activePhysicalID == physicalID {
            isVirtualOutputActive = true
            lastError = nil
            return
        }
        do {
            try startEngine(virtualID: virtualID, physicalID: physicalID)
            isVirtualOutputActive = true
            lastError = nil
        } catch {
            isVirtualOutputActive = true
            lastError = error.localizedDescription
            os_log("TNT go virtual audio route failed: %{public}@", error.localizedDescription)
            stopEngine()
        }
    }

    func activate() async throws {
        guard await Self.requestMicrophonePermission() else {
            throw RouterError.microphonePermissionDenied
        }
        let devices = CoreAudioDevices.allDeviceIDs()
        guard let virtualID = devices.first(where: {
            CoreAudioDevices.string(for: $0, selector: kAudioDevicePropertyDeviceUID) == Self.virtualUID
        }) else {
            throw RouterError.virtualDriverMissing
        }
        guard let physicalID = devices.first(where: {
            CoreAudioDevices.string(for: $0, selector: kAudioDevicePropertyDeviceUID)?
                .hasPrefix(Self.physicalUIDPrefix) == true
        }) else {
            throw RouterError.physicalDeviceMissing
        }
        do {
            try CoreAudioDevices.setDefaultOutput(virtualID)
            try startEngine(virtualID: virtualID, physicalID: physicalID)
            isVirtualOutputActive = true
            virtualOutputAvailable = true
            physicalOutputAvailable = true
            lastError = nil
        } catch {
            try? CoreAudioDevices.setDefaultOutput(physicalID)
            stopEngine()
            throw error
        }
    }

    func shutdown() {
        if isVirtualOutputActive,
           let physicalID = CoreAudioDevices.allDeviceIDs().first(where: {
               CoreAudioDevices.string(for: $0, selector: kAudioDevicePropertyDeviceUID)?
                   .hasPrefix(Self.physicalUIDPrefix) == true
           }) {
            try? CoreAudioDevices.setDefaultOutput(physicalID)
        }
        isVirtualOutputActive = false
        stopEngine()
    }

    private func startEngine(virtualID: AudioDeviceID, physicalID: AudioDeviceID) throws {
        stopEngine()
        var router: TNTAudioRouterRef?
        let result = TNTAudioRouterStart(virtualID, physicalID, &router)
        guard result == noErr, let router else {
            throw RouterError.deviceSelectionFailed(result)
        }
        nativeRouter = router
        activeVirtualID = virtualID
        activePhysicalID = physicalID
        os_log("TNT go virtual audio route started")
    }

    private func stopEngine() {
        if let nativeRouter { TNTAudioRouterStop(nativeRouter) }
        nativeRouter = nil
        activeVirtualID = nil
        activePhysicalID = nil
    }

    private static var microphonePermissionGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func requestMicrophonePermissionIfNeeded() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined,
              !permissionRequestInFlight else { return }
        permissionRequestInFlight = true
        Task { @MainActor in
            _ = await Self.requestMicrophonePermission()
            permissionRequestInFlight = false
            refresh()
        }
    }

    private static func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}

private enum RouterError: LocalizedError {
    case virtualDriverMissing
    case physicalDeviceMissing
    case deviceSelectionFailed(OSStatus)
    case microphonePermissionDenied
    case engineStartFailed(String)

    var errorDescription: String? {
        switch self {
        case .virtualDriverMissing: return "虚拟声卡尚未安装或尚未加载"
        case .physicalDeviceMissing: return "未找到 TNT go USB 扬声器"
        case .deviceSelectionFailed(let status):
            return "设置音频路由失败（0x\(String(UInt32(bitPattern: status), radix: 16))）"
        case .microphonePermissionDenied:
            return "请在系统设置 → 隐私与安全性 → 麦克风中允许 TNT go"
        case .engineStartFailed(let detail): return "启动音频转发失败：\(detail)"
        }
    }
}

private enum CoreAudioDevices {
    static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        return [AudioDeviceID](unsafeUninitializedCapacity: Int(size) / MemoryLayout<AudioDeviceID>.size) { buffer, count in
            let result = AudioObjectGetPropertyData(system, &address, 0, nil, &size, buffer.baseAddress!)
            count = result == noErr ? Int(size) / MemoryLayout<AudioDeviceID>.size : 0
        }
    }

    static func defaultOutputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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

    static func setDefaultOutput(_ device: AudioDeviceID) throws {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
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
            guard result == noErr else { throw RouterError.deviceSelectionFailed(result) }
        }
    }

    static func string(for device: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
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
}
