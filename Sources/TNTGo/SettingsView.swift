import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var showingMediaTest = false

    var body: some View {
        Form {
            Section("设备") {
                LabeledContent("设备") {
                    Text(model.touchConnected || model.trackpadConnected ? "Smartisan TNT go" : "未连接")
                }
                statusRow("触屏", connected: model.touchConnected, active: model.touchActive)
                statusRow("触控板", connected: model.trackpadConnected, active: model.trackpadActive)
            }

            Section("摄像头与麦克风") {
                mediaStatusRow("摄像头", name: model.media.cameraName, connected: model.media.cameraConnected)
                mediaStatusRow("麦克风", name: model.media.microphoneName, connected: model.media.microphoneConnected)
                Text("由 macOS 原生 UVC / USB 音频驱动支持，可直接在 FaceTime 和会议软件中选择。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("测试摄像头与麦克风", systemImage: "camera.metering.center.weighted") {
                    showingMediaTest = true
                }
            }

            Section("功能") {
                Toggle("启用触屏", isOn: $model.touchEnabled)
                Toggle("启用触控板", isOn: $model.trackpadEnabled)
                Toggle("轻点点击", isOn: $model.tapToClick)
                Toggle("缩放与三指轻扫手势", isOn: $model.gesturesEnabled)
            }

            Section("权限") {
                permissionRow(
                    title: "辅助功能",
                    detail: "发送点击、拖动、滚动和手势事件",
                    granted: model.eventPostingGranted,
                    action: model.requestEventPosting
                )
                permissionRow(
                    title: "输入监控",
                    detail: "读取与键盘共用接口的触控板报告",
                    granted: model.inputMonitoringGranted,
                    action: model.requestInputMonitoring
                )
                Button("刷新状态", systemImage: "arrow.clockwise") { model.refresh() }
            }

            Section("触屏") {
                Picker("目标显示器", selection: $model.selectedDisplayID) {
                    Text("自动选择").tag(CGDirectDisplayID(0))
                    ForEach(model.displays) { display in
                        Text(display.description).tag(display.id)
                    }
                }
                Picker("单指移动", selection: $model.touchDragMode) {
                    Text("智能识别拖拽或平移").tag(0)
                    Text("始终平移页面").tag(1)
                    Text("始终拖动物体").tag(2)
                }
                Text("轻点选择，按住显示右键菜单；双指滚动/捏合，三指窗口操作，四指切换桌面。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("触屏反转滚动方向", isOn: $model.touchReverseScroll)
            }

            Section("触控板") {
                LabeledContent("指针速度") {
                    Slider(value: $model.pointerSpeed, in: 0.2...2.5)
                    Text(model.pointerSpeed, format: .number.precision(.fractionLength(1)))
                        .monospacedDigit()
                        .frame(width: 28)
                }
                LabeledContent("滚动速度") {
                    Slider(value: $model.scrollSpeed, in: 0.2...3.0)
                    Text(model.scrollSpeed, format: .number.precision(.fractionLength(1)))
                        .monospacedDigit()
                        .frame(width: 28)
                }
                Toggle("触控板反转滚动方向", isOn: $model.reverseScroll)
                Text("双指滚动带惯性；三指操作应用/桌面，四指切换桌面。系统手势首次使用可能请求“自动化”权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("其他") {
                Toggle("登录时自动启动", isOn: Binding(
                    get: { model.loginItemEnabled },
                    set: model.setLoginItem(enabled:)
                ))
                Button("重置手势与按键状态", systemImage: "arrow.uturn.backward") {
                    model.resetGestures()
                }
                if let error = model.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }

            Text("macOS 没有公开的外部多点触屏事件 API。本应用将触屏转换为鼠标/滚轮事件；应用内原生 UIKit 触摸不属于可支持范围。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 580, height: 740)
        .sheet(isPresented: $showingMediaTest) {
            model.media.stopCapture()
        } content: {
            MediaDeviceView(model: model.media)
        }
    }

    private func mediaStatusRow(_ title: String, name: String, connected: Bool) -> some View {
        LabeledContent(title) {
            HStack {
                Text(name).foregroundStyle(.secondary)
                Label(connected ? "已连接" : "未连接", systemImage: connected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(connected ? .green : .secondary)
            }
        }
    }

    private func statusRow(_ title: String, connected: Bool, active: Bool) -> some View {
        LabeledContent(title) {
            Label(active ? "运行中" : (connected ? "等待权限" : "未连接"), systemImage: active ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(active ? .green : .secondary)
        }
    }

    private func permissionRow(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                if granted {
                    Label("已授权", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Button("打开设置", action: action)
                }
            } label: {
                Label(title, systemImage: granted ? "lock.open.fill" : "lock.fill")
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
