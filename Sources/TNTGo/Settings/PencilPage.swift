import SwiftUI
import TNTCore

/// Observes the Bluetooth session directly for pairing and battery updates.
struct PencilPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pencil: PencilBluetoothModel
    @State private var pencilPIN = ""

    var body: some View {
        Group {
            SettingsCard("Smartisan Pencil") {
                HStack(spacing: 12) {
                    SettingsRows.deviceIcon("pencil.tip", connected: pencil.isConnected)
                    SettingsRows.settingsLabel("蓝牙手写笔",
                                  detail: pencil.isConnected
                                      ? (pencil.connectedName ?? "Smartisan Pencil")
                                      : pencil.statusText)
                    Spacer(minLength: 12)
                    StatusBadge(
                        pencilBadgeTitle,
                        color: pencil.isConnected ? .green : (pencil.isScanning || pencil.isConnecting ? .orange : .secondary),
                        systemImage: pencil.isConnected
                            ? "checkmark.circle.fill"
                            : (pencil.isScanning || pencil.isConnecting ? "circle.dotted" : "circle")
                    )
                }
                Divider()
                HStack(spacing: 10) {
                    Button(pencil.isScanning ? "正在搜索…" : "搜索手写笔",
                           systemImage: "antenna.radiowaves.left.and.right") {
                        pencil.scan()
                    }
                    .disabled(pencil.isScanning)
                    if pencil.isConnected {
                        Button("断开", systemImage: "xmark.circle") {
                            pencil.disconnect()
                        }
                    }
                    Spacer()
                    if pencil.isScanning {
                        ProgressView().controlSize(.small)
                    }
                }
                Text("唤醒手写笔并断开其他设备后再搜索。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if pencil.pairingNeedsConfirmation {
                SettingsCard("配对确认") {
                    Text("笔端显示的配对数字：\(pencil.pairingNumericValue ?? 0)")
                        .font(.headline.monospacedDigit())
                    SettingsRows.captionNote("数字一致时确认配对。")
                    HStack {
                        Button("拒绝", role: .cancel) { pencil.confirmPairing(false) }
                        Button("确认配对") { pencil.confirmPairing(true) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }

            if pencil.pairingNeedsPIN {
                SettingsCard("配对 PIN") {
                    HStack {
                        SecureField("蓝牙配对 PIN", text: $pencilPIN)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                        Button("提交") {
                            pencil.replyPIN(pencilPIN)
                            pencilPIN = ""
                        }
                        .disabled(pencilPIN.isEmpty)
                    }
                    SettingsRows.captionNote("请查看手写笔或说明书上的 PIN。")
                }
            }

            if !pencil.candidates.isEmpty {
                SettingsCard("发现的设备") {
                    ForEach(Array(pencil.candidates.enumerated()), id: \.element.id) { index, candidate in
                        HStack(spacing: 12) {
                            Image(systemName: "pencil.tip")
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.name)
                                    .font(.callout.weight(.medium))
                                Text(candidate.transport.rawValue)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("连接") {
                                pencil.connect(candidate)
                            }
                            .disabled(pencil.isConnecting || pencil.isConnected)
                        }
                        if index < pencil.candidates.count - 1 { Divider() }
                    }
                }
            }

            SettingsCard("手写笔输入") {
                SettingsRows.settingsToggle(
                    "启用手写笔",
                    detail: "关闭原生直接触控后仍可使用",
                    isOn: $model.penEnabled
                )
                Divider()
                PencilDrawingBoard(samples: model.penSamples)
            }

            SettingsCard("笔键动作") {
                Text("笔身按钮")
                    .font(.subheadline.weight(.medium))
                pencilActionRow("单击", selection: $model.pencilBarrelClickAction)
                Divider()
                pencilActionRow("双击", selection: $model.pencilBarrelDoubleClickAction)
                SettingsRows.captionNote("按住笔身按钮轻点屏幕可右键点击。")
                Divider()
                Text("顶端按钮")
                    .font(.subheadline.weight(.medium))
                pencilActionRow("单击", selection: $model.pencilTopClickAction)
                Divider()
                pencilActionRow("双击", selection: $model.pencilTopDoubleClickAction)
                Divider()
                pencilActionRow("长按", selection: $model.pencilTopLongPressAction)
            }

            if pencil.isConnected {
                SettingsCard("手写笔电池") {
                    HStack {
                        SettingsRows.settingsLabel("电量")
                        Spacer()
                        StatusBadge(
                            pencilChargingTitle,
                            color: pencilChargingColor,
                            systemImage: pencilChargingIcon
                        )
                        Text(pencil.batteryLevel.map { "\($0)%" } ?? "未知")
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    private var pencilBadgeTitle: String {
        if pencil.isConnected { return "已连接" }
        if pencil.isConnecting { return "连接中" }
        if pencil.isScanning { return "搜索中" }
        return "未连接"
    }

    private var pencilChargingTitle: String {
        switch pencil.chargingState {
        case .unknown: return "状态未知"
        case .charging: return "正在充电"
        case .notCharging: return "未充电"
        }
    }

    private var pencilChargingIcon: String {
        switch pencil.chargingState {
        case .unknown: return "questionmark.circle"
        case .charging: return "bolt.fill"
        case .notCharging: return "circle"
        }
    }

    private var pencilChargingColor: Color {
        switch pencil.chargingState {
        case .unknown: return .secondary
        case .charging: return .green
        case .notCharging: return .secondary
        }
    }

    private func pencilActionRow(_ title: String, selection: Binding<PencilButtonAction>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(PencilButtonAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 150)
        }
    }
}
