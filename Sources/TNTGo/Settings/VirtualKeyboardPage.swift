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
                    detail: model.touchPanelsAvailable ? nil : "需要已连接的原生触屏",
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
                SettingsRows.captionNote("拖动顶部移动，拖动底边缩放。")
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
                    isOn: $model.autoKeyboardIgnoresExternalKeyboards
                )
                if model.autoKeyboardIgnoresExternalKeyboards {
                    Divider()
                    externalKeyboardList
                }
                if let status = model.autoKeyboardStatus {
                    Divider()
                    SettingsRows.captionNote(status)
                }
            }
        }
    }

    @ViewBuilder
    private var externalKeyboardList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择要忽略的外接键盘")
                .font(.callout.weight(.medium))
            if model.externalKeyboards.isEmpty {
                SettingsRows.captionNote("未检测到外接键盘。")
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
                Text(device.transport.uppercased())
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
}
