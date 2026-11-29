import SwiftUI
import TNTCore

struct TrackpadPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("触控板") {
                SettingsRows.settingsToggle("启用触控板", isOn: $model.trackpadEnabled)
                Divider()
                SettingsRows.settingsToggle("轻点点击", isOn: $model.tapToClick)
                Divider()
                SettingsRows.settingsToggle("反转滚动方向", isOn: $model.reverseScroll)
            }

            SettingsCard("速度") {
                SettingsRows.speedRow("指针速度", value: $model.pointerSpeed, range: 0.2...2.5)
                Divider()
                SettingsRows.speedRow("滚动速度", value: $model.scrollSpeed, range: 0.2...3.0)
            }

            SettingsCard("触控板手势") {
                SettingsRows.gestureRow("双击按住后拖动", detail: "拖动物体或选择文本", systemImage: "hand.point.up.left")
                Divider()
                SettingsRows.gestureRow("双指滚动", detail: "支持惯性滚动", systemImage: "arrow.up.and.down")
                Divider()
                SettingsRows.settingsToggle(
                    "双指旋转",
                    detail: "旋转照片和预览内容（实验性）",
                    isOn: $model.trackpadRotationEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "滚动轴向锁定",
                    detail: "减少斜向滚动",
                    isOn: $model.trackpadAxisLockEnabled
                )
                Divider()
                SettingsRows.gestureRow("三指 / 四指轻扫", detail: "应用与桌面操作 / 切换桌面", systemImage: "hand.draw")
                Text("系统手势可能需要“自动化”权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
