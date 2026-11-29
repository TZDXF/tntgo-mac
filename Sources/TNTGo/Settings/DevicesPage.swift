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
                deviceStatusRow(
                    "触屏",
                    detail: model.touchConnected ? "TNT go 多点触屏" : "未检测到触屏",
                    icon: "hand.draw",
                    connected: model.touchConnected,
                    active: model.touchActive
                )
                Divider()
                deviceStatusRow(
                    "触控板",
                    detail: model.trackpadConnected ? "TNT go 内置触控板" : "未检测到触控板",
                    icon: "computermouse",
                    connected: model.trackpadConnected,
                    active: model.trackpadActive
                )
                Divider()
                deviceStatusRow(
                    "手写笔",
                    detail: pencil.isConnected
                        ? (pencil.connectedName ?? "Smartisan Pencil")
                        : pencil.statusText,
                    icon: "pencil.tip",
                    connected: pencil.isConnected,
                    active: pencil.isConnected
                )
            }

            SettingsCard("电池与充电") {
                HStack(spacing: 12) {
                    SettingsRows.deviceIcon(batteryIcon, connected: model.batteryConnected)
                    SettingsRows.settingsLabel(
                        model.batteryPercentage.map { "电量 \($0)%" } ?? "TNT go 电池",
                        detail: model.batteryConnected ? batteryPowerSourceText : "未检测到 TNT go 电池报告"
                    )
                    Spacer()
                    StatusBadge(
                        model.batteryStateText,
                        color: model.batteryStatus?.chargingState == .charging ? .green : .secondary,
                        systemImage: model.batteryStatus?.chargingState == .charging ? "bolt.fill" : "circle"
                    )
                }

                if let status = model.batteryStatus {
                    DisclosureGroup("电池详情") {
                        VStack(alignment: .leading, spacing: 12) {
                            batteryDetailRow("电压", value: String(format: "%.3f V", Double(status.voltageMillivolts) / 1000))
                            Divider()
                            batteryDetailRow("电流", value: "\(status.currentMilliamps) mA")
                            Divider()
                            batteryDetailRow("温度", value: String(format: "%.1f °C", Double(status.temperatureTenthsCelsius) / 10))
                            Divider()
                            batteryDetailRow("状态码", value: "\(status.statusCode)")
                            Divider()
                            batteryDetailRow("附加字段", value: "\(status.auxiliaryValue)")
                            VStack(alignment: .leading, spacing: 6) {
                                Text("原始报告")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(status.rawReport)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.top, 8)
                    }
                }
            }

            SettingsCard("软件音量") {
                HStack(alignment: .center, spacing: 12) {
                    SettingsRows.deviceIcon("speaker.wave.2", connected: virtualAudio.virtualDevicePresent)
                    SettingsRows.settingsLabel(
                        "TNT go 软件音量",
                        detail: virtualAudio.statusText
                    )
                    Spacer(minLength: 16)
                    StatusBadge(
                        virtualAudio.isRouted ? "已启用" : "未启用",
                        color: virtualAudio.isRouted ? .green : .secondary,
                        systemImage: virtualAudio.isRouted
                            ? "checkmark.circle.fill" : "circle"
                    )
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
                        SettingsRows.captionNote("安装或更新需管理员授权，声音会短暂中断。")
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
                        Text("卸载驱动")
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
                Text("可直接用于 FaceTime 和会议应用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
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
            Text("将切回物理扬声器，删除驱动并重启音频服务。")
        }
    }

    private var batteryIcon: String {
        model.batterySymbolName
    }

    private var batteryPowerSourceText: String {
        switch model.batteryStatus?.chargingState {
        case .charging: "正在充电"
        case .discharging: "正在使用电池"
        case .notCharging: "未充电"
        case nil: "正在读取"
        }
    }

    private func batteryDetailRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .font(.callout)
    }

    private func deviceStatusRow(_ title: String, detail: String, icon: String, connected: Bool, active: Bool) -> some View {
        HStack(spacing: 12) {
            SettingsRows.deviceIcon(icon, connected: connected)
            SettingsRows.settingsLabel(title, detail: detail)
            Spacer()
            StatusBadge(
                active ? "运行中" : (connected ? "等待权限" : "未连接"),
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
