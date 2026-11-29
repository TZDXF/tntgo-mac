import SwiftUI
import TNTCore

struct TouchOriginPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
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
