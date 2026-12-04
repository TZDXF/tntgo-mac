import AppKit
import Combine
import SwiftUI
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let updates = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    private var model: AppModel?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var cancellation: AnyCancellable?
    private var pencilCancellation: AnyCancellable?
    private var batteryPercentageMenuItem: NSMenuItem?
    private var batteryStateMenuItem: NSMenuItem?
    private var pencilBatteryMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleURL.pathExtension == "app" { updates.startUpdater() }
        let model = AppModel()
        self.model = model
        setupStatusItem(model)
        cancellation = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatusIcon() }
        }
        pencilCancellation = model.pencil.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatusMenu() }
        }
        if CommandLine.arguments.contains("--show-settings") ||
            !model.eventPostingGranted || !model.inputMonitoringGranted {
            showSettings()
        }
        if CommandLine.arguments.contains("--enable-native-touch") {
            model.setNativeTouchEnabled(true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showSettings() }
        return false
    }

    @objc private func showSettings() {
        guard let model else { return }
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "TNT go 设置"
            window.minSize = NSSize(width: 760, height: 560)
            window.contentViewController = NSHostingController(rootView: SettingsView(model: model, updates: updates))
            window.setContentSize(NSSize(width: 820, height: 640))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        model.refresh()
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setupStatusItem(_ model: AppModel) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.toolTip = "TNT go"
        statusItem = item

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        let batteryPercentage = NSMenuItem(title: "电池电量：读取中…", action: nil, keyEquivalent: "")
        batteryPercentage.isEnabled = false
        batteryPercentageMenuItem = batteryPercentage
        menu.addItem(batteryPercentage)
        let batteryState = NSMenuItem(title: "电池状态：未连接", action: nil, keyEquivalent: "")
        batteryState.isEnabled = false
        batteryStateMenuItem = batteryState
        menu.addItem(batteryState)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "设置与权限…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let touch = NSMenuItem(title: "原生触屏驱动", action: #selector(toggleTouch), keyEquivalent: "")
        touch.target = self
        touch.tag = 10
        menu.addItem(touch)
        let pad = NSMenuItem(title: "启用触控板", action: #selector(toggleTrackpad), keyEquivalent: "")
        pad.target = self
        pad.tag = 11
        menu.addItem(pad)
        menu.addItem(.separator())
        let virtualTrackpad = NSMenuItem(title: "虚拟触控板", action: #selector(toggleVirtualTrackpad), keyEquivalent: "")
        virtualTrackpad.target = self
        virtualTrackpad.tag = 12
        menu.addItem(virtualTrackpad)
        let virtualKeyboard = NSMenuItem(title: "虚拟键盘", action: #selector(toggleVirtualKeyboard), keyEquivalent: "")
        virtualKeyboard.target = self
        virtualKeyboard.tag = 13
        menu.addItem(virtualKeyboard)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 TNT go", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        updateStatusIcon()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        updateStatusMenu()
    }

    private func updateStatusMenu() {
        guard let model else { return }
        batteryPercentageMenuItem?.title = model.batteryConnected
            ? "电池电量：\(model.batteryPercentage.map { "\($0)%" } ?? "读取中…")"
            : "电池电量：未连接"
        batteryStateMenuItem?.title = "电池状态：\(model.batteryStateText)"

        let menu = statusItem?.menu
        if model.pencil.isConnected {
            pencilBatteryMenuItem?.title = "手写笔电量：\(model.pencil.batteryLevel.map { "\($0)%" } ?? "读取中…")"
            if pencilBatteryMenuItem == nil {
                let pencilBattery = NSMenuItem(title: "手写笔电量：读取中…", action: nil, keyEquivalent: "")
                pencilBattery.isEnabled = false
                menu?.insertItem(pencilBattery, at: 2)
                pencilBatteryMenuItem = pencilBattery
            }
        } else if let pencilBatteryMenuItem {
            menu?.removeItem(pencilBatteryMenuItem)
            self.pencilBatteryMenuItem = nil
        }

        guard let menu else { return }
        menu.item(withTag: 10)?.state = model.nativeTouchActive ? .on : .off
        menu.item(withTag: 10)?.isEnabled = model.nativeTouchCanRequest && !model.nativeTouchBusy
        menu.item(withTag: 11)?.state = model.trackpadEnabled ? .on : .off
        menu.item(withTag: 12)?.state = model.virtualTrackpadVisible ? .on : .off
        menu.item(withTag: 13)?.state = model.virtualKeyboardVisible ? .on : .off
        menu.item(withTag: 12)?.isEnabled = model.touchPanelsAvailable
        menu.item(withTag: 13)?.isEnabled = model.touchPanelsAvailable
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        if let model, model.batteryConnected, let status = model.batteryStatus {
            button.image = Self.batteryImage(
                percentage: status.percentage,
                charging: status.chargingState == .charging
            )
        } else {
            let active = model?.touchActive == true || model?.trackpadActive == true
            let symbol = if let model, model.batteryConnected {
                model.batterySymbolName
            } else {
                active ? "hand.draw" : "exclamationmark.triangle"
            }
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "TNT go")
            image?.isTemplate = true
            button.image = image
        }
        button.imagePosition = .imageOnly
        button.title = ""
        if let model, model.batteryConnected {
            let percentage = model.batteryPercentage.map { "\($0)%" } ?? "读取中…"
            button.toolTip = "TNT go 电池：\(percentage) · \(model.batteryStateText)"
        } else {
            button.toolTip = "TNT go"
        }
    }

    private static func batteryImage(percentage: Int, charging: Bool) -> NSImage {
        let fillColor = switch percentage {
        case ...20: NSColor(srgbRed: 0.98, green: 0.47, blue: 0.50, alpha: 1)
        case ...50: NSColor(srgbRed: 1, green: 0.72, blue: 0.37, alpha: 1)
        default: NSColor(srgbRed: 0.42, green: 0.82, blue: 0.54, alpha: 1)
        }
        let size = NSSize(width: 30, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            fillColor.setFill()

            let body = NSRect(x: 1, y: 2, width: 25, height: 14)
            let outline = NSBezierPath(roundedRect: body, xRadius: 3.5, yRadius: 3.5)
            outline.fill()
            NSColor.black.withAlphaComponent(0.65).setStroke()
            outline.lineWidth = 1
            outline.stroke()

            let terminal = NSRect(x: 27, y: 6, width: 2, height: 6)
            NSBezierPath(roundedRect: terminal, xRadius: 1, yRadius: 1).fill()

            let fontSize: CGFloat = percentage == 100 || charging ? 8 : 9.5
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: NSColor.black,
            ]
            let text = NSAttributedString(string: "\(percentage)", attributes: attributes)
            let textSize = text.size()
            let textCenterX = charging ? body.midX - 3.5 : body.midX
            let textRect = NSRect(
                x: textCenterX - textSize.width / 2,
                y: body.midY - textSize.height / 2,
                width: textSize.width,
                height: textSize.height
            )
            text.draw(in: textRect)
            if charging {
                let bolt = NSImage(
                    systemSymbolName: "bolt.fill",
                    accessibilityDescription: nil
                )?.withSymbolConfiguration(.init(paletteColors: [.black]))
                bolt?.draw(in: NSRect(x: 18.5, y: 4, width: 6, height: 10))
            }
            return true
        }
        image.accessibilityDescription = "TNT go 电池电量 \(percentage)%" + (charging ? "，正在充电" : "")
        return image
    }

    @objc private func toggleTouch() {
        model?.toggleNativeTouchDriver()
    }

    @objc private func toggleTrackpad() {
        model?.trackpadEnabled.toggle()
    }

    @objc private func toggleVirtualTrackpad() {
        model?.virtualTrackpadVisible.toggle()
    }

    @objc private func toggleVirtualKeyboard() {
        model?.virtualKeyboardVisible.toggle()
    }
}
