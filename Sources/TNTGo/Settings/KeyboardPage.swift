import SwiftUI
import TNTCore

struct KeyboardPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("实体键盘") {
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
                    detail: "使用键帽图标对应的 Mac 快捷键",
                    isOn: $model.keyboardShortcutsEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "语音键按住说话",
                    detail: model.keyboardDictationHoldToTalk
                        ? "按住说话，松手结束"
                        : "按一下语音键开始听写，再按一下结束",
                    isOn: $model.keyboardDictationHoldToTalk
                )
                .disabled(!model.keyboardShortcutsEnabled)
                Text("需要标准 F 键时，请关闭 Fn 快捷键。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("快捷键") {
                Text("Fn 灯灭时直接按功能键；灯亮时按住 Fn 组合使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SettingsRows.pickerRow(
                    "截图方式",
                    detail: "实体键盘和手写笔的“截图”动作共用此方式",
                    options: ScreenshotMode.allCases.map { (label: $0.title, value: $0.rawValue) },
                    selection: Binding(
                        get: { model.screenshotMode.rawValue },
                        set: { model.screenshotMode = ScreenshotMode(rawValue: $0) ?? .selection }
                    )
                )
                Divider()
                ForEach([InputTrigger.back, .search, .apps, .capture], id: \.self) { trigger in
                    InputBindingRow(model: model, trigger: trigger)
                }
                SettingsRows.captionNote("F7–F9 调节音量，F10–F11 调节亮度。")
                Text("F3–F6 保留原生按键；听写需先在系统设置中启用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

        }
    }

    private var keyboardModeDetail: String {
        if model.keyboardShortcutsActive {
            return model.keyboardShortcutsExclusive
                ? "快捷键已接管，普通输入保持可用"
                : "普通输入由 macOS 处理，Fn 动作由 TNT go 转换"
        }
        if !model.keyboardShortcutsEnabled {
            return "快捷键已关闭"
        }
        if !model.eventPostingGranted {
            return "需要辅助功能权限"
        }
        return "当前使用 macOS 原生键盘"
    }
}
