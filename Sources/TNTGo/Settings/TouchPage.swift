import SwiftUI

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
                        Button(model.nativeTouchActionTitle) {
                            model.toggleNativeTouchDriver()
                        }
                        .disabled(model.nativeTouchBusy || !model.nativeTouchCanRequest)
                    }
                }
            }

            if model.nativeTouchActive {
                SettingsCard("原生触屏手势") {
                    Link("打开系统设置中的「触控显示屏」",
                         destination: URL(string: "settings-navigation://com.apple.Settings.Touch")!)
                }
            }

            SettingsCard("手写笔") {
                SettingsRows.settingsToggle("启用手写笔", detail: "支持压感和倾角", isOn: $model.penEnabled)
            }

            SettingsCard("触摸提示") {
                SettingsRows.settingsToggle(
                    "显示触摸提示",
                    detail: "触摸时在指尖显示圆点",
                    isOn: $model.touchHintEnabled
                )
            }
        }
    }
}
