import Combine
import CoreAudio
import Foundation
import TNTGoRingC
import TNTCore

/// Drives the software-volume route: the system default output is the
/// source-built TNT Go virtual device, and this router plays the PCM the HAL plug-in
/// produced to the physical TNT go USB speaker.
///
/// Only the *output* side is routed. The virtual device declares no input
/// stream, so the microphone stays on the physical USB endpoint and this class
/// never asks for microphone permission or opens an input unit.
///
/// Threading: every call that can block against the audio server (device
/// enumeration, AudioUnit start/teardown, default-output writes) runs on
/// `routeQueue`, a private serial queue. The main thread only makes decisions
/// and publishes state, so a busy or restarting `coreaudiod` can never
/// beachball the UI. Completions carry the `routeEpoch` they were dispatched
/// under: a toggle-off or refresh that lands mid-operation invalidates the
/// stale result instead of resurrecting a torn-down route.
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
    @Published private(set) var ioCycleCount: UInt32 = 0
    @Published private(set) var transportDescription = "未连接"
    /// Volume/mute as the virtual device reports them, so the app shows the
    /// same state the system volume UI does.
    @Published private(set) var volume: Double = 1.0
    @Published private(set) var isMuted = false
    @Published private(set) var volumeAvailable = false
    @Published private(set) var muteAvailable = false
    @Published private(set) var installedDriverPresent = false
    @Published private(set) var driverUpdateNeeded = false
    /// True while an authorized uninstall is running, so the UI can disable the
    /// button instead of queueing a second authorization prompt.
    @Published private(set) var uninstallInFlight = false
    /// True while an authorized install is running (same anti-double-prompt guard).
    @Published private(set) var installInFlight = false

    /// Serial queue for every audio-server round-trip. See the threading note
    /// in the class documentation.
    private let routeQueue = DispatchQueue(label: "dev.tntgo.mac.virtual-audio-route", qos: .userInitiated)
    /// Bumped by `stopRoute()`; async completions compare against the value
    /// captured when they were dispatched and discard themselves when stale.
    private var routeEpoch: UInt64 = 0
    /// True while a route start (user-initiated or refresh-driven) is between
    /// dispatch and completion, so repeated refreshes do not stack AudioUnits.
    private var routeStartInFlight = false
    /// True while one `refresh()` enumeration is on the queue; the next timer
    /// tick skips instead of queueing a second one.
    private var refreshPending = false

    private var ring: OpaquePointer?
    private var output: OpaquePointer?
    private var activeVirtualID: AudioDeviceID?
    private var activePhysicalID: AudioDeviceID?
    private var virtualDeviceID: AudioDeviceID?
    private var lastOutputVolumeWrite: (value: Double, date: Date)?
    private var pendingVolume: Float?
    private var volumeFlushWork: DispatchWorkItem?

    /// Extra permission-free state for the settings UI: whether the app should
    /// offer to install the driver or to activate the existing one.
    var canInstall: Bool { VirtualAudioInstaller.bundledDriverURL != nil }

    /// True when the user could switch the default output to the virtual device
    /// right now.
    var canActivate: Bool {
        virtualDevicePresent && physicalSpeakerPresent && !isRouted && !driverUpdateNeeded
    }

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
        if isRouted {
            return "软件音量已启用"
        }
        if driverUpdateNeeded { return "驱动版本过旧，请先更新 TNT Go 驱动" }
        if !virtualDevicePresent { return installedDriverPresent ? "虚拟设备未加载" : "尚未安装 TNT Go 驱动" }
        if !physicalSpeakerPresent { return "未找到 TNT go USB 扬声器" }
        return "未启用"
    }

    /// True when the default output should be rescued after a route breaks:
    /// only a route this app was actually running leaves the system on a device
    /// nobody consumes. A default the *user* just picked in 系统设置 while the
    /// route was down stays untouched — reverting it within two seconds turns
    /// the sound settings into a fight the user cannot win.
    private var routeWasOurs: Bool {
        isRouted || activeVirtualID != nil
    }

    // MARK: - Refresh

    /// Pushes the current ring/output/device state into the published
    /// properties. Called periodically from `AppModel.refresh()` and right
    /// after any action. The audio-server work runs on `routeQueue`; decisions
    /// and publishing happen back on the main actor.
    func refresh() {
        guard !refreshPending else { return }
        refreshPending = true
        routeQueue.async { [weak self] in
            let devices = AudioDeviceLookup.allDevices()
            let defaultOutputID = AudioDeviceLookup.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
            let defaultOutputUID = defaultOutputID.flatMap {
                AudioDeviceLookup.string($0, selector: kAudioDevicePropertyDeviceUID)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshPending = false
                self.applyRefresh(devices: devices, defaultOutputUID: defaultOutputUID)
            }
        }
    }

    /// Decides what the route should do given fresh device data, using the
    /// live (main-actor) route state.
    private func applyRefresh(devices: [AudioDeviceLookup.Device], defaultOutputUID: String?) {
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
        driverUpdateNeeded = installedDriverPresent && VirtualAudioInstaller.installedDriverNeedsUpdate

        switch VirtualAudioIdentity.routeDecision(
            defaultOutputUID: defaultOutputUID,
            virtualDevicePresent: virtual != nil,
            physicalSpeakerPresent: physical != nil
        ) {
        case .idle:
            stopRoute()
            lastError = nil
        case .blocked(let reason):
            // Our device is still the system default but cannot be routed: the
            // TNT go speaker was unplugged or the driver went away. Rescue the
            // default output only when a route we were running broke — falling
            // back while the route was down would instead revert a device the
            // user just picked in 系统设置.
            let wasOurs = routeWasOurs
            stopRoute()
            if wasOurs, let fallbackID = Self.fallbackOutputID(from: devices) {
                routeQueue.async {
                    try? AudioDeviceLookup.setDefaultOutput(fallbackID)
                }
            }
            lastError = reason
        case .run:
            guard let virtual, let physical else { return }
            // A re-created device means the driver reloaded (new AudioDeviceID,
            // new ring): the old ring would never receive audio again.
            if output != nil, activePhysicalID == physical.id, activeVirtualID == virtual.id {
                lastError = nil
                refreshDiagnostics()
            } else if !routeStartInFlight {
                beginStartRoute(
                    virtual: virtual.id,
                    physical: physical.id,
                    wasOurs: routeWasOurs,
                    devices: devices
                )
            }
        }

        refreshVolumeState(for: virtual, preferLocal: lastOutputVolumeWrite?.value)
    }

    // MARK: - Activate / deactivate

    /// Makes the virtual device the system default output and starts routing.
    /// Every audio-server step hops to `routeQueue`, so the caller may `await`
    /// this from the main actor without any risk of blocking the UI.
    func activate() async throws {
        guard !routeStartInFlight else {
            throw RouterError.routeUnavailable("正在启动音频路由，请稍后重试")
        }
        routeStartInFlight = true
        defer { routeStartInFlight = false }
        let epoch = routeEpoch

        let devices = try await routeQueueTask { AudioDeviceLookup.allDevices() }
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
        let started = try await routeQueueTask {
            try Self.performStart(virtual: virtual.id, physical: physical.id)
        }

        // `setDefaultOutput` writes DefaultOutput and then DefaultSystemOutput.
        // If the second write fails the first has already moved, so keep the
        // previous pair and put it back instead of leaving half a switch.
        let previousDefaults = try await routeQueueTask { AudioDeviceLookup.defaultOutputs() }
        do {
            try await routeQueueTask { try AudioDeviceLookup.setDefaultOutput(virtual.id) }
        } catch {
            try? await routeQueueTask { AudioDeviceLookup.restoreDefaultOutputs(previousDefaults) }
            discard(started)
            throw error
        }

        // A refresh or toggle-off may have torn the route down while the hops
        // above were in flight. Do not resurrect it: undo the default-output
        // switch and drop the freshly started transport instead.
        guard routeEpoch == epoch, output == nil, ring == nil else {
            try? await routeQueueTask { AudioDeviceLookup.restoreDefaultOutputs(previousDefaults) }
            discard(started)
            return
        }

        ring = started.ring
        output = started.output
        activeVirtualID = virtual.id
        activePhysicalID = physical.id
        isRouted = true
        transportDescription = Self.describe(started.transport)
        playedFrames = 0
        ioCycleCount = 0
        lastError = nil
        refreshVolumeState(for: virtual, preferLocal: lastOutputVolumeWrite?.value)
    }

    /// Puts the physical speaker back as the default output and stops routing.
    ///
    /// Only touches the system defaults when this app actually took them over
    /// (`isRouted` / an active virtual device). Starting and quitting the app
    /// without ever enabling the software volume must leave the user's chosen
    /// output — an HDMI display or an external DAC — alone.
    ///
    /// The teardown and the default-output restore run on `routeQueue`;
    /// `completion` fires on the main queue once the system output is back on
    /// physical hardware (immediately when there was nothing to restore).
    func deactivate(completion: (() -> Void)? = nil) {
        let wasRouting = VirtualAudioIdentity.shouldRestoreDefaultOutput(
            isRouted: isRouted,
            hasActiveVirtualDevice: activeVirtualID != nil
        )
        stopRoute()
        guard wasRouting else {
            completion?()
            return
        }
        routeQueue.async {
            if let fallbackID = Self.fallbackOutputID(from: AudioDeviceLookup.allDevices()) {
                try? AudioDeviceLookup.setDefaultOutput(fallbackID)
            }
            DispatchQueue.main.async { completion?() }
        }
    }

    func shutdown() {
        // Quitting must never leave the system default on the virtual device —
        // with no consumer every app would be silent. Wait for the restore
        // (bounded) instead of racing the process exit against `routeQueue`.
        let wasRouting = VirtualAudioIdentity.shouldRestoreDefaultOutput(
            isRouted: isRouted,
            hasActiveVirtualDevice: activeVirtualID != nil
        )
        stopRoute()
        guard wasRouting else { return }
        routeQueue.sync {
            if let fallbackID = Self.fallbackOutputID(from: AudioDeviceLookup.allDevices()) {
                try? AudioDeviceLookup.setDefaultOutput(fallbackID)
            }
        }
    }

    /// Copies the bundled driver into the HAL directory with administrator
    /// authorization. Like `uninstall`, the default output goes back to
    /// physical hardware *before* the authorized commands run: the install
    /// restarts `coreaudiod`, so the virtual device briefly disappears — with
    /// the system still pointed at it, every app would be silent until the
    /// next refresh notices. Waiting for the deactivate also guarantees the
    /// AudioUnit is fully torn down before the audio server restarts under it.
    func install(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        guard !installInFlight else {
            completion(.failure(RouterError.installInProgress))
            return
        }
        installInFlight = true
        deactivate { [weak self] in
            VirtualAudioInstaller.install { [weak self] result in
                self?.installInFlight = false
                switch result {
                case .success:
                    // coreaudiod restarts; the device appears a moment later.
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
        deactivate { [weak self] in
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
    }

    // MARK: - Volume

    /// Writes the software volume into the virtual device, where the HAL
    /// plug-in applies it to sample data before the app forwards anything.
    /// Writes are time-throttled with a trailing flush, so dragging the slider
    /// cannot flood the HAL with per-frame writes yet the final position is
    /// always applied.
    func setVolume(_ value: Double) {
        let scalar = Float(min(max(value, 0), 1))
        if let last = lastOutputVolumeWrite, Date().timeIntervalSince(last.date) < 0.02 {
            // Inside the throttle window: defer the write. The trailing flush
            // makes the last value win even when no further events arrive.
            pendingVolume = scalar
            if volumeFlushWork == nil {
                let work = DispatchWorkItem { [weak self] in self?.flushPendingVolume() }
                volumeFlushWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: work)
            }
            return
        }
        writeVolume(scalar)
    }

    private func flushPendingVolume() {
        volumeFlushWork = nil
        guard let pending = pendingVolume else { return }
        pendingVolume = nil
        writeVolume(pending)
    }

    private func writeVolume(_ scalar: Float) {
        guard let virtualDeviceID else { return }
        pendingVolume = nil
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

    /// A freshly started transport, produced on `routeQueue` and adopted on the
    /// main actor once the caller's epoch is still current. `@unchecked`:
    /// the two fields are plain C handles with no cross-thread state.
    private struct StartedRoute: @unchecked Sendable {
        let ring: OpaquePointer
        let output: OpaquePointer
        let transport: UInt32
    }

    /// Attaches to the plug-in's shared ring and opens the AudioUnit against
    /// the physical speaker. Pure CoreAudio: no router state, safe on any
    /// thread (the non-realtime side).
    private nonisolated static func performStart(
        virtual: AudioDeviceID,
        physical: AudioDeviceID
    ) throws -> StartedRoute {
        guard let ring = tntgo_ring_attach() else {
            throw RouterError.routeUnavailable("虚拟设备尚未创建音频通道")
        }
        // Drop audio captured before this route started (for example the
        // system playing into the virtual device while the app was not
        // running): replaying it would produce a burst of stale sound.
        tntgo_ring_seek_to_write_head(ring)
        var reference: OpaquePointer?
        let status = TNTGoAudioOutputStart(physical, ring, &reference)
        if status != noErr || reference == nil {
            tntgo_ring_release(ring)
            throw RouterError.routeUnavailable(
                "打开 TNT go USB 扬声器失败（\(AudioDeviceLookup.hex(status))）"
            )
        }
        return StartedRoute(
            ring: ring,
            output: reference!,
            transport: tntgo_ring_transport(ring)
        )
    }

    /// Stops and disposes the AudioUnit, then unmaps the ring. Pure CoreAudio;
    /// the caller must have already cleared its references so nothing reads a
    /// handle that is being torn down.
    private nonisolated static func performTeardown(output: OpaquePointer?, ring: OpaquePointer?) {
        if let output {
            TNTGoAudioOutputStop(output)
        }
        if let ring {
            tntgo_ring_release(ring)
        }
    }

    /// Drops a transport that will never be adopted (stale epoch, failed
    /// default-output switch).
    private func discard(_ started: StartedRoute) {
        routeQueue.async {
            Self.performTeardown(output: started.output, ring: started.ring)
        }
    }

    /// C handles handed to `routeQueue` for teardown. `@unchecked`: plain
    /// C handles with no cross-thread state.
    private struct PendingTeardown: @unchecked Sendable {
        let output: OpaquePointer?
        let ring: OpaquePointer?
    }

    /// Clears the route references immediately and queues the teardown. The
    /// epoch bump invalidates any start completion dispatched before this call.
    private func stopRoute() {
        routeEpoch &+= 1
        let pending = PendingTeardown(output: self.output, ring: self.ring)
        self.output = nil
        self.ring = nil
        activeVirtualID = nil
        activePhysicalID = nil
        isRouted = false
        playedFrames = 0
        guard pending.output != nil || pending.ring != nil else { return }
        routeQueue.async {
            Self.performTeardown(output: pending.output, ring: pending.ring)
        }
    }

    /// Refresh-driven route start. `wasOurs` and `devices` are captured at
    /// dispatch time: the failure rescue needs to know whether the route that
    /// broke belonged to this app, and which outputs existed when the refresh
    /// ran.
    private func beginStartRoute(
        virtual: AudioDeviceID,
        physical: AudioDeviceID,
        wasOurs: Bool,
        devices: [AudioDeviceLookup.Device]
    ) {
        routeStartInFlight = true
        stopRoute()
        let epoch = routeEpoch
        routeQueue.async { [weak self] in
            do {
                let started = try Self.performStart(virtual: virtual, physical: physical)
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        // The router is gone; nothing reads these handles.
                        DispatchQueue.global(qos: .userInitiated).async {
                            Self.performTeardown(output: started.output, ring: started.ring)
                        }
                        return
                    }
                    guard self.routeEpoch == epoch else {
                        self.routeStartInFlight = false
                        self.discard(started)
                        return
                    }
                    self.routeStartInFlight = false
                    self.ring = started.ring
                    self.output = started.output
                    self.activeVirtualID = virtual
                    self.activePhysicalID = physical
                    self.isRouted = true
                    self.transportDescription = Self.describe(started.transport)
                    self.playedFrames = 0
                    self.ioCycleCount = 0
                    self.lastError = nil
                }
            } catch {
                if wasOurs, let fallbackID = Self.fallbackOutputID(from: devices) {
                    try? AudioDeviceLookup.setDefaultOutput(fallbackID)
                }
                DispatchQueue.main.async { [weak self] in
                    self?.routeStartInFlight = false
                    self?.lastError = error.localizedDescription
                }
            }
        }
    }

    private func refreshDiagnostics() {
        guard let output, let ring else { return }
        playedFrames = TNTGoAudioOutputFramesPlayed(output)
        transportDescription = Self.describe(tntgo_ring_transport(ring))
        // The heartbeat advances only while something actually plays into the
        // virtual device, so it is reported rather than used as a liveness
        // timeout: an idle default output is normal, not broken. Protection
        // against a stale ring comes from the session stamp that
        // `tntgo_ring_attach` compares.
        ioCycleCount = tntgo_ring_load_heartbeat(ring)
    }

    // MARK: - Volume state (refreshed off-main)

    private struct VolumeState: Sendable {
        /// nil = keep the currently published value.
        var volume: Double?
        var isMuted: Bool?
        var volumeAvailable: Bool
        var muteAvailable: Bool
    }

    private func refreshVolumeState(for virtual: AudioDeviceLookup.Device?, preferLocal: Double?) {
        routeQueue.async { [weak self] in
            let state = Self.readVolumeState(virtual: virtual, preferLocal: preferLocal)
            Task { @MainActor [weak self] in
                self?.applyVolumeState(state)
            }
        }
    }

    private func applyVolumeState(_ state: VolumeState) {
        volumeAvailable = state.volumeAvailable
        muteAvailable = state.muteAvailable
        if let volume = state.volume { self.volume = volume }
        if let isMuted = state.isMuted { self.isMuted = isMuted }
    }

    /// Reads volume/mute from the virtual device. Between writes the driver is
    /// the source of truth, but while the user drags a slider the HAL read can
    /// lag the write by a frame, so `preferLocal` (the last value this app
    /// wrote) wins when the property is not settable.
    private nonisolated static func readVolumeState(
        virtual: AudioDeviceLookup.Device?,
        preferLocal: Double?
    ) -> VolumeState {
        guard let virtual else {
            return VolumeState(volume: nil, isMuted: nil, volumeAvailable: false, muteAvailable: false)
        }
        var volume: Double?
        var volumeAddress = AudioDeviceLookup.outputAddress(kAudioDevicePropertyVolumeScalar)
        var settable = DarwinBoolean(false)
        let volumeAvailable = AudioObjectIsPropertySettable(virtual.id, &volumeAddress, &settable) == noErr
            && settable.boolValue
        if volumeAvailable {
            var scalar: Float = 0
            var size = UInt32(MemoryLayout<Float>.size)
            if AudioObjectGetPropertyData(virtual.id, &volumeAddress, 0, nil, &size, &scalar) == noErr {
                volume = Double(scalar)
            }
        } else {
            volume = preferLocal
        }

        var isMuted: Bool?
        var muteAddress = AudioDeviceLookup.outputAddress(kAudioDevicePropertyMute)
        var muteSettable = DarwinBoolean(false)
        let muteAvailable = AudioObjectIsPropertySettable(virtual.id, &muteAddress, &muteSettable) == noErr
            && muteSettable.boolValue
        if muteAvailable {
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(virtual.id, &muteAddress, 0, nil, &size, &muted) == noErr {
                isMuted = muted != 0
            }
        }
        return VolumeState(
            volume: volume,
            isMuted: isMuted,
            volumeAvailable: volumeAvailable,
            muteAvailable: muteAvailable
        )
    }

    /// Where to send the system output when the route stops: the physical TNT go
    /// speaker when it is still there, otherwise the Mac's own speakers. Leaving
    /// the system on a virtual device nobody consumes would silence every app.
    private nonisolated static func fallbackOutputID(
        from devices: [AudioDeviceLookup.Device]
    ) -> AudioDeviceID? {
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
        case .physicalTNTGo: return physical?.id
        case .builtIn: return builtIn?.id
        case .none: return nil
        }
    }

    /// Runs `work` on `routeQueue` and resumes on the awaiting (main) actor.
    private func routeQueueTask<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            routeQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func describe(_ transport: UInt32) -> String {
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
    case uninstallInProgress
    case installInProgress

    var errorDescription: String? {
        switch self {
        case .virtualDeviceMissing: return "未检测到 TNT go 软件音量设备，请先安装驱动"
        case .physicalSpeakerMissing: return "未找到 TNT go USB 扬声器，请检查连接"
        case .routeUnavailable(let detail): return detail
        case .uninstallInProgress: return "正在等待上一次卸载授权"
        case .installInProgress: return "正在等待上一次安装授权"
        }
    }
}
