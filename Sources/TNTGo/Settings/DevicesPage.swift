import SwiftUI
import TNTCore

/// The devices page reads four observables directly: `AppModel` for the HID
/// interfaces and the battery, and the pencil / audio / media sub-models for
/// their live state. The media test sheet and the uninstall confirmation are
/// owned here because this page is their only entry point.
struct DevicesPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pencil: PencilBluetoothModel
    @ObservedObject var virtualAudio: VirtualAudioRouter
    @ObservedObject var media: MediaDeviceModel

    @State private var showingMediaTest = false
    @State private var showingUninstallConfirmation = false

    var body: some View {
        Group {
            SettingsCard("Smartisan TNT go") {
                connectionStatus
                Divider()
                deviceStatusRow(
                    "触屏",
                    detail: model.touchConnected && !model.touchActive ? "请在「触屏」中启用原生触屏" : nil,
                    icon: "hand.draw",
                    connected: model.touchConnected,
                    active: model.touchActive
                )
                Divider()
                deviceStatusRow(
                    "触控板",
                    icon: "computermouse",
                    connected: model.trackpadConnected,
                    active: model.trackpadActive,
                    inactiveTitle: "等待权限"
                )
                Divider()
                deviceStatusRow(
                    "手写笔",
                    detail: pencil.isConnected ? pencil.connectedName : nil,
                    icon: "pencil.tip",
                    connected: pencil.isConnected,
                    active: pencil.isConnected
                )
            }

            SettingsCard("电池与充电") {
                HStack(spacing: 12) {
                    SettingsRows.deviceIcon(batteryIcon, connected: model.batteryConnected)
                    SettingsRows.settingsLabel(
                        model.batteryPercentage.map { "电量 \($0)%" } ?? "TNT go 电池"
                    )
                    Spacer()
                    StatusBadge(
                        model.batteryStateText,
                        color: model.batteryStatus?.chargingState == .charging ? .green : .secondary,
                        systemImage: model.batteryStatus?.chargingState == .charging ? "bolt.fill" : "circle"
                    )
                }
            }

            SettingsCard("软件音量") {
                HStack(alignment: .center, spacing: 12) {
                    SettingsRows.deviceIcon("speaker.wave.2", connected: virtualAudio.virtualDevicePresent)
                    SettingsRows.settingsLabel(virtualAudio.statusText)
                    Spacer()
                }
                Divider()
                if virtualAudio.virtualDevicePresent && !virtualAudio.driverUpdateNeeded {
                    Toggle("启用软件音量", isOn: Binding(
                        get: { virtualAudio.isRouted },
                        set: { enabled in
                            if enabled {
                                performSoftwareVolumePrimaryAction()
                            } else {
                                virtualAudio.deactivate()
                            }
                        }
                    ))
                    .disabled(!virtualAudio.isRouted && !virtualAudio.canActivate)
                } else {
                    HStack {
                        SettingsRows.captionNote("需管理员授权，声音会短暂中断。")
                        Spacer(minLength: 12)
                        Button(softwareVolumePrimaryTitle) {
                            performSoftwareVolumePrimaryAction()
                        }
                        .disabled(softwareVolumeActionDisabled)
                    }
                }
                if virtualAudio.installedDriverPresent {
                    Divider()
                    HStack {
                        Spacer()
                        Button("卸载驱动…") { showingUninstallConfirmation = true }
                            .disabled(virtualAudio.uninstallInFlight)
                    }
                }
            }

            SettingsCard("摄像头与麦克风") {
                mediaStatusRow("摄像头", name: media.cameraName, connected: media.cameraConnected, icon: "camera")
                Divider()
                mediaStatusRow("麦克风", name: media.microphoneName, connected: media.microphoneConnected, icon: "mic")
                HStack {
                    Spacer()
                    Button("测试音视频", systemImage: "camera.metering.center.weighted") {
                        showingMediaTest = true
                    }
                }
            }
        }
        .sheet(isPresented: $showingMediaTest, onDismiss: { media.stopCapture() }) {
            MediaDeviceView(model: media)
        }
        .alert("卸载 TNT go 软件音量驱动？", isPresented: $showingUninstallConfirmation) {
            Button("取消", role: .cancel) {}
            Button("卸载", role: .destructive) { uninstallSoftwareVolumeDriver() }
        } message: {
            Text("将切回设备扬声器，声音会短暂中断。")
        }
    }

    private var connectionStatus: some View {
        let title: String
        let detail: String?
        switch model.connection {
        case .connected:
            title = "视频与 USB 数据已连接"
            detail = nil
        case .displayOnly:
            title = "画面已连接，USB 数据未连接"
            detail = "请重新插拔 USB-C 线，或使用支持视频和数据的线直连 Mac。"
        case .noVideo:
            title = "USB 数据已连接，画面未连接"
            detail = "请重新插拔 USB-C 线，或改用支持视频的线和接口。"
        case .videoDidNotReconnect:
            title = "Mac 重启后画面尚未恢复"
            detail = "请重新插拔 USB-C 线。"
        case .portWithoutVideo:
            title = "当前 Mac 接口不支持视频输出"
            detail = "请改用支持视频输出的接口。"
        case .usb2OnlyCable:
            title = "当前 USB-C 线不支持视频"
            detail = "请更换支持视频的 USB-C 线。"
        case .notDetected:
            title = "未检测到 TNT go"
            detail = nil
        }
        let (symbol, color): (String, Color) = switch model.connection {
        case .connected: ("checkmark.circle.fill", .green)
        case .notDetected: ("circle", .secondary)
        default: ("exclamationmark.circle.fill", .orange)
        }
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var batteryIcon: String {
        model.batterySymbolName
    }

    private func deviceStatusRow(
        _ title: String,
        detail: String? = nil,
        icon: String,
        connected: Bool,
        active: Bool,
        inactiveTitle: String = "未启用"
    ) -> some View {
        HStack(spacing: 12) {
            SettingsRows.deviceIcon(icon, connected: connected)
            SettingsRows.settingsLabel(title, detail: detail)
            Spacer()
            StatusBadge(
                active ? "运行中" : (connected ? inactiveTitle : "未连接"),
                color: active ? .green : .secondary,
                systemImage: active ? "checkmark.circle.fill" : "circle"
            )
        }
    }

    private func mediaStatusRow(_ title: String, name: String, connected: Bool, icon: String) -> some View {
        HStack(spacing: 12) {
            SettingsRows.deviceIcon(icon, connected: connected)
            SettingsRows.settingsLabel(title, detail: name)
            Spacer()
            StatusBadge(
                connected ? "已连接" : "未连接",
                color: connected ? .green : .secondary,
                systemImage: connected ? "checkmark.circle.fill" : "circle"
            )
        }
    }

    private var softwareVolumePrimaryTitle: String {
        if virtualAudio.isRouted { return "已启用" }
        if virtualAudio.driverUpdateNeeded {
            return virtualAudio.canInstall ? "更新 TNT Go 驱动" : "缺少新驱动"
        }
        if virtualAudio.virtualDevicePresent { return virtualAudio.canActivate ? "启用软件音量" : "等待设备" }
        return virtualAudio.canInstall ? "安装 TNT Go 驱动" : "缺少驱动"
    }

    private var softwareVolumeActionDisabled: Bool {
        if virtualAudio.isRouted || virtualAudio.installInFlight { return true }
        if virtualAudio.driverUpdateNeeded { return !virtualAudio.canInstall }
        if virtualAudio.virtualDevicePresent { return !virtualAudio.canActivate }
        return !virtualAudio.canInstall
    }

    private func uninstallSoftwareVolumeDriver() {
        virtualAudio.uninstall { result in
            if case .failure(let error) = result {
                model.lastError = error.localizedDescription
            }
        }
    }

    private func performSoftwareVolumePrimaryAction() {
        if virtualAudio.virtualDevicePresent && !virtualAudio.driverUpdateNeeded {
            Task { @MainActor in
                do {
                    try await virtualAudio.activate()
                } catch {
                    model.lastError = error.localizedDescription
                }
                virtualAudio.refresh()
            }
            return
        }
        virtualAudio.install { result in
            if case .failure(let error) = result {
                model.lastError = error.localizedDescription
            }
        }
    }
}
