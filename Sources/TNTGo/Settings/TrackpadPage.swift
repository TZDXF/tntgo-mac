import SwiftUI
import TNTCore

struct TrackpadPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("触控板") {
                SettingsRows.settingsToggle("启用触控板", detail: "使用 TNT go 内置触控板控制指针", isOn: $model.trackpadEnabled)
                Divider()
                SettingsRows.settingsToggle("轻点点击", detail: "轻点触控板即可执行点按", isOn: $model.tapToClick)
                Divider()
                SettingsRows.settingsToggle("反转滚动方向", detail: "仅修改触控板的双指滚动方向", isOn: $model.reverseScroll)
            }

            SettingsCard("速度") {
                SettingsRows.speedRow("指针速度", value: $model.pointerSpeed, range: 0.2...2.5)
                Divider()
                SettingsRows.speedRow("滚动速度", value: $model.scrollSpeed, range: 0.2...3.0)
            }

            SettingsCard("触控板手势") {
                SettingsRows.gestureRow("双击按住后拖动", detail: "拖拽文件、选择文本或移动窗口", systemImage: "hand.point.up.left")
                Divider()
                SettingsRows.gestureRow("双指滚动", detail: "支持惯性滚动", systemImage: "arrow.up.and.down")
                Divider()
                SettingsRows.settingsToggle(
                    "双指旋转",
                    detail: "旋转照片与预览内容；所用合成字段尚未在本机验证，默认关闭",
                    isOn: $model.trackpadRotationEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "滚动轴向锁定",
                    detail: "明显单方向的滑动只生效该轴，减少斜向泄漏，默认关闭",
                    isOn: $model.trackpadAxisLockEnabled
                )
                Divider()
                SettingsRows.gestureRow("三指 / 四指轻扫", detail: "应用与桌面操作 / 切换桌面", systemImage: "hand.draw")
                Text("系统手势首次使用时，macOS 可能请求“自动化”权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
