import SwiftUI
import TNTCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var selectedPage: SettingsPage? = .general
    @State private var showingMediaTest = false
    @State private var showingUninstallConfirmation = false
    @State private var pencilPIN = ""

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
        .alert("卸载 TNT go 软件音量驱动？", isPresented: $showingUninstallConfirmation) {
            Button("取消", role: .cancel) {}
            Button("卸载", role: .destructive) { uninstallSoftwareVolumeDriver() }
        } message: {
            Text("卸载前会先把系统默认输出切回 TNT go USB 扬声器（未连接时切回内置扬声器），然后请求管理员授权删除驱动并重启 coreaudiod。卸载后“TNT Go”会从系统声音设置里消失。")
        }
    }

    private var batteryIcon: String {
        model.batterySymbolName
    }

    private var permissionsNeeded: Bool {
        !model.eventPostingGranted || !model.inputMonitoringGranted
    }

    @ViewBuilder
    private var pageContent: some View {
        switch currentPage {
        case .general:
            generalPage
        case .keyboard:
            keyboardPage
        case .touch:
            touchPage
        case .trackpad:
            trackpadPage
        case .pencil:
            pencilPage
        case .devices:
            devicesPage
        case .permissions:
            permissionsPage
        }
    }

    private var generalPage: some View {
        Group {
            SettingsCard("应用") {
                settingsToggle(
                    "登录时自动启动",
                    detail: "登录 Mac 后在后台自动连接 TNT go",
                    isOn: Binding(
                        get: { model.loginItemEnabled },
                        set: model.setLoginItem(enabled:)
                    )
                )
            }

            SettingsCard("输入与手势") {
                settingsToggle(
                    "缩放与多指手势",
                    detail: "启用触屏和触控板的捏合缩放与三指轻扫操作",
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

            SettingsCard("悬浮触控原点") {
                settingsToggle(
                    "虚拟触控板",
                    detail: "在屏幕右下角显示触控原点；开启后屏蔽其他普通触屏操作",
                    isOn: $model.virtualTrackpadVisible
                )
                Divider()
                speedRow("触控原点速度", value: $model.virtualTrackpadSpeed, range: 0.2...3.0)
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

    private var keyboardPage: some View {
        Group {
            SettingsCard("TNT go 实体键盘") {
                HStack(alignment: .center, spacing: 12) {
                    deviceIcon("keyboard", connected: model.keyboardShortcutsActive)
                    settingsLabel(
                        "键盘接入模式",
                        detail: keyboardModeDetail
                    )
                    Spacer(minLength: 12)
                    StatusBadge(
                        model.keyboardShortcutsActive
                            ? model.keyboardShortcutsExclusive ? "快捷键已启用" : "兼容模式"
                            : "原生模式",
                        color: model.keyboardShortcutsActive ? .green : .secondary,
                        systemImage: model.keyboardShortcutsActive ? "checkmark.circle.fill" : "keyboard"
                    )
                }
                Divider()
                settingsToggle(
                    "启用 Fn 快捷键",
                    detail: "将键帽上的返回、Spotlight、应用切换、音量和截图图标转换为 Mac 操作",
                    isOn: $model.keyboardShortcutsEnabled
                )
                Divider()
                settingsToggle(
                    "语音键按住说话",
                    detail: model.keyboardDictationHoldToTalk
                        ? "按住语音键开始听写，松手结束"
                        : "按一下语音键开始听写，再按一下结束",
                    isOn: $model.keyboardDictationHoldToTalk
                )
                .disabled(!model.keyboardShortcutsEnabled)
                Text("键盘不会上报 Fn 的按住状态。启用快捷键后，功能键优先执行键帽图标；需要标准 F 键时请关闭此功能。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("快捷键") {
                Text("Fn 灯灭时直接按功能键；灯亮时按住 Fn 组合使用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                    shortcutRow("Esc", action: "返回", detail: "灯亮时单击为标准 Esc")
                    shortcutRow("F1", action: "Spotlight", detail: "打开系统搜索")
                    shortcutRow("F2", action: "切换应用", detail: "打开应用切换器")
                    shortcutRow("F7 – F9", action: "声音", detail: "灯亮单按为标准 F 键，Fn 组合调节音量")
                    shortcutRow("F10 – F11", action: "原生按键", detail: "灯灭可调亮度；灯亮为标准 F 键")
                    shortcutRow("F12", action: "区域截图", detail: "灯灭时打开 macOS 截图工具；灯亮为标准 F12")
                }
                Text("F3–F6 不绑定动作。使用语音键前，请先在 macOS 系统设置中启用听写。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("虚拟键盘") {
                settingsToggle(
                    "显示虚拟键盘",
                    detail: "在屏幕上显示字母、数字、符号三种布局，含 ⌘ ⌥ ⌃ 修饰键",
                    isOn: $model.virtualKeyboardVisible
                )
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    settingsLabel("重置悬浮面板", detail: "把虚拟键盘和触控原点恢复为默认大小和位置")
                    Spacer()
                    Button("重置", systemImage: "arrow.uturn.backward") {
                        model.resetVirtualPanels()
                    }
                }
                Text("拖动键盘顶部的白条移动位置，拖动底部边缘等比缩放。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }

            SettingsCard("自动显示虚拟键盘") {
                settingsToggle(
                    "聚焦输入框时自动显示",
                    detail: "文本输入框获得焦点时自动弹出，并优先放在输入框下方",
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
                    detail: "实体键盘关机但接收器仍连接时，也允许自动显示虚拟键盘",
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
                Text("仅检测控件的角色与位置，不读取输入内容。此功能需要辅助功能权限，检测到外接实体键盘时默认不会自动显示。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
        }
    }

    private var keyboardModeDetail: String {
        if model.keyboardShortcutsActive {
            return model.keyboardShortcutsExclusive
                ? "已独占接管 TNT go 键盘，普通输入、组合键与长按重复保持可用"
                : "普通输入和音量由 macOS 处理，其余 Fn 动作由 TNT go 转换"
        }
        if !model.keyboardShortcutsEnabled {
            return "快捷键已关闭，键盘由 macOS 原生驱动处理"
        }
        if !model.eventPostingGranted {
            return "需要辅助功能权限，授权后自动启用 Fn 快捷键"
        }
        return "系统未允许独占键盘，当前保留 macOS 原生键盘"
    }

    private var touchPage: some View {
        Group {
            SettingsCard("原生触屏 · 实验") {
                HStack(alignment: .center, spacing: 16) {
                    deviceIcon("hand.draw", connected: model.nativeTouchActive)
                    settingsLabel("DriverKit 直接触控", detail: model.nativeTouchDetailText)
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
                settingsToggle("启用触屏", detail: "将手指触摸操作转换为 Mac 输入事件", isOn: $model.touchEnabled)
                Divider()
                settingsToggle("启用手写笔", detail: "将笔尖坐标、4096 级压力和倾角转换为 Tablet 输入事件", isOn: $model.penEnabled)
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
            .disabled(model.nativeTouchActive)

            SettingsCard("触屏手势") {
                gestureRow("单指轻点", detail: "点击或选择", systemImage: "hand.tap")
                Divider()
                gestureRow("长按", detail: "显示右键菜单", systemImage: "hand.point.up.left")
                Divider()
                gestureRow("双指移动或捏合", detail: "滚动页面或缩放内容", systemImage: "arrow.up.left.and.arrow.down.right")
                Divider()
                gestureRow("三指 / 四指轻扫", detail: "窗口操作 / 切换桌面", systemImage: "hand.draw")
            }
            .disabled(model.nativeTouchActive)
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
                gestureRow("双击按住后拖动", detail: "拖拽文件、选择文本或移动窗口", systemImage: "hand.point.up.left")
                Divider()
                gestureRow("双指滚动", detail: "支持惯性滚动", systemImage: "arrow.up.and.down")
                Divider()
                gestureRow("三指 / 四指轻扫", detail: "应用与桌面操作 / 切换桌面", systemImage: "hand.draw")
                Text("系统手势首次使用时，macOS 可能请求“自动化”权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var pencilPage: some View {
        Group {
            SettingsCard("Smartisan Pencil") {
                HStack(spacing: 12) {
                    deviceIcon("pencil.tip", connected: model.pencil.isConnected)
                    settingsLabel("蓝牙手写笔",
                                  detail: model.pencil.isConnected
                                      ? (model.pencil.connectedName ?? "Smartisan Pencil")
                                      : model.pencil.statusText)
                    Spacer(minLength: 12)
                    StatusBadge(
                        pencilBadgeTitle,
                        color: model.pencil.isConnected ? .green : (model.pencil.isScanning || model.pencil.isConnecting ? .orange : .secondary),
                        systemImage: model.pencil.isConnected
                            ? "checkmark.circle.fill"
                            : (model.pencil.isScanning || model.pencil.isConnecting ? "circle.dotted" : "circle")
                    )
                }
                Divider()
                HStack(spacing: 10) {
                    Button(model.pencil.isScanning ? "正在搜索…" : "搜索 Smartisan Pencil",
                           systemImage: "antenna.radiowaves.left.and.right") {
                        model.pencil.scan()
                    }
                    .disabled(model.pencil.isScanning)
                    if model.pencil.isConnected {
                        Button("断开", systemImage: "xmark.circle") {
                            model.pencil.disconnect()
                        }
                    }
                    Spacer()
                    if model.pencil.isScanning {
                        ProgressView().controlSize(.small)
                    }
                }
                Text("不依赖系统“蓝牙”设备列表，应用会同时扫描蓝牙 LE 与经典蓝牙。请先唤醒笔、让它进入配对状态，并在手机或 Windows 上断开其连接。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.pencil.pairingNeedsConfirmation {
                SettingsCard("配对确认") {
                    Text("笔端显示的配对数字：\(model.pencil.pairingNumericValue ?? 0)")
                        .font(.headline.monospacedDigit())
                    Text("请核对笔端提示。若数字一致，点击“确认配对”。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Button("拒绝", role: .cancel) { model.pencil.confirmPairing(false) }
                        Button("确认配对") { model.pencil.confirmPairing(true) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }

            if model.pencil.pairingNeedsPIN {
                SettingsCard("配对 PIN") {
                    HStack {
                        SecureField("蓝牙配对 PIN", text: $pencilPIN)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                        Button("提交") {
                            model.pencil.replyPIN(pencilPIN)
                            pencilPIN = ""
                        }
                        .disabled(pencilPIN.isEmpty)
                    }
                    Text("通常由笔端或说明书提供；没有要求时不会出现此项。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if !model.pencil.candidates.isEmpty {
                SettingsCard("发现的设备") {
                    ForEach(Array(model.pencil.candidates.enumerated()), id: \.element.id) { index, candidate in
                        HStack(spacing: 12) {
                            Image(systemName: "pencil.tip")
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.name)
                                    .font(.callout.weight(.medium))
                                Text("\(candidate.transport.rawValue) · \(candidate.detail)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("连接") {
                                model.pencil.connect(candidate)
                            }
                            .disabled(model.pencil.isConnecting || model.pencil.isConnected)
                        }
                        if index < model.pencil.candidates.count - 1 { Divider() }
                    }
                }
            }

            SettingsCard("手写笔输入") {
                HStack {
                    deviceIcon("pencil.tip", connected: model.penInRange)
                    settingsLabel(
                        model.penActive
                            ? (model.penBarrelClickSent ? "笔身按钮右键" : "正在书写")
                            : (model.penInRange ? "笔已靠近屏幕" : "等待笔输入"),
                        detail: model.penEnabled ? "Report 45 · 2160×1440 数字化仪" : "已在触屏页停用手写笔"
                    )
                    Spacer()
                    StatusBadge(
                        model.penActive ? (model.penBarrelClickSent ? "右键" : "落笔") : (model.penInRange ? "悬停" : "待机"),
                        color: model.penActive ? (model.penBarrelClickSent ? .orange : .green) : (model.penInRange ? .orange : .secondary),
                        systemImage: model.penActive ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                HStack {
                    settingsLabel("笔尖压力", detail: "12 位原始压力，0–4095")
                    Spacer()
                    Text("\(model.penPressure) / 4095")
                        .monospacedDigit()
                }
                Divider()
                HStack {
                    settingsLabel("倾角 X / Y", detail: "8 位有符号倾角，单位度")
                    Spacer()
                    Text("\(model.penTiltX)° / \(model.penTiltY)°")
                        .monospacedDigit()
                }
                Divider()
                HStack {
                    settingsLabel(
                        "笔键事件",
                        detail: model.pencil.lastButtonGesture.map { "最近：\(pencilGestureTitle($0))" } ?? "通过蓝牙事件通道检测"
                    )
                    Spacer()
                    Text(model.pencil.lastButtonEventAt.map { "\(model.pencil.buttonEventCount) 次 · \($0.formatted(date: .omitted, time: .standard))" } ?? "尚未收到")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            SettingsCard("手写笔画板") {
                PencilDrawingBoard(
                    samples: model.penSamples,
                    sample: model.penSample,
                    pressure: model.penPressure,
                    isActive: model.penActive && !model.penBarrelClickSent,
                    isInRange: model.penInRange
                )
            }

            SettingsCard("笔键动作") {
                Text("笔身按钮")
                    .font(.subheadline.weight(.medium))
                pencilActionRow("单击", selection: $model.pencilBarrelClickAction)
                Divider()
                pencilActionRow("双击", selection: $model.pencilBarrelDoubleClickAction)
                Text("按住笔身按钮并用笔尖点击屏幕会直接执行右键。短按和长按发送相同蓝牙报文，因此不另设长按映射；双击由 2088:80 识别。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                Text("顶端按钮")
                    .font(.subheadline.weight(.medium))
                pencilActionRow("单击", selection: $model.pencilTopClickAction)
                Divider()
                pencilActionRow("双击", selection: $model.pencilTopDoubleClickAction)
                Divider()
                pencilActionRow("长按", selection: $model.pencilTopLongPressAction)
                Text("顶端按钮单击由 2088:90 确认，双击由 91 识别，长按由 93/94 识别。单击会等待双击判定窗口；默认动作均为“无操作”。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.pencil.isConnected {
                SettingsCard("蓝牙连接详情") {
                    HStack {
                        settingsLabel("电量", detail: model.pencil.batteryLevel == nil ? "笔尚未上报标准电量特征" : "来自 Bluetooth Battery Service")
                        Spacer()
                        StatusBadge(
                            pencilChargingTitle,
                            color: pencilChargingColor,
                            systemImage: pencilChargingIcon
                        )
                        Text(model.pencil.batteryLevel.map { "\($0)%" } ?? "未知")
                            .monospacedDigit()
                    }
                    if !model.pencil.services.isEmpty {
                        Divider()
                        Text("已发现的服务")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(model.pencil.services, id: \.self) { service in
                            Text(service)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            SettingsCard("蓝牙诊断") {
                HStack {
                    Text("原始报文")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("复制诊断信息", systemImage: "doc.on.doc") {
                        model.pencil.copyDiagnostics()
                    }
                    .controlSize(.small)
                }
                Text(model.pencil.logLines.isEmpty
                     ? "连接后在此显示 GATT 通知与 RFCOMM 原始报文。"
                     : model.pencil.logLines.suffix(30).joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var pencilBadgeTitle: String {
        if model.pencil.isConnected { return "已连接" }
        if model.pencil.isConnecting { return "连接中" }
        if model.pencil.isScanning { return "搜索中" }
        return "未连接"
    }

    private var pencilChargingTitle: String {
        switch model.pencil.chargingState {
        case .unknown: return "状态未知"
        case .charging: return "正在充电"
        case .notCharging: return "未充电"
        }
    }

    private var pencilChargingIcon: String {
        switch model.pencil.chargingState {
        case .unknown: return "questionmark.circle"
        case .charging: return "bolt.fill"
        case .notCharging: return "circle"
        }
    }

    private var pencilChargingColor: Color {
        switch model.pencil.chargingState {
        case .unknown: return .secondary
        case .charging: return .green
        case .notCharging: return .secondary
        }
    }

    private func pencilActionRow(_ title: String, selection: Binding<PencilButtonAction>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: selection) {
                ForEach(PencilButtonAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: 150)
        }
    }

    private func pencilGestureTitle(_ event: PencilButtonGestureEvent) -> String {
        let button = switch event.button {
        case .barrel: "笔身"
        case .top: "顶端"
        }
        let gesture = switch event.gesture {
        case .singleClick: "单击"
        case .doubleClick: "双击"
        case .longPress: "长按"
        }
        return "\(button) · \(gesture)"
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
                Divider()
                deviceStatusRow(
                    "手写笔",
                    detail: model.pencil.isConnected
                        ? (model.pencil.connectedName ?? "Smartisan Pencil")
                        : model.pencil.statusText,
                    icon: "pencil.tip",
                    connected: model.pencil.isConnected,
                    active: model.pencil.isConnected
                )
            }

            SettingsCard("电池与充电") {
                HStack(spacing: 12) {
                    deviceIcon(batteryIcon, connected: model.batteryConnected)
                    settingsLabel(
                        model.batteryPercentage.map { "电量 \($0)%" } ?? "TNT go 电池",
                        detail: model.batteryConnected ? batteryPowerSourceText : "未检测到 TNT go 电池报告"
                    )
                    Spacer()
                    StatusBadge(
                        model.batteryStateText,
                        color: model.batteryStatus?.chargingState == .charging ? .green : .secondary,
                        systemImage: model.batteryStatus?.chargingState == .charging ? "bolt.fill" : "circle"
                    )
                }

                if let status = model.batteryStatus {
                    Divider()
                    batteryDetailRow("电池电压", value: String(format: "%.3f V", Double(status.voltageMillivolts) / 1000))
                    Divider()
                    batteryDetailRow("电池电流", value: "\(status.currentMilliamps) mA")
                    Divider()
                    batteryDetailRow("电池温度", value: String(format: "%.1f °C", Double(status.temperatureTenthsCelsius) / 10))
                    Divider()
                    batteryDetailRow("设备状态码", value: "\(status.statusCode)")
                    Divider()
                    batteryDetailRow("附加字段", value: "\(status.auxiliaryValue)")
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("原始电池报告")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(status.rawReport)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    Text("充电与放电根据电流方向判断；设备状态码和附加字段按原值展示。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            SettingsCard("软件音量") {
                HStack(alignment: .center, spacing: 12) {
                    deviceIcon("speaker.wave.2", connected: model.virtualAudio.virtualDevicePresent)
                    settingsLabel(
                        "TNT go 软件音量",
                        detail: model.virtualAudio.statusText
                    )
                    Spacer(minLength: 16)
                    StatusBadge(
                        model.virtualAudio.isRouted ? "已接管输出" : "未启用",
                        color: model.virtualAudio.isRouted ? .green : .secondary,
                        systemImage: model.virtualAudio.isRouted
                            ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                HStack {
                    Text("系统默认输出指向 TNT Go 虚拟声卡，音量和静音在虚拟声卡层作用于采样数据，再由 App 读取回环并转发到 TNT go USB 扬声器。驱动不创建虚拟输入设备，软件音量不需要麦克风权限；系统麦克风始终使用物理 USB 输入。安装或更新驱动需要管理员授权并重启 coreaudiod，声音会短暂中断。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button(softwareVolumePrimaryTitle) {
                        performSoftwareVolumePrimaryAction()
                    }
                    .disabled(softwareVolumeActionDisabled)
                }
                Divider()
                HStack(spacing: 10) {
                    Toggle("启用软件音量", isOn: Binding(
                        get: { model.virtualAudio.isRouted },
                        set: { enabled in
                            if enabled {
                                performSoftwareVolumePrimaryAction()
                            } else {
                                model.virtualAudio.deactivate()
                            }
                        }
                    ))
                    .disabled(!model.virtualAudio.isRouted && !model.virtualAudio.canActivate)
                    Spacer()
                    if model.virtualAudio.isRouted {
                        Button("切回 USB 扬声器") { model.virtualAudio.deactivate() }
                    }
                }
                if model.virtualAudio.installedDriverPresent {
                    Divider()
                    HStack(alignment: .center, spacing: 12) {
                        settingsLabel(
                            "卸载驱动",
                            detail: "先在授权卸载前切回物理扬声器，再删除 /Library/Audio/Plug-Ins/HAL 下的驱动并重启 coreaudiod"
                        )
                        Spacer(minLength: 16)
                        Button("卸载驱动…") { showingUninstallConfirmation = true }
                        .disabled(model.virtualAudio.uninstallInFlight)
                    }
                }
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

    private var softwareVolumePrimaryTitle: String {
        let router = model.virtualAudio
        if router.isRouted { return "已启用" }
        if router.virtualDevicePresent { return router.canActivate ? "启用软件音量" : "等待设备" }
        return router.canInstall ? "安装 TNT Go 驱动" : "缺少驱动"
    }

    private var softwareVolumeActionDisabled: Bool {
        let router = model.virtualAudio
        if router.isRouted { return true }
        if router.virtualDevicePresent { return !router.canActivate }
        return !router.canInstall
    }

    private func uninstallSoftwareVolumeDriver() {
        model.virtualAudio.uninstall { result in
            if case .failure(let error) = result {
                model.lastError = error.localizedDescription
            }
        }
    }

    private func performSoftwareVolumePrimaryAction() {
        let router = model.virtualAudio
        if router.virtualDevicePresent {
            Task { @MainActor in
                do {
                    try await router.activate()
                } catch {
                    model.lastError = error.localizedDescription
                }
                router.refresh()
            }
            return
        }
        VirtualAudioInstaller.install { result in
            switch result {
            case .success:
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    model.virtualAudio.refresh()
                }
            case .failure(let error):
                model.lastError = error.localizedDescription
                model.virtualAudio.refresh()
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

    private func shortcutRow(_ keys: String, action: String, detail: String) -> some View {
        GridRow(alignment: .center) {
            Text(keys)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 76, minHeight: 26)
                .padding(.horizontal, 7)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(action)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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

    private var batteryPowerSourceText: String {
        switch model.batteryStatus?.chargingState {
        case .charging: "外部供电，正在为电池充电"
        case .discharging: "电池供电，正在放电"
        case .notCharging: "未检测到充电电流"
        case nil: "正在读取完整电池状态"
        }
    }

    private func batteryDetailRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .monospacedDigit()
                .textSelection(.enabled)
        }
        .font(.callout)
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
    case keyboard
    case touch
    case trackpad
    case pencil
    case devices
    case permissions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "通用"
        case .keyboard: "键盘"
        case .touch: "触屏"
        case .trackpad: "触控板"
        case .pencil: "手写笔"
        case .devices: "设备"
        case .permissions: "权限"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "管理启动、输入手势与悬浮触控原点"
        case .keyboard: "设置实体键盘快捷键与虚拟键盘"
        case .touch: "配置显示器、单指操作与滚动"
        case .trackpad: "调整点击方式、速度与滚动"
        case .pencil: "连接 Smartisan Pencil 并检查蓝牙报文"
        case .devices: "查看输入与音视频设备连接状态"
        case .permissions: "管理 Mac 输入控制所需的授权"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .keyboard: "keyboard"
        case .touch: "hand.draw"
        case .trackpad: "computermouse"
        case .pencil: "pencil.tip"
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
