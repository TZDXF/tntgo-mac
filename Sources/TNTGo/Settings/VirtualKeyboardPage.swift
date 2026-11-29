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
                    detail: "在屏幕上显示字母、数字、符号三种布局，含 ⌘ ⌥ ⌃ 修饰键",
                    isOn: $model.virtualKeyboardVisible
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("重置悬浮面板", detail: "把虚拟键盘和触控原点恢复为默认大小和位置")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetVirtualPanels()
                    }
                }
                Text("拖动键盘顶部的白条移动位置，拖动底部边缘等比缩放。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("自动显示虚拟键盘") {
                SettingsRows.settingsToggle(
                    "聚焦输入框时自动显示",
                    detail: "文本输入框获得焦点时自动弹出，并优先放在输入框下方",
                    isOn: $model.autoKeyboardEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "失焦后自动隐藏",
                    detail: "仅在键盘是自动弹出的情况下生效；手动打开的键盘不会被自动隐藏",
                    isOn: $model.autoKeyboardHideOnFocusLoss
                )
                Divider()
                SettingsRows.settingsToggle(
                    "忽略外接键盘检查",
                    detail: "实体键盘关机但接收器仍连接时，也允许自动显示虚拟键盘",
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
                Text("仅检测控件的角色与位置，不读取输入内容。此功能需要辅助功能权限，检测到外接实体键盘时默认不会自动显示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
        }
    }
}
