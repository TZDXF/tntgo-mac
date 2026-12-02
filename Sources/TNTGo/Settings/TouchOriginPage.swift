import SwiftUI
import TNTCore

struct TouchOriginPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("悬浮触控原点") {
                SettingsRows.settingsToggle(
                    "虚拟触控板",
                    detail: model.touchPanelsAvailable ? nil : "需要已连接的原生触屏",
                    isOn: $model.virtualTrackpadVisible
                )
                .disabled(!model.touchPanelsAvailable)
                Divider()
                SettingsRows.speedRow("指针速度", value: $model.virtualTrackpadSpeed, range: 0.2...3.0)
                Text("拖动移动指针，轻点点击，长按后移动可划选。原地按住 5 秒，圆环变成橙色虚线后可拖动触控原点，抬手保存位置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
        }
    }
}
