import SwiftUI

struct GeneralPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsCard("应用") {
            SettingsRows.settingsToggle(
                "登录时自动启动",
                isOn: Binding(
                    get: { model.loginItemEnabled },
                    set: model.setLoginItem(enabled:)
                )
            )
        }
    }
}
