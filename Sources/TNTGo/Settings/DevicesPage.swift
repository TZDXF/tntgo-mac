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
                    Divider()
                    batteryDetailRow("电池电压", value: String(format: "%.3f V", Double(status.voltageMillivolts) / 1000))
                    Divider()
                    batteryDetailRow("电池电流", value: "\(status.currentMilliamps) mA")
                    Divider()
                    batteryDetailRow("电池温度", value: String(format: "%.1f °C", Double(status.temperatureTenthsCelsius) / 10))
                    Divider()
                    batteryDetailRow("设备状态码", value: "\(status.statusCode)")
                    Divider()
                    batteryDetailRow("附加字段", value: "\(status.auxiliaryValue)")
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("原始电池报告")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(status.rawReport)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    Text("充电与放电根据电流方向判断；设备状态码和附加字段按原值展示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
                        virtualAudio.isRouted ? "已接管输出" : "未启用",
                        color: virtualAudio.isRouted ? .green : .secondary,
                        systemImage: virtualAudio.isRouted
                            ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                HStack {
                    SettingsRows.captionNote("系统默认输出指向 TNT Go 虚拟声卡，音量和静音在虚拟声卡层作用于采样数据，再由 App 读取回环并转发到 TNT go USB 扬声器。驱动不创建虚拟输入设备，软件音量不需要麦克风权限；系统麦克风始终使用物理 USB 输入。安装或更新驱动需要管理员授权并重启 coreaudiod，声音会短暂中断。")
                    Spacer(minLength: 12)
                    Button(softwareVolumePrimaryTitle) {
                        performSoftwareVolumePrimaryAction()
                    }
                    .disabled(softwareVolumeActionDisabled)
                }
                Divider()
                HStack(spacing: 10) {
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
                    Spacer()
                    if virtualAudio.isRouted {
                        Button("切回 USB 扬声器") { virtualAudio.deactivate() }
                    }
                }
                if virtualAudio.installedDriverPresent {
                    Divider()
                    HStack(alignment: .center, spacing: 12) {
                        SettingsRows.settingsLabel(
                            "卸载驱动",
                            detail: "先在授权卸载前切回物理扬声器，再删除 /Library/Audio/Plug-Ins/HAL 下的驱动并重启 coreaudiod"
                        )
                        Spacer(minLength: 16)
                        Button("卸载驱动…") { showingUninstallConfirmation = true }
                        .disabled(virtualAudio.uninstallInFlight)
                    }
                }
            }

            SettingsCard("摄像头与麦克风") {
                mediaStatusRow("摄像头", name: media.cameraName, connected: media.cameraConnected, icon: "camera")
                Divider()
                mediaStatusRow("麦克风", name: media.microphoneName, connected: media.microphoneConnected, icon: "mic")
                Text("由 macOS 原生 UVC / USB 音频驱动支持，可直接在 FaceTime 和会议软件中选择。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                HStack {
                    Spacer()
                    Button("测试摄像头与麦克风", systemImage: "camera.metering.center.weighted") {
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
            Text("卸载前会先把系统默认输出切回 TNT go USB 扬声器（未连接时切回内置扬声器），然后请求管理员授权删除驱动并重启 coreaudiod。卸载后“TNT Go”会从系统声音设置里消失。")
        }
    }

    private var batteryIcon: String {
        model.batterySymbolName
    }

    private var batteryPowerSourceText: String {
        switch model.batteryStatus?.chargingState {
        case .charging: "外部供电，正在为电池充电"
        case .discharging: "电池供电，正在放电"
        case .notCharging: "未检测到充电电流"
        case nil: "正在读取完整电池状态"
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
        if virtualAudio.virtualDevicePresent { return virtualAudio.canActivate ? "启用软件音量" : "等待设备" }
        return virtualAudio.canInstall ? "安装 TNT Go 驱动" : "缺少驱动"
    }

    private var softwareVolumeActionDisabled: Bool {
        if virtualAudio.isRouted || virtualAudio.installInFlight { return true }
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
        if virtualAudio.virtualDevicePresent {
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
