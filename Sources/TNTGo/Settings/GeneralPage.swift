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
        }
    }
}
