import Combine
import CoreAudio
import Foundation
import TNTGoRingC
import TNTCore

/// Drives the software-volume route: the system default output is the
/// self-hosted virtual device, and this router plays the PCM the HAL plug-in
/// produced to the physical TNT go USB speaker.
///
/// Only the *output* side is routed. The virtual device declares no input
/// stream, so the microphone stays on the physical USB endpoint and this class
/// never asks for microphone permission or opens an input unit.
///
/// Uses `ObservableObject` rather than the Observation framework because the app
/// targets macOS 13, where `@Observable` is unavailable.
@MainActor
final class VirtualAudioRouter: ObservableObject {
    @Published private(set) var virtualDevicePresent = false
    @Published private(set) var physicalSpeakerPresent = false
    @Published private(set) var isRouted = false
    @Published private(set) var lastError: String?
    @Published private(set) var playedFrames: UInt64 = 0
    @Published private(set) var transportDescription = "未连接"
    /// Volume/mute as the virtual device reports them, so the app shows the
    /// same state the system volume UI does.
    @Published private(set) var volume: Double = 1.0
    @Published private(set) var isMuted = false
    @Published private(set) var volumeAvailable = false
    @Published private(set) var muteAvailable = false
    @Published private(set) var installedDriverPresent = false

    private var ring: OpaquePointer?
    private var output: OpaquePointer?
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

    /// The menu keeps a stable layout, so the software-volume controls stay
    /// visible whenever the feature is usable or could be installed. They are
    /// hidden only when the TNT go's audio is not around at all and the driver
    /// is not installed.
    var shouldShowMenuControls: Bool {
        virtualDevicePresent || physicalSpeakerPresent || installedDriverPresent || canInstall
    }

    /// A short line for the menu bar and the settings page.
    var statusText: String {
        if let lastError { return lastError }
        if isRouted { return "软件音量已启用 · \(transportDescription) · 已播放 \(playedFrames) 帧" }
        if !virtualDevicePresent { return installedDriverPresent ? "虚拟设备未加载" : "尚未安装软件音量驱动" }
        if !physicalSpeakerPresent { return "未找到 TNT go USB 扬声器" }
        return "未启用（系统默认输出不是 TNT go 软件音量）"
    }

    /// Pushes the current ring/output state into the published properties.
    /// Called periodically from `AppModel.refresh()` and right after any action.
    func refresh() {
        let devices = AudioDeviceLookup.allDevices()
        let virtual = devices.first { VirtualAudioIdentity.isOwnVirtualUID($0.uid) && $0.hasOutput }
        let physical = devices.first {
            VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasOutput
        } ?? devices.first { VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) }

        virtualDeviceID = virtual?.id
        virtualDevicePresent = virtual != nil
        physicalSpeakerPresent = physical != nil
        installedDriverPresent = FileManager.default.fileExists(
            atPath: VirtualAudioIdentity.driverDirectory + "/" + VirtualAudioIdentity.driverBundleName
        )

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
            // The virtual device the system still points at is gone (driver
            // uninstalled, coreaudiod restarted). Falling back keeps sound
            // working instead of leaving the system on a dead device.
            if let physical {
                try? AudioDeviceLookup.setDefaultOutput(physical.id)
            }
            lastError = reason
        case .run:
            guard let virtual, let physical else { return }
            // A re-created device means the driver reloaded (new AudioDeviceID,
            // new ring): the old ring would never receive audio again.
            if output != nil, activePhysicalID == physical.id, activeVirtualID == virtual.id {
                lastError = nil
                refreshDiagnostics()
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
        let devices = AudioDeviceLookup.allDevices()
        guard let virtual = devices.first(where: {
            VirtualAudioIdentity.isOwnVirtualUID($0.uid) && $0.hasOutput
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
        do {
            try startRoute(virtual: virtual.id, physical: physical.id)
        } catch {
            throw error
        }
        do {
            try AudioDeviceLookup.setDefaultOutput(virtual.id)
        } catch {
            stopRoute()
            throw error
        }
        isRouted = true
        refreshVolume(virtual: virtual)
        lastError = nil
    }

    /// Puts the physical speaker back as the default output and stops routing.
    /// Called both by the user's "uninstall/disable" action and by app
    /// termination, so quitting never leaves the system without sound.
    func deactivate() {
        stopRoute()
        if let physical = AudioDeviceLookup.allDevices().first(where: {
            VirtualAudioIdentity.isPhysicalTNTGoUID($0.uid) && $0.hasOutput
        }) {
            try? AudioDeviceLookup.setDefaultOutput(physical.id)
        }
        lastError = nil
    }

    func shutdown() {
        deactivate()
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
        guard let ring = tntgo_ring_attach() else {
            throw RouterError.routeUnavailable("虚拟设备尚未创建音频通道")
        }
        // Drop audio captured before this route started (for example the
        // system playing into the virtual device while the app was not
        // running): replaying it would produce a burst of stale sound.
        tntgo_ring_seek_to_write_head(ring)
        self.ring = ring

        var reference: OpaquePointer?
        let status = TNTGoAudioOutputStart(physical, ring, &reference)
        guard status == noErr, let reference else {
            tntgo_ring_release(ring)
            self.ring = nil
            throw RouterError.routeUnavailable(
                "打开 TNT go USB 扬声器失败（\(AudioDeviceLookup.hex(status))）"
            )
        }
        output = reference
        activeVirtualID = virtual
        activePhysicalID = physical
        isRouted = true
        transportDescription = Self.describe(tntgo_ring_transport(ring))
        playedFrames = 0
    }

    private func stopRoute() {
        if let output {
            TNTGoAudioOutputStop(output)
        }
        output = nil
        activeVirtualID = nil
        activePhysicalID = nil
        if let ring {
            tntgo_ring_release(ring)
        }
        ring = nil
        isRouted = false
        playedFrames = 0
    }

    private func refreshDiagnostics() {
        guard let output, let ring else { return }
        playedFrames = TNTGoAudioOutputFramesPlayed(output)
        transportDescription = Self.describe(tntgo_ring_transport(ring))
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

    private static func describe(_ transport: UInt32) -> String {
        switch transport {
        case 1: return "共享内存"
        case 2: return "共享文件（沙箱回退）"
        default: return "无音频通道"
        }
    }
}

enum RouterError: LocalizedError {
    case virtualDeviceMissing
    case physicalSpeakerMissing
    case routeUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .virtualDeviceMissing: return "未检测到 TNT go 软件音量设备，请先安装驱动"
        case .physicalSpeakerMissing: return "未找到 TNT go USB 扬声器，请检查连接"
        case .routeUnavailable(let detail): return detail
        }
    }
}
