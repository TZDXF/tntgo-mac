import SwiftUI
import TNTCore

struct TouchOriginPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("悬浮触控原点") {
                SettingsRows.settingsToggle(
                    "显示触控原点",
                    detail: model.touchPanelsAvailable ? nil : "需要已连接的原生触屏",
                    isOn: $model.virtualTrackpadVisible
                )
                .disabled(!model.touchPanelsAvailable)
                Divider()
                SettingsRows.speedRow("指针速度", value: $model.virtualTrackpadSpeed, range: 0.2...3.0)
                SettingsRows.captionNote("轻点点击，拖动移动指针。按住 5 秒后可拖动圆环。")
            }
        }
    }
}
