@preconcurrency import AVFoundation
import Combine
import CoreAudio
import Foundation
import TNTAudioRouterC
import TNTCore

/// Routes the TNT Go (BlackHole-derived) loopback input to the physical TNT go USB
/// speaker. The BlackHole-derived driver applies volume/mute to the PCM before the input unit
/// receives it. Reading that loopback requires microphone permission, but the
/// system default input is always restored to the physical USB microphone.
///
/// Uses `ObservableObject` rather than the Observation framework because the app
/// targets macOS 13, where `@Observable` is unavailable.
@MainActor
final class VirtualAudioRouter: ObservableObject {
    @Published private(set) var virtualDevicePresent = false
    @Published private(set) var physicalSpeakerPresent = false
    @Published private(set) var isRouted = false
    @Published private(set) var lastError: String?
    /// Volume/mute as the virtual device reports them, so the app shows the
    /// same state the system volume UI does.
    @Published private(set) var volume: Double = 1.0
    @Published private(set) var isMuted = false
    @Published private(set) var volumeAvailable = false
    @Published private(set) var muteAvailable = false
    @Published private(set) var installedDriverPresent = false
    /// True while an authorized uninstall is running, so the UI can disable the
    /// button instead of queueing a second authorization prompt.
    @Published private(set) var uninstallInFlight = false

    private var nativeRouter: TNTAudioRouterRef?
    private var activeVirtualID: AudioDeviceID?
    private var activePhysicalID: AudioDeviceID?
    private var virtualDeviceID: AudioDeviceID?
    private var lastOutputVolumeWrite: (value: Double, date: Date)?

    /// Extra permission-free state for the settings UI: whether the app should
    /// offer to install the driver or to activate the existing one.
    var canInstall: Bool { VirtualAudioInstaller.bundledDriverURL != nil }

    /// True when the user could switch the default output to the virtual device
    /// right now.
    var canActivate: Bool { virtualDevicePresent && physicalSpeakerPresent && !isRouted }

    /// A short line for the menu bar and the settings page.
    var statusText: String {
        if let lastError { return lastError }
        if isRouted {
            return "软件音量已启用 · TNT Go 回环"
        }
        if !virtualDevicePresent { return installedDriverPresent ? "虚拟设备未加载" : "尚未安装 TNT Go 驱动" }
        if !physicalSpeakerPresent { return "未找到 TNT go USB 扬声器" }
        return "未启用（系统默认输出不是 TNT Go）"
    }

    /// Pushes the current route state into the published properties.
    /// Called periodically from `AppModel.refresh()` and right after any action.
    func refresh() {
        let devices = AudioDeviceLookup.allDevices()
        let virtual = devices.first { VirtualAudioIdentity.isOwnVirtualUID($0.uid) && $0.hasOutput && $0.hasInput }
        let physical = devices.first {
            VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasOutput
        } ?? devices.first { VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) }

        virtualDeviceID = virtual?.id
        virtualDevicePresent = virtual != nil
        physicalSpeakerPresent = physical != nil
        installedDriverPresent = FileManager.default.fileExists(
            atPath: VirtualAudioIdentity.driverDirectory + "/" + VirtualAudioIdentity.driverBundleName
        )
        restorePhysicalInputIfNeeded(from: devices)

        let defaultOutputID = AudioDeviceLookup.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        let defaultOutputUID = defaultOutputID.flatMap {
            AudioDeviceLookup.string($0, selector: kAudioDevicePropertyDeviceUID)
        }

        switch VirtualAudioIdentity.routeDecision(
            defaultOutputUID: defaultOutputUID,
            virtualDevicePresent: virtual != nil,
            physicalSpeakerPresent: physical != nil
        ) {
        case .idle:
            stopRoute()
            lastError = nil
        case .blocked(let reason):
            stopRoute()
            // Our device is still the system default but cannot be routed: the
            // TNT go speaker was unplugged or the driver went away. Fall back to
            // whatever output exists (physical speaker, else built-in) instead of
            // leaving the system on a device nobody consumes.
            if let fallback = fallbackOutput(from: devices) {
                try? AudioDeviceLookup.setDefaultOutput(fallback.id)
            }
            lastError = reason
        case .run:
            guard let virtual, let physical else { return }
            guard Self.microphonePermissionGranted else {
                stopRoute()
                lastError = "需要麦克风权限以读取 TNT Go 回环音频"
                return
            }
            // A re-created device gets a new AudioDeviceID and needs a new AUHAL route.
            if nativeRouter != nil, activePhysicalID == physical.id, activeVirtualID == virtual.id {
                lastError = nil
                refreshVolume(virtual: virtual)
                return
            }
            do {
                try startRoute(virtual: virtual.id, physical: physical.id)
                lastError = nil
            } catch {
                stopRoute()
                lastError = error.localizedDescription
            }
        }

