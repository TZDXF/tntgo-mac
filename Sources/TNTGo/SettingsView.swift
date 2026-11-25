import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var selectedPage: SettingsPage? = .general
    @State private var showingMediaTest = false

    private var currentPage: SettingsPage {
        selectedPage ?? .general
    }

    private var deviceConnected: Bool {
        model.touchConnected || model.trackpadConnected
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "display")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("TNT go")
                            .font(.headline)
                        Text("设置")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.top, 22)
                .padding(.bottom, 14)

                List(SettingsPage.allCases, selection: $selectedPage) { page in
                    HStack {
                        Label(page.title, systemImage: page.icon)
                        Spacer()
                        if page == .permissions && permissionsNeeded {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                                .accessibilityLabel("有需要处理的权限")
                        }
                    }
                    .tag(page)
                }
                .listStyle(.sidebar)

                HStack(spacing: 9) {
                    Circle()
                        .fill(deviceConnected ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(deviceConnected ? "TNT go 已连接" : "TNT go 未连接")
                        .font(.caption.weight(.medium))
                    Spacer()
                    if model.batteryConnected {
                        Label(
                            model.batteryPercentage.map { "\($0)%" } ?? "读取中",
                            systemImage: batteryIcon
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("TNT go 电量")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .background(.quaternary.opacity(0.35))
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 210)
        } detail: {
            VStack(spacing: 0) {
                HStack(spacing: 13) {
                    Image(systemName: currentPage.icon)
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 42, height: 42)
                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(currentPage.title)
                            .font(.title2.weight(.semibold))
                        Text(currentPage.subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 22)

                Divider()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        pageContent

                        if let error = model.lastError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 660)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 760, idealWidth: 820, maxWidth: .infinity, minHeight: 560, idealHeight: 620, maxHeight: .infinity)
        .sheet(isPresented: $showingMediaTest) {
            model.media.stopCapture()
        } content: {
            MediaDeviceView(model: model.media)
        }
    }

    private var batteryIcon: String {
        guard let percentage = model.batteryPercentage else { return "battery.0" }
        switch percentage {
        case 0...25: return "battery.25"
        case 26...50: return "battery.50"
        case 51...75: return "battery.75"
        default: return "battery.100"
        }
    }

    private var permissionsNeeded: Bool {
        !model.eventPostingGranted || !model.inputMonitoringGranted
    }

    @ViewBuilder
    private var pageContent: some View {
        switch currentPage {
        case .general:
            generalPage
        case .touch:
            touchPage
        case .trackpad:
            trackpadPage
        case .devices:
            devicesPage
        case .permissions:
            permissionsPage
        }
    }

    private var generalPage: some View {
        Group {
            SettingsCard("悬浮虚拟面板") {
                settingsToggle(
                    "虚拟触控板",
                    detail: "在屏幕上显示可拖拽缩放的触控板，用触屏控制指针",
                    isOn: $model.virtualTrackpadVisible
                )
                Divider()
                settingsToggle(
                    "虚拟键盘",
                    detail: "在屏幕上显示字母、数字、符号三种布局，含 ⌘ ⌥ ⌃ 修饰键",
                    isOn: $model.virtualKeyboardVisible
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    settingsLabel("重置面板位置", detail: "把两个面板恢复为默认大小和位置")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetVirtualPanels()
                    }
                }
                Text("面板由 TNT go 触屏直接操作：顶部白条拖拽，左边、右边和下边拖动调整大小（左右两侧无视觉手柄但可缩放）；虚拟键盘只支持从底部等比缩放。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("自动弹出虚拟键盘") {
                settingsToggle(
                    "聚焦输入框时自动显示",
                    detail: "前台 App 的文本输入框获得焦点时自动弹出虚拟键盘，并放在输入框下方（下方放不下则放上方）。默认关闭。",
                    isOn: $model.autoKeyboardEnabled
                )
                Divider()
                settingsToggle(
                    "失焦后自动隐藏",
                    detail: "仅在键盘是自动弹出的情况下生效；手动打开的键盘不会被自动隐藏",
                    isOn: $model.autoKeyboardHideOnFocusLoss
                )
                Divider()
                settingsToggle(
                    "忽略外接键盘检查",
                    detail: "接收器还在、实体键盘已关机时，系统仍会认为有键盘。打开后自动弹出不再被该检查拦住（内置键盘本来就不计入）",
                    isOn: $model.autoKeyboardIgnoresExternalKeyboards
                )
                if let status = model.autoKeyboardStatus {
                    Divider()
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                Text("检测焦点只读控件的角色与位置，不读取输入内容。需要辅助功能权限；检测到外接实体键盘时默认不自动弹出，可在上面打开「忽略外接键盘检查」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("应用") {
                settingsToggle(
                    "登录时自动启动",
                    detail: "登录 Mac 后在后台自动连接 TNT go",
                    isOn: Binding(
                        get: { model.loginItemEnabled },
                        set: model.setLoginItem(enabled:)
                    )
                )
                Divider()
                settingsToggle(
                    "缩放与多指手势",
                    detail: "启用捏合缩放和三指轻扫操作",
                    isOn: $model.gesturesEnabled
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    settingsLabel("重置输入状态", detail: "清除卡住的手势、拖动与按键状态")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetGestures()
                    }
                }
            }

            SettingsCard("关于触屏支持") {
                Text("macOS 没有公开的外部多点触屏事件 API。TNT go 会将触屏操作转换为鼠标、滚轮和系统手势事件；应用内原生 UIKit 触摸不属于可支持范围。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var touchPage: some View {
        Group {
            SettingsCard("触屏") {
                settingsToggle("启用触屏", detail: "将触摸操作转换为 Mac 输入事件", isOn: $model.touchEnabled)
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    settingsLabel("目标显示器", detail: "选择接收触屏操作的显示器")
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
                    settingsLabel("单指移动", detail: "设置在页面上滑动时的默认行为")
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
                settingsToggle("反转滚动方向", detail: "仅修改触屏的双指滚动方向", isOn: $model.touchReverseScroll)
            }

            SettingsCard("触屏手势") {
                gestureRow("单指轻点", detail: "点击或选择", systemImage: "hand.tap")
                Divider()
                gestureRow("长按", detail: "显示右键菜单", systemImage: "hand.point.up.left")
                Divider()
                gestureRow("双指移动或捏合", detail: "滚动页面或缩放内容", systemImage: "arrow.up.left.and.arrow.down.right")
                Divider()
                gestureRow("三指 / 四指轻扫", detail: "窗口操作 / 切换桌面", systemImage: "hand.draw")
            }
        }
    }

    private var trackpadPage: some View {
        Group {
            SettingsCard("触控板") {
                settingsToggle("启用触控板", detail: "使用 TNT go 内置触控板控制指针", isOn: $model.trackpadEnabled)
                Divider()
                settingsToggle("轻点点击", detail: "轻点触控板即可执行点按", isOn: $model.tapToClick)
                Divider()
                settingsToggle("反转滚动方向", detail: "仅修改触控板的双指滚动方向", isOn: $model.reverseScroll)
            }

            SettingsCard("速度") {
                speedRow("指针速度", value: $model.pointerSpeed, range: 0.2...2.5)
                Divider()
                speedRow("滚动速度", value: $model.scrollSpeed, range: 0.2...3.0)
            }

            SettingsCard("触控板手势") {
                gestureRow("双指滚动", detail: "支持惯性滚动", systemImage: "arrow.up.and.down")
                Divider()
                gestureRow("三指 / 四指轻扫", detail: "应用与桌面操作 / 切换桌面", systemImage: "hand.draw")
                Text("系统手势首次使用时，macOS 可能请求“自动化”权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var devicesPage: some View {
        Group {
            SettingsCard("Smartisan TNT go") {
                deviceStatusRow(
                    "触屏",
                    detail: model.touchConnected ? "TNT go 多点触屏" : "未检测到触屏",
                    icon: "hand.draw",
                    connected: model.touchConnected,
                    active: model.touchActive
                )
                Divider()
                deviceStatusRow(
                    "触控板",
                    detail: model.trackpadConnected ? "TNT go 内置触控板" : "未检测到触控板",
                    icon: "computermouse",
                    connected: model.trackpadConnected,
                    active: model.trackpadActive
                )
            }

            SettingsCard("摄像头与麦克风") {
                mediaStatusRow("摄像头", name: model.media.cameraName, connected: model.media.cameraConnected, icon: "camera")
                Divider()
                mediaStatusRow("麦克风", name: model.media.microphoneName, connected: model.media.microphoneConnected, icon: "mic")
                Text("由 macOS 原生 UVC / USB 音频驱动支持，可直接在 FaceTime 和会议软件中选择。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                HStack {
                    Spacer()
                    Button("测试摄像头与麦克风", systemImage: "camera.metering.center.weighted") {
                        showingMediaTest = true
                    }
                }
            }
        }
    }

    private var permissionsPage: some View {
        Group {
            SettingsCard("系统权限") {
                permissionRow(
                    title: "辅助功能",
                    detail: "发送点击、拖动、滚动和手势事件",
                    icon: "accessibility",
                    granted: model.eventPostingGranted,
                    action: model.requestEventPosting
                )
                Divider()
                permissionRow(
                    title: "输入监控",
                    detail: "读取与键盘共用接口的触控板报告",
                    icon: "eye",
                    granted: model.inputMonitoringGranted,
                    action: model.requestInputMonitoring
                )
            }

            HStack(spacing: 12) {
                Label("修改权限后，可刷新设备与授权状态。", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("刷新状态", systemImage: "arrow.clockwise") { model.refresh() }
            }
        }
    }

    private func settingsLabel(_ title: String, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.body)
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func settingsToggle(_ title: String, detail: String? = nil, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 16) {
            settingsLabel(title, detail: detail)
            Spacer(minLength: 16)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(title)
        }
    }

    private func speedRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                Spacer()
                HStack(spacing: 2) {
                    Text(value.wrappedValue, format: .number.precision(.fractionLength(1)))
                        .monospacedDigit()
                    Text("×")
                }
                .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
                .labelsHidden()
        }
    }

    private func gestureRow(_ title: String, detail: String, systemImage: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
            Text(title)
                .font(.callout)
            Spacer()
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func deviceStatusRow(_ title: String, detail: String, icon: String, connected: Bool, active: Bool) -> some View {
        HStack(spacing: 12) {
            deviceIcon(icon, connected: connected)
            settingsLabel(title, detail: detail)
            Spacer()
            StatusBadge(
                active ? "运行中" : (connected ? "等待权限" : "未连接"),
                color: active ? .green : .secondary,
                systemImage: active ? "checkmark.circle.fill" : "circle"
            )
        }
    }

    private func mediaStatusRow(_ title: String, name: String, connected: Bool, icon: String) -> some View {
        HStack(spacing: 12) {
            deviceIcon(icon, connected: connected)
            settingsLabel(title, detail: name)
            Spacer()
            StatusBadge(
                connected ? "已连接" : "未连接",
                color: connected ? .green : .secondary,
                systemImage: connected ? "checkmark.circle.fill" : "circle"
            )
        }
    }

    private func deviceIcon(_ icon: String, connected: Bool) -> some View {
        Image(systemName: icon)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(connected ? Color.accentColor : Color.secondary)
            .frame(width: 34, height: 34)
            .background(
                (connected ? Color.accentColor : Color.secondary).opacity(0.1),
                in: RoundedRectangle(cornerRadius: 8)
            )
    }

    private func permissionRow(title: String, detail: String, icon: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            deviceIcon(icon, connected: granted)
            settingsLabel(title, detail: detail)
            Spacer()
            if granted {
                StatusBadge("已授权", color: .green, systemImage: "checkmark.circle.fill")
            } else {
                Button("打开设置", action: action)
            }
        }
    }
}

private enum SettingsPage: String, CaseIterable, Identifiable {
    case general
    case touch
    case trackpad
    case devices
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "通用"
        case .touch: "触屏"
        case .trackpad: "触控板"
        case .devices: "设备"
        case .permissions: "权限"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "管理应用行为和全局手势"
        case .touch: "配置显示器、单指操作与滚动"
        case .trackpad: "调整点击方式、速度与滚动"
        case .devices: "查看输入与音视频设备连接状态"
        case .permissions: "管理 Mac 输入控制所需的授权"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .touch: "hand.draw"
        case .trackpad: "computermouse"
        case .devices: "display"
        case .permissions: "lock.shield"
        }
    }
}

private struct SettingsCard<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .padding(.bottom, 2)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5)
        }
    }
}

private struct StatusBadge: View {
    let title: String
    let color: Color
    let systemImage: String

    init(_ title: String, color: Color, systemImage: String) {
        self.title = title
        self.color = color
        self.systemImage = systemImage
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.1), in: Capsule())
    }
}
