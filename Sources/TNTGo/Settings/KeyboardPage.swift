import SwiftUI
import TNTCore

struct KeyboardPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("TNT go 实体键盘") {
                HStack(alignment: .center, spacing: 12) {
                    SettingsRows.deviceIcon("keyboard", connected: model.keyboardShortcutsActive)
                    SettingsRows.settingsLabel(
                        "键盘接入模式",
                        detail: keyboardModeDetail
                    )
                    Spacer(minLength: 12)
                    StatusBadge(
                        model.keyboardShortcutsActive
                            ? model.keyboardShortcutsExclusive ? "快捷键已启用" : "兼容模式"
                            : "原生模式",
                        color: model.keyboardShortcutsActive ? .green : .secondary,
                        systemImage: model.keyboardShortcutsActive ? "checkmark.circle.fill" : "keyboard"
                    )
                }
                Divider()
                SettingsRows.settingsToggle(
                    "启用 Fn 快捷键",
                    detail: "将键帽上的返回、Spotlight、应用切换、音量和截图图标转换为 Mac 操作",
                    isOn: $model.keyboardShortcutsEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "语音键按住说话",
                    detail: model.keyboardDictationHoldToTalk
                        ? "按住语音键开始听写，松手结束"
                        : "按一下语音键开始听写，再按一下结束",
                    isOn: $model.keyboardDictationHoldToTalk
                )
                .disabled(!model.keyboardShortcutsEnabled)
                Text("键盘不会上报 Fn 的按住状态。启用快捷键后，功能键优先执行键帽图标；需要标准 F 键时请关闭此功能。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("快捷键") {
                Text("Fn 灯灭时直接按功能键；灯亮时按住 Fn 组合使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                    shortcutRow("Esc", action: "返回", detail: "灯亮时单击为标准 Esc")
                    shortcutRow("F1", action: "Spotlight", detail: "打开系统搜索")
                    shortcutRow("F2", action: "切换应用", detail: "打开应用切换器")
                    shortcutRow("F7 – F9", action: "声音", detail: "灯亮单按为标准 F 键，Fn 组合调节音量")
                    shortcutRow("F10 – F11", action: "原生按键", detail: "灯灭可调亮度；灯亮为标准 F 键")
                    shortcutRow("F12", action: "区域截图", detail: "灯灭时打开 macOS 截图工具；灯亮为标准 F12")
                }
                Text("F3–F6 不绑定动作。使用语音键前，请先在 macOS 系统设置中启用听写。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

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

    private var keyboardModeDetail: String {
        if model.keyboardShortcutsActive {
            return model.keyboardShortcutsExclusive
                ? "已独占接管 TNT go 键盘，普通输入、组合键与长按重复保持可用"
                : "普通输入和音量由 macOS 处理，其余 Fn 动作由 TNT go 转换"
        }
        if !model.keyboardShortcutsEnabled {
            return "快捷键已关闭，键盘由 macOS 原生驱动处理"
        }
        if !model.eventPostingGranted {
            return "需要辅助功能权限，授权后自动启用 Fn 快捷键"
        }
        return "系统未允许独占键盘，当前保留 macOS 原生键盘"
    }

    private func shortcutRow(_ keys: String, action: String, detail: String) -> some View {
        GridRow(alignment: .center) {
            Text(keys)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 76, minHeight: 26)
                .padding(.horizontal, 7)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(action)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