        refreshVolume(virtual: virtual)
    }

    /// Makes the virtual device the system default output and starts routing.
    func activate() async throws {
        guard await Self.requestMicrophonePermission() else {
            throw RouterError.microphonePermissionDenied
        }
        let devices = AudioDeviceLookup.allDevices()
        guard let virtual = devices.first(where: {
            VirtualAudioIdentity.isOwnVirtualUID($0.uid) && $0.hasOutput && $0.hasInput
        }) else {
            throw RouterError.virtualDeviceMissing
        }
        guard let physical = devices.first(where: {
            VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasOutput
        }) else {
            throw RouterError.physicalSpeakerMissing
        }
        // Install the route first: if it cannot start, the system default
        // output must not be left pointing at a silent device.
        try startRoute(virtual: virtual.id, physical: physical.id)

        // `setDefaultOutput` writes DefaultOutput and then DefaultSystemOutput.
        // If the second write fails the first has already moved, so keep the
        // previous pair and put it back instead of leaving half a switch.
        let previousDefaults = AudioDeviceLookup.defaultOutputs()
        do {
            try AudioDeviceLookup.setDefaultOutput(virtual.id)
        } catch {
            AudioDeviceLookup.restoreDefaultOutputs(previousDefaults)
            stopRoute()
            throw error
        }
        isRouted = true
        refreshVolume(virtual: virtual)
        lastError = nil
    }

    /// Where to send the system output when the route stops: the physical TNT go
    /// speaker when it is still there, otherwise the Mac's own speakers. Leaving
    /// the system on a virtual device nobody consumes would silence every app.
    private func fallbackOutput(from devices: [AudioDeviceLookup.Device]) -> AudioDeviceLookup.Device? {
        let physical = devices.first(where: {
            VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasOutput
        })
        let builtIn = devices.first(where: {
            $0.id == AudioDeviceLookup.builtInOutputID(from: devices)
        })
        switch VirtualAudioIdentity.fallbackOutput(
            physicalSpeakerPresent: physical != nil,
            builtInSpeakerPresent: builtIn != nil
        ) {
        case .physicalTNTGo: return physical
        case .builtIn: return builtIn
        case .none: return nil
        }
    }

    /// Puts the physical speaker back as the default output and stops routing.
    ///
    /// Only touches the system defaults when this app actually took them over
    /// (`isRouted` / an active virtual device). Starting and quitting the app
    /// without ever enabling the software volume must leave the user's chosen
    /// output — an HDMI display or an external DAC — alone.
    func deactivate() {
        let wasRouting = VirtualAudioIdentity.shouldRestoreDefaultOutput(
            isRouted: isRouted,
            hasActiveVirtualDevice: activeVirtualID != nil
        )
        stopRoute()
        if wasRouting, let fallback = fallbackOutput(from: AudioDeviceLookup.allDevices()) {
            try? AudioDeviceLookup.setDefaultOutput(fallback.id)
        }
        lastError = nil
    }

    func shutdown() {
        deactivate()
    }

    /// Removes the installed HAL driver after putting the system output back on
    /// physical hardware: an authorized `rm` of the bundle plus a `coreaudiod`
    /// restart, exactly the reverse of `install`. The default output is restored
    /// *before* the removal so the system is never left pointing at a device that
    /// is about to disappear.
    func uninstall(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard !uninstallInFlight else {
            // A second click while the authorization prompt is up: report it
            // rather than silently dropping the caller's completion.
            completion(.failure(RouterError.uninstallInProgress))
            return
        }
        uninstallInFlight = true
        deactivate()
        VirtualAudioInstaller.uninstall { [weak self] result in
            self?.uninstallInFlight = false
            switch result {
            case .success:
                // coreaudiod restarts; the device disappears a moment later.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self?.refresh()
                }
            case .failure(let error):
                self?.lastError = error.localizedDescription
                self?.refresh()
            }
            completion(result)
        }
    }

    // MARK: - Volume

    /// Writes the software volume into the virtual device, where the HAL
    /// plug-in applies it to sample data before the app forwards anything.
    func setVolume(_ value: Double) {
        guard let virtualDeviceID else { return }
        let scalar = Float(min(max(value, 0), 1))
        // Throttle: dragging a slider produces far more writes than an audio
        // device needs, and each one notifies the HAL.
        if let last = lastOutputVolumeWrite,
           abs(last.value - Double(scalar)) < 0.001,
           Date().timeIntervalSince(last.date) < 0.05 {
            return
        }
        var address = AudioDeviceLookup.outputAddress(kAudioDevicePropertyVolumeScalar)
        var mutable = scalar
        let status = AudioObjectSetPropertyData(
            virtualDeviceID, &address, 0, nil,
            UInt32(MemoryLayout<Float>.size), &mutable
        )
        guard status == noErr else {
            lastError = "写入软件音量失败（\(AudioDeviceLookup.hex(status))）"
            return
        }
        lastOutputVolumeWrite = (Double(scalar), Date())
        volume = Double(scalar)
        lastError = nil
    }

    func toggleMute() {
        guard let virtualDeviceID, muteAvailable else { return }
        var address = AudioDeviceLookup.outputAddress(kAudioDevicePropertyMute)
        var muted: UInt32 = isMuted ? 0 : 1
        let status = AudioObjectSetPropertyData(
            virtualDeviceID, &address, 0, nil,
            UInt32(MemoryLayout<UInt32>.size), &muted
        )
        guard status == noErr else {
            lastError = "写入静音失败（\(AudioDeviceLookup.hex(status))）"
            return
        }
        isMuted = muted != 0
        lastError = nil
    }

    // MARK: - Route lifecycle

    private func startRoute(virtual: AudioDeviceID, physical: AudioDeviceID) throws {
        stopRoute()
        var reference: TNTAudioRouterRef?
        let status = TNTAudioRouterStart(virtual, physical, &reference)
        guard status == noErr, let reference else {
            throw RouterError.routeUnavailable(
                "打开 TNT Go 回环或 TNT go USB 扬声器失败（\(AudioDeviceLookup.hex(status))）"
            )
        }
        nativeRouter = reference
        activeVirtualID = virtual
        activePhysicalID = physical
        isRouted = true
    }

    private func stopRoute() {
        if let nativeRouter {
            TNTAudioRouterStop(nativeRouter)
        }
        nativeRouter = nil
        activeVirtualID = nil
        activePhysicalID = nil
        isRouted = false
    }

    private func restorePhysicalInputIfNeeded(from devices: [AudioDeviceLookup.Device]) {
        guard let defaultInput = AudioDeviceLookup.defaultDevice(kAudioHardwarePropertyDefaultInputDevice),
              let uid = AudioDeviceLookup.string(defaultInput, selector: kAudioDevicePropertyDeviceUID),
              VirtualAudioIdentity.isOwnVirtualUID(uid),
              let physicalInput = devices.first(where: {
                  VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasInput
              }) else { return }
        try? AudioDeviceLookup.setDefaultInput(physicalInput.id)
    }

    private static var microphonePermissionGranted: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private static func requestMicrophonePermission() async -> Bool {
        if microphonePermissionGranted { return true }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    private func refreshVolume(virtual: AudioDeviceLookup.Device?) {
        guard let virtual else {
            volumeAvailable = false
            muteAvailable = false
            return
        }
        var volumeAddress = AudioDeviceLookup.outputAddress(kAudioDevicePropertyVolumeScalar)
        var settable = DarwinBoolean(false)
        volumeAvailable = AudioObjectIsPropertySettable(virtual.id, &volumeAddress, &settable) == noErr
            && settable.boolValue
        if volumeAvailable {
            var scalar: Float = 0
            var size = UInt32(MemoryLayout<Float>.size)
            if AudioObjectGetPropertyData(virtual.id, &volumeAddress, 0, nil, &size, &scalar) == noErr {
                volume = Double(scalar)
            }
        } else if let lastOutputVolumeWrite {
            // Between writes the driver is the source of truth, but while the
            // user drags a slider the HAL read can lag the write by a frame.
            volume = lastOutputVolumeWrite.value
        }

        var muteAddress = AudioDeviceLookup.outputAddress(kAudioDevicePropertyMute)
        var muteSettable = DarwinBoolean(false)
        muteAvailable = AudioObjectIsPropertySettable(virtual.id, &muteAddress, &muteSettable) == noErr
            && muteSettable.boolValue
        if muteAvailable {
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(virtual.id, &muteAddress, 0, nil, &size, &muted) == noErr {
                isMuted = muted != 0
            }
        }
    }
}

enum RouterError: LocalizedError {
    case virtualDeviceMissing
    case physicalSpeakerMissing
    case routeUnavailable(String)
    case microphonePermissionDenied
    case uninstallInProgress

    var errorDescription: String? {
        switch self {
        case .virtualDeviceMissing: return "未检测到 TNT Go，请先安装驱动"
        case .physicalSpeakerMissing: return "未找到 TNT go USB 扬声器，请检查连接"
        case .routeUnavailable(let detail): return detail
        case .microphonePermissionDenied: return "需要麦克风权限以读取 TNT Go 回环音频，请在系统设置中允许后重试"
        case .uninstallInProgress: return "正在等待上一次卸载授权"
        }
    }
}
