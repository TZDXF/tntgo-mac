import SwiftUI
import TNTCore

struct TouchPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            SettingsCard("原生触屏") {
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.deviceIcon("hand.draw", connected: model.nativeTouchActive)
                    SettingsRows.settingsLabel("原生直接触控", detail: model.nativeTouchDetailText)
                    Spacer(minLength: 16)
                    StatusBadge(
                        model.nativeTouchStatusText,
                        color: model.nativeTouchActive ? .green : .secondary,
                        systemImage: model.nativeTouchActive ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                HStack {
                    Text("需要 macOS 27；首次使用需批准系统扩展。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if model.nativeTouchNeedsApproval {
                        Button("打开系统设置批准") {
                            model.openNativeTouchApprovalSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    } else if model.nativeTouchBusy {
                        ProgressView().controlSize(.small)
                    }
                    if !model.nativeTouchNeedsApproval {
                        Button(model.nativeTouchActive ? "停用" : "安装并启用") {
                            model.setNativeTouchEnabled(!model.nativeTouchActive)
                        }
                        .disabled(model.nativeTouchBusy || !model.nativeTouchCanRequest)
                    }
                }
            }

            if model.nativeTouchActive {
                SettingsCard("原生触屏手势") {
                    SettingsRows.settingsToggle(
                        "双指捏合与张开",
                        detail: "缩小或放大支持触控板缩放的内容。若应用已支持原生双指缩放，可关闭此项。",
                        isOn: $model.nativeTouchZoomEnabled
                    )
                    Divider()
                    SettingsRows.settingsToggle(
                        "四指捏合与张开",
                        detail: "捏合打开 App 库或启动台，张开显示桌面。",
                        isOn: $model.nativeTouchSystemPinchEnabled
                    )
                    if !model.eventPostingGranted {
                        Divider()
                        SettingsRows.captionNote("需要在系统设置的「辅助功能」中允许 TNT go 发送手势。")
                    }
                }
                .disabled(!model.gesturesEnabled || !model.touchEnabled)
            }

            SettingsCard("兼容模式") {
                SettingsRows.settingsToggle("启用触屏", isOn: $model.touchEnabled)
                Divider()
                SettingsRows.settingsToggle("启用手写笔", detail: "支持压感和倾角", isOn: $model.penEnabled)
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    SettingsRows.settingsLabel("目标显示器")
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
                    SettingsRows.settingsLabel("单指移动")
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
                SettingsRows.settingsToggle("反转滚动方向", isOn: $model.touchReverseScroll)
            }
            .disabled(model.nativeTouchActive)

            SettingsCard("触摸提示") {
                SettingsRows.settingsToggle(
                    "显示触摸提示",
                    detail: "触摸时在指尖位置显示圆点；兼容模式与原生直接触控都生效，适合演示与录屏",
                    isOn: $model.touchHintEnabled
                )
            }

            SettingsCard("触屏手势") {
                SettingsRows.gestureRow("单指轻点", detail: "点击或选择", systemImage: "hand.tap")
                Divider()
                SettingsRows.gestureRow("长按", detail: "显示右键菜单", systemImage: "hand.point.up.left")
                Divider()
                SettingsRows.gestureRow("双指移动或捏合", detail: "滚动页面或缩放内容", systemImage: "arrow.up.left.and.arrow.down.right")
                Divider()
                ForEach([InputTrigger.threeUp, .threeDown, .threeLeft, .threeRight, .fourLeft, .fourRight], id: \.self) { trigger in
                    InputBindingRow(model: model, trigger: trigger)
                }
            }
            .disabled(model.nativeTouchActive)
        }
    }
}
