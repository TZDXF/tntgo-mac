import SwiftUI
import TNTCore

/// The pencil page observes the Bluetooth session (`pencil`) and the pen's
/// live digitizer status (`pen`) directly, so pairing confirmations, PIN
/// prompts, the candidate list and pressure/tilt readouts appear the moment
/// they change instead of waiting for the settings poll. `AppModel` remains
/// only for the settings bindings (`penEnabled`, pen-key actions).
struct PencilPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var pencil: PencilBluetoothModel
    @ObservedObject var pen: PenStatusModel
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
                    Text("请核对笔端提示。若数字一致，点击“确认配对”。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                    Text("通常由笔端或说明书提供；没有要求时不会出现此项。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                                Text("\(candidate.transport.rawValue) · \(candidate.detail)")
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
                HStack {
                    SettingsRows.deviceIcon("pencil.tip", connected: pen.inRange)
                    SettingsRows.settingsLabel(
                        pen.active
                            ? (pen.barrelClickSent ? "笔身按钮右键" : "正在书写")
                            : (pen.inRange ? "笔已靠近屏幕" : "等待笔输入"),
                        detail: model.penEnabled ? "压感与倾角已启用" : "已在触屏页停用"
                    )
                    Spacer()
                    StatusBadge(
                        pen.active ? (pen.barrelClickSent ? "右键" : "落笔") : (pen.inRange ? "悬停" : "待机"),
                        color: pen.active ? (pen.barrelClickSent ? .orange : .green) : (pen.inRange ? .orange : .secondary),
                        systemImage: pen.active ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                HStack {
                    SettingsRows.settingsLabel("笔尖压力")
                    Spacer()
                    Text("\(pen.pressure) / 4095")
                        .monospacedDigit()
                }
                Divider()
                HStack {
                    SettingsRows.settingsLabel("倾角 X / Y")
                    Spacer()
                    Text("\(pen.tiltX)° / \(pen.tiltY)°")
                        .monospacedDigit()
                }
                Divider()
                HStack {
                    SettingsRows.settingsLabel(
                        "笔键事件",
                        detail: pencil.lastButtonGesture.map { "最近：\(pencilGestureTitle($0))" } ?? "尚未检测到笔键"
                    )
                    Spacer()
                    Text(pencil.lastButtonEventAt.map { "\(pencil.buttonEventCount) 次 · \($0.formatted(date: .omitted, time: .standard))" } ?? "尚未收到")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            SettingsCard("手写笔画板") {
                PencilDrawingBoard(
                    samples: pen.samples,
                    sample: pen.sample,
                    pressure: pen.pressure,
                    isActive: pen.active && !pen.barrelClickSent,
                    isInRange: pen.inRange
                )
            }

            SettingsCard("笔键动作") {
                Text("笔身按钮")
                    .font(.subheadline.weight(.medium))
                pencilActionRow("单击", selection: $model.pencilBarrelClickAction)
                Divider()
                pencilActionRow("双击", selection: $model.pencilBarrelDoubleClickAction)
                Text("按住笔身按钮并点击屏幕可直接右键。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Text("顶端按钮")
                    .font(.subheadline.weight(.medium))
                pencilActionRow("单击", selection: $model.pencilTopClickAction)
                Divider()
                pencilActionRow("双击", selection: $model.pencilTopDoubleClickAction)
                Divider()
                pencilActionRow("长按", selection: $model.pencilTopLongPressAction)
                Text("单击会等待双击判定；默认不执行操作。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if pencil.isConnected {
                SettingsCard("蓝牙连接详情") {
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

            SettingsCard("蓝牙诊断") {
                DisclosureGroup("显示原始报文与服务") {
                    VStack(alignment: .leading, spacing: 12) {
                        if !pencil.services.isEmpty {
                            Text("已发现的服务")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach(pencil.services, id: \.self) { service in
                                Text(service)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        HStack {
                            Text("原始报文")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("复制诊断信息", systemImage: "doc.on.doc") {
                                pencil.copyDiagnostics()
                            }
                            .controlSize(.small)
                        }
                        Text(pencil.logLines.isEmpty
                             ? "连接后显示原始报文。"
                             : pencil.logLines.suffix(30).joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .padding(.top, 8)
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

    private func pencilGestureTitle(_ event: PencilButtonGestureEvent) -> String {
        let button = switch event.button {
        case .barrel: "笔身"
        case .top: "顶端"
        }
        let gesture = switch event.gesture {
        case .singleClick: "单击"
        case .doubleClick: "双击"
        case .longPress: "长按"
        }
        return "\(button) · \(gesture)"
    }
}
