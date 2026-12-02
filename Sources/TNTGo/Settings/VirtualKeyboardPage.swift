import SwiftUI
import TNTCore

/// Settings for the floating on-screen keyboard. Physical-keyboard shortcuts
/// stay on `KeyboardPage`; everything here drives the virtual panel only.
struct VirtualKeyboardPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("虚拟键盘") {
                SettingsRows.settingsToggle(
                    "显示虚拟键盘",
                    detail: model.touchPanelsAvailable ? "iPhone 26 键布局（字母 / 123 / #+=），支持长按变体字符" : "需要已连接的原生触屏",
                    isOn: $model.virtualKeyboardVisible
                )
                .disabled(!model.touchPanelsAvailable)
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("重置悬浮面板", detail: "恢复默认位置和大小")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetVirtualPanels()
                    }
                }
                Text("拖动顶部移动，拖动底边缩放。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("自动显示虚拟键盘") {
                SettingsRows.settingsToggle(
                    "聚焦输入框时自动显示",
                    isOn: $model.autoKeyboardEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "失焦后自动隐藏",
                    detail: "仅隐藏自动弹出的键盘",
                    isOn: $model.autoKeyboardHideOnFocusLoss
                )
                Divider()
                SettingsRows.settingsToggle(
                    "忽略外接键盘检查",
                    detail: "打开后，只忽略下方勾选的实体键盘",
                    isOn: $model.autoKeyboardIgnoresExternalKeyboards
                )
                if model.autoKeyboardIgnoresExternalKeyboards {
                    Divider()
                    externalKeyboardList
                }
                if let status = model.autoKeyboardStatus {
                    Divider()
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("需要辅助功能权限；不读取输入内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
        }
    }

    @ViewBuilder
    private var externalKeyboardList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("已连接的外接实体键盘")
                .font(.callout.weight(.medium))
            if model.externalKeyboards.isEmpty {
                SettingsRows.captionNote("暂未检测到外接实体键盘。连接后会显示在这里。")
            } else {
                VStack(spacing: 0) {
                    ForEach(model.externalKeyboards, id: \.persistentIdentifier) { device in
                        externalKeyboardRow(device)
                        if device.persistentIdentifier != model.externalKeyboards.last?.persistentIdentifier {
                            Divider().padding(.leading, 46)
                        }
                    }
                }
            }
            SettingsRows.captionNote(
                "只按设备是否存在判断，不读取按键。勾选结果会保存，键盘重新连接后仍然有效。"
            )
        }
    }

    private func externalKeyboardRow(_ device: KeyboardDeviceInfo) -> some View {
        HStack(spacing: 12) {
            SettingsRows.deviceIcon(
                "keyboard",
                connected: model.isExternalKeyboardIgnored(device)
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(device.product)
                    .font(.body)
                Text(keyboardDetail(device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            Toggle(
                "忽略 \(device.product)",
                isOn: Binding(
                    get: { model.isExternalKeyboardIgnored(device) },
                    set: { model.setExternalKeyboard(device, ignored: $0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .accessibilityLabel("忽略 \(device.product)")
        }
        .padding(.vertical, 7)
    }

    private func keyboardDetail(_ device: KeyboardDeviceInfo) -> String {
        var parts = [device.transport.uppercased()]
        if let vendor = device.vendorID, let product = device.productID {
            parts.append(String(format: "0x%04X:0x%04X", vendor, product))
        }
        return parts.joined(separator: " · ")
    }
}
