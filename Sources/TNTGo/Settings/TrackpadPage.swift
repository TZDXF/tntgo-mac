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
                SettingsRows.settingsToggle(
                    "双指旋转",
                    isOn: $model.trackpadRotationEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "滚动轴向锁定",
                    detail: "减少斜向滚动",
                    isOn: $model.trackpadAxisLockEnabled
                )
                Divider()
                SettingsRows.settingsToggle(
                    "三指拖移",
                    detail: "开启后停用三指轻扫",
                    isOn: $model.trackpadThreeFingerDrag
                )
                Divider()
                SettingsRows.settingsToggle(
                    "双指轻扫切换桌面",
                    isOn: $model.trackpadTwoFingerSpaceSwitch
                )
                Divider()
                SettingsRows.settingsToggle(
                    "双指右缘滑入通知中心",
                    isOn: $model.trackpadEdgeSwipe
                )
                Divider()
                SettingsRows.settingsToggle(
                    "双指双击智能缩放",
                    isOn: $model.trackpadSmartZoom
                )
                Divider()
                SettingsRows.pickerRow(
                    "三指轻点动作",
                    options: InputCommand.options,
                    selection: $model.threeFingerTapAction
                )
                Divider()
                SettingsRows.pickerRow(
                    "四指轻点动作",
                    options: InputCommand.options,
                    selection: $model.fourFingerTapAction
                )
                Divider()
                ForEach(TrackpadBindingOption.options, id: \.gesture) { option in
                    InputBindingRow(model: model, option: option)
                        .disabled(model.trackpadThreeFingerDrag && option.gesture.contactCount == 3)
                }
                SettingsRows.captionNote("系统手势可能需要「自动化」权限。")
            }
        }
    }
}
