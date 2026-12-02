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
                    detail: "关闭后使用标准 F 键",
                    isOn: $model.keyboardShortcutsEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "语音键按住说话",
                    detail: model.keyboardDictationHoldToTalk
                        ? nil
                        : "按一下开始听写，再按一下结束",
                    isOn: $model.keyboardDictationHoldToTalk
                )
                .disabled(!model.keyboardShortcutsEnabled)
                SettingsRows.captionNote("使用语音键前，请在系统设置中启用听写。")
            }

            SettingsCard("快捷键") {
                SettingsRows.captionNote("Fn 灯亮时，按住 Fn 使用快捷键。")
                SettingsRows.pickerRow(
                    "截图方式",
                    detail: "适用于键盘和手写笔",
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
            }
        }
    }

    private var keyboardModeDetail: String? {
        if model.keyboardShortcutsEnabled && !model.eventPostingGranted {
            return "需要辅助功能权限"
        }
        return nil
    }
}
