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
                    detail: "iPhone 26 键布局（字母 / 123 / #+=），支持长按变体字符",
                    isOn: $model.virtualKeyboardVisible
                )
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
                    detail: "检测到实体键盘时也自动显示",
                    isOn: $model.autoKeyboardIgnoresExternalKeyboards
                )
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
}
