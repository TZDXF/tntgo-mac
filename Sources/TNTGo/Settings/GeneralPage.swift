import SwiftUI
import TNTCore

struct GeneralPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("应用") {
                SettingsRows.settingsToggle(
                    "登录时自动启动",
                    isOn: Binding(
                        get: { model.loginItemEnabled },
                        set: model.setLoginItem(enabled:)
                    )
                )
            }

            SettingsCard("输入与手势") {
                SettingsRows.settingsToggle(
                    "缩放与多指手势",
                    detail: "捏合缩放与三指轻扫",
                    isOn: $model.gesturesEnabled
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("重置输入状态", detail: "清除卡住的手势和按键")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetGestures()
                    }
                }
            }

            SettingsCard("悬浮触控原点") {
                SettingsRows.settingsToggle(
                    "虚拟触控板",
                    detail: "显示悬浮触控板",
                    isOn: $model.virtualTrackpadVisible
                )
                Divider()
                SettingsRows.speedRow("指针速度", value: $model.virtualTrackpadSpeed, range: 0.2...3.0)
                Text("拖动移动，轻点点击；双击按住或长按可拖动。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

        }
    }
}
