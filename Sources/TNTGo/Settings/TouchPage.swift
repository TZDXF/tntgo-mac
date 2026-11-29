import SwiftUI
import TNTCore

struct TouchPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("原生触屏 · 实验") {
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.deviceIcon("hand.draw", connected: model.nativeTouchActive)
                    SettingsRows.settingsLabel("DriverKit 直接触控", detail: model.nativeTouchDetailText)
                    Spacer(minLength: 16)
                    StatusBadge(
                        model.nativeTouchStatusText,
                        color: model.nativeTouchActive ? .green : .secondary,
                        systemImage: model.nativeTouchActive ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                HStack {
                    Text("需要 macOS 27。本地开发版本需要关闭 SIP 并开启系统扩展开发模式；显示关联使用尚未公开的 displayUUID。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.nativeTouchBusy {
                        ProgressView().controlSize(.small)
                    }
                    Button(model.nativeTouchActive ? "停用原生触屏" : "安装并启用") {
                        model.setNativeTouchEnabled(!model.nativeTouchActive)
                    }
                    .disabled(model.nativeTouchBusy || !model.nativeTouchCanRequest)
                }
            }

            SettingsCard("兼容模式触屏") {
                SettingsRows.settingsToggle("启用触屏", detail: "将手指触摸操作转换为 Mac 输入事件", isOn: $model.touchEnabled)
                Divider()
                SettingsRows.settingsToggle("启用手写笔", detail: "将笔尖坐标、4096 级压力和倾角转换为 Tablet 输入事件", isOn: $model.penEnabled)
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("目标显示器", detail: "选择接收触屏操作的显示器")
                    Spacer(minLength: 16)
                    Picker("目标显示器", selection: $model.selectedDisplayID) {
                        Text("自动选择").tag(CGDirectDisplayID(0))
                        ForEach(model.displays) { display in
                            Text(display.description).tag(display.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 220, alignment: .trailing)
                }
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("单指移动", detail: "设置在页面上滑动时的默认行为")
                    Spacer(minLength: 16)
                    Picker("单指移动", selection: $model.touchDragMode) {
                        Text("智能识别拖拽或平移").tag(0)
                        Text("始终平移页面").tag(1)
                        Text("始终拖动物体").tag(2)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 220, alignment: .trailing)
                }
                Divider()
                SettingsRows.settingsToggle("反转滚动方向", detail: "仅修改触屏的双指滚动方向", isOn: $model.touchReverseScroll)
            }
            .disabled(model.nativeTouchActive)

            SettingsCard("触屏手势") {
                SettingsRows.gestureRow("单指轻点", detail: "点击或选择", systemImage: "hand.tap")
                Divider()
                SettingsRows.gestureRow("长按", detail: "显示右键菜单", systemImage: "hand.point.up.left")
                Divider()
                SettingsRows.gestureRow("双指移动或捏合", detail: "滚动页面或缩放内容", systemImage: "arrow.up.left.and.arrow.down.right")
                Divider()
                SettingsRows.gestureRow("三指 / 四指轻扫", detail: "窗口操作 / 切换桌面", systemImage: "hand.draw")
            }
            .disabled(model.nativeTouchActive)
        }
    }
}
