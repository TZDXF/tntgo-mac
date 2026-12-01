import SwiftUI
import TNTCore

struct TrackpadPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Group {
            TrackpadContactPreview(
                status: model.trackpadContactPreview,
                enabled: model.trackpadEnabled,
                isDebugging: Binding(
                    get: { model.trackpadDebugging },
                    set: { model.setTrackpadDebugging($0) }
                )
            )
            .onDisappear { model.setTrackpadDebugging(false) }
            .onChange(of: appearsActive) { _, active in
                if !active { model.setTrackpadDebugging(false) }
            }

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
                SettingsRows.settingsToggle(
                    "三指拖移",
                    detail: "按住三指移动即可拖拽；开启后三指轻扫让位，与 macOS 一致",
                    isOn: $model.trackpadThreeFingerDrag
                )
                Divider()
                SettingsRows.settingsToggle(
                    "双指横滑切换空间",
                    detail: "快速横向轻扫切换桌面或全屏应用；慢速移动仍为横向滚动",
                    isOn: $model.trackpadTwoFingerSpaceSwitch
                )
                Divider()
                SettingsRows.settingsToggle(
                    "双指右缘滑入通知中心",
                    detail: "从触控板右缘双指向左轻扫打开通知中心",
                    isOn: $model.trackpadEdgeSwipe
                )
                Divider()
                SettingsRows.settingsToggle(
                    "双指双击智能缩放",
                    detail: "缩放网页与文稿；合成字段尚未在本机验证，默认关闭",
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
                Text("系统手势可能需要“自动化”权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsCard("默认手势对照（MacBook）") {
                SettingsRows.gestureRow("单指轻点 / 双击 / 三击", detail: "左键单击 / 双击 / 三击", systemImage: "hand.tap")
                Divider()
                SettingsRows.gestureRow("双指轻点 / 右下角按压", detail: "右键", systemImage: "hand.point.up.left")
                Divider()
                SettingsRows.gestureRow("双指滚动 / 捏合", detail: "惯性滚动 / 缩放", systemImage: "arrow.up.and.down")
                Divider()
                SettingsRows.gestureRow("双指横滑 / 右缘滑入", detail: "切换空间 / 通知中心", systemImage: "arrow.left.right")
                Divider()
                SettingsRows.gestureRow("三指上滑 / 下滑 / 横滑", detail: "调度中心 / App Exposé / 切换空间", systemImage: "hand.draw")
                Divider()
                SettingsRows.gestureRow("四指上滑 / 横滑", detail: "调度中心 / 切换空间", systemImage: "hand.draw")
                Divider()
                SettingsRows.gestureRow("四指捏合 / 张开", detail: "启动台 / 显示桌面", systemImage: "arrow.inward")
                SettingsRows.captionNote("手势默认按 MacBook 对齐，上方开关可逐项调整。与 MacBook 的差异：三指轻点默认无动作（macOS 的「查找/数据检测器」没有公开触发方式）；Force Click 与触觉反馈依赖硬件，无法提供；双指旋转的合成字段在本机无效；智能缩放与网页翻页待真机验证（探针 --gesture-fields）；指针加速与滚动惯性为近似曲线。")
            }
        }
    }
}
