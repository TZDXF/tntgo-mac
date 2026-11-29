import SwiftUI
import TNTCore

struct GeneralPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("应用") {
                SettingsRows.settingsToggle(
                    "登录时自动启动",
                    detail: "登录 Mac 后在后台自动连接 TNT go",
                    isOn: Binding(
                        get: { model.loginItemEnabled },
                        set: model.setLoginItem(enabled:)
                    )
                )
            }

            SettingsCard("输入与手势") {
                SettingsRows.settingsToggle(
                    "缩放与多指手势",
                    detail: "启用触屏和触控板的捏合缩放与三指轻扫操作",
                    isOn: $model.gesturesEnabled
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("重置输入状态", detail: "清除卡住的手势、拖动与按键状态")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetGestures()
                    }
                }
            }

            SettingsCard("悬浮触控原点") {
                SettingsRows.settingsToggle(
                    "虚拟触控板",
                    detail: "在屏幕右下角显示触控原点；开启后屏蔽其他普通触屏操作",
                    isOn: $model.virtualTrackpadVisible
                )
                Divider()
                SettingsRows.speedRow("触控原点速度", value: $model.virtualTrackpadSpeed, range: 0.2...3.0)
                Text("拖动移动指针，轻点单击；双击再次点住后移动，或原地长按后移动，可以划选内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("关于触屏支持") {
                Text("默认兼容模式将触屏操作转换为鼠标、滚轮和系统手势。macOS 27 的实验原生模式通过内嵌 DriverKit 扩展向支持的应用提供真正的直接触控。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
