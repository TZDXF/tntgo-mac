import CoreAudio
import Foundation

/// Volume and mute for the output device currently selected in macOS.
/// Some DisplayPort and USB outputs expose mute but deliberately no volume
/// property; those devices are shown as unavailable rather than simulated.
@MainActor
final class SystemControlModel: ObservableObject {
    @Published private(set) var volume: Double = 0
    @Published private(set) var volumeAvailable = false
    @Published private(set) var muteAvailable = false
    @Published private(set) var isMuted = false
    @Published private(set) var outputName = "默认输出"
    @Published private(set) var outputDetail = "默认输出"
    @Published private(set) var volumeError: String?
    @Published private(set) var virtualActionTitle: String?
    @Published private(set) var virtualActionBusy = false

    private let virtualAudioRouter: VirtualAudioRouter
    private var outputDevice: AudioDeviceID?
    private var refreshTimer: Timer?

    init(virtualAudioRouter: VirtualAudioRouter) {
        self.virtualAudioRouter = virtualAudioRouter
        refresh()
    }

    deinit {
        refreshTimer?.invalidate()
    }

    func beginUpdates() {
        refresh()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func endUpdates() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    func refresh() {
        refreshVolume()
    }

    func setVolume(_ value: Double) {
        guard let outputDevice, volumeAvailable else { return }
        let scalar = Float(min(max(value, 0), 1))
        var address = Self.outputAddress(kAudioDevicePropertyVolumeScalar)
        var mutableScalar = scalar
        let result = AudioObjectSetPropertyData(
            outputDevice,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float>.size),
            &mutableScalar
        )
        guard result == noErr else {
            volumeError = "音量修改失败（\(Self.hex(result))）"
            refreshVolume()
            return
        }
        volume = Double(scalar)
        volumeError = nil
    }

    func toggleMute() {
        guard let outputDevice, muteAvailable else { return }
        var address = Self.outputAddress(kAudioDevicePropertyMute)
        var muted: UInt32 = isMuted ? 0 : 1
        let result = AudioObjectSetPropertyData(
            outputDevice,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &muted
        )
        guard result == noErr else {
            volumeError = "静音修改失败（\(Self.hex(result))）"
            return
        }
        isMuted = muted != 0
        volumeError = nil
    }

    func performVirtualAudioAction() {
        guard !virtualActionBusy else { return }
        if virtualAudioRouter.virtualOutputAvailable {
            virtualActionBusy = true
            Task { @MainActor in
                do {
                    try await virtualAudioRouter.activate()
                    volumeError = nil
                } catch {
                    volumeError = error.localizedDescription
                }
                virtualActionBusy = false
                refresh()
            }
            return
        }
        virtualActionBusy = true
        volumeError = nil
        VirtualAudioInstaller.install { [weak self] result in
            guard let self else { return }
            virtualActionBusy = false
            switch result {
            case .success:
                virtualAudioRouter.refresh()
                volumeError = nil
            case .failure(let error):
                volumeError = error.localizedDescription
            }
            refresh()
        }
    }

    func shutdown() {
        endUpdates()
    }

    private func refreshVolume() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let result = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard result == noErr, device != AudioDeviceID(kAudioObjectUnknown) else {
            outputDevice = nil
            outputName = "无输出设备"
            outputDetail = outputName
            volumeAvailable = false
            muteAvailable = false
            virtualActionTitle = nil
            return
        }
        outputDevice = device
        outputName = Self.audioName(of: device) ?? "默认输出"
        let uid = Self.audioString(of: device, selector: kAudioDevicePropertyDeviceUID)
        let isTNTGoUSB = uid?.hasPrefix("AppleUSBAudioEngine:deltainno:Smartisan TNT go:") == true
        let isVirtualOutput = uid == VirtualAudioRouter.virtualUID

        var volumeAddress = Self.outputAddress(kAudioDevicePropertyVolumeScalar)
        var canSetVolume = DarwinBoolean(false)
        volumeAvailable = AudioObjectIsPropertySettable(device, &volumeAddress, &canSetVolume) == noErr
            && canSetVolume.boolValue
        if volumeAvailable {
            var scalar: Float = 0
            var volumeSize = UInt32(MemoryLayout<Float>.size)
            let volumeResult = AudioObjectGetPropertyData(
                device, &volumeAddress, 0, nil, &volumeSize, &scalar
            )
            if volumeResult == noErr {
                volume = Double(scalar)
            } else {
                volumeAvailable = false
            }
        }

        var muteAddress = Self.outputAddress(kAudioDevicePropertyMute)
        var canSetMute = DarwinBoolean(false)
        muteAvailable = AudioObjectIsPropertySettable(device, &muteAddress, &canSetMute) == noErr
            && canSetMute.boolValue
        // The USB descriptor exposes a mute-only output feature unit. Both
        // Core Audio and a direct UAC SET_CUR request report success, but the
        // device does not actually silence playback. Do not present that
        // ineffective flag as a working user-facing control.
        if isTNTGoUSB { muteAvailable = false }
        if muteAvailable {
            var muted: UInt32 = 0
            var muteSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &muteSize, &muted) == noErr {
                isMuted = muted != 0
            }
        }
        if isVirtualOutput, let error = virtualAudioRouter.lastError {
            outputDetail = error
        } else if isVirtualOutput {
            outputDetail = "\(outputName) · PCM 软件增益，转发至 TNT go"
        } else if isTNTGoUSB, !volumeAvailable {
            outputDetail = "\(outputName) · 无硬件音量控制，可启用软件音量"
        } else if !volumeAvailable {
            outputDetail = "\(outputName) · macOS 不允许调节此输出的软件音量"
        } else {
            outputDetail = outputName
        }
        if isVirtualOutput, virtualAudioRouter.lastError != nil {
            virtualActionTitle = "重试音频转发"
        } else if virtualAudioRouter.canOfferVirtualOutput {
            virtualActionTitle = virtualAudioRouter.virtualOutputAvailable
                ? "启用 TNT go 软件音量"
                : "安装软件音量驱动"
        } else {
            virtualActionTitle = nil
        }
    }

    private static func outputAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func audioName(of device: AudioDeviceID) -> String? {
        audioString(of: device, selector: kAudioObjectPropertyName)
    }

    private static func audioString(
        of device: AudioDeviceID,
        selector: AudioObjectPropertySelector
    ) -> String? {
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

    private static func hex(_ error: OSStatus) -> String {
        "0x\(String(UInt32(bitPattern: error), radix: 16))"
    }
}
