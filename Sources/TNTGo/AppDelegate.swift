import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var cancellation: AnyCancellable?
    private var batteryMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel()
        self.model = model
        setupStatusItem(model)
        cancellation = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatusIcon() }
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
            window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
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
        menu.addItem(NSMenuItem(title: "TNT go", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "设备状态", action: nil, keyEquivalent: ""))
        let battery = NSMenuItem(title: "TNT go 电量：读取中…", action: nil, keyEquivalent: "")
        batteryMenuItem = battery
        menu.addItem(battery)
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "设置与权限…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let touch = NSMenuItem(title: "启用触屏", action: #selector(toggleTouch), keyEquivalent: "")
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
        guard let model else { return }
        let touchState = model.nativeTouchActive ? "原生运行中" : (model.touchActive ? "运行中" : "不可用")
        menu.item(at: 1)?.title = "触屏：\(touchState)　触控板：\(model.trackpadActive ? "运行中" : "不可用")"
        batteryMenuItem?.title = model.batteryConnected
            ? "TNT go 电池：\(model.batteryPercentage.map { "\($0)%" } ?? "读取中…") · \(model.batteryStateText)"
            : "TNT go 电池：未连接"
        menu.item(withTag: 10)?.state = model.nativeTouchActive || model.touchEnabled ? .on : .off
        menu.item(withTag: 11)?.state = model.trackpadEnabled ? .on : .off
        menu.item(withTag: 12)?.state = model.virtualTrackpadVisible ? .on : .off
        menu.item(withTag: 13)?.state = model.virtualKeyboardVisible ? .on : .off
    }

    private func updateStatusIcon() {
        let active = model?.touchActive == true || model?.trackpadActive == true
        let name: String
        if let model, model.batteryConnected {
            name = model.batterySymbolName
        } else {
            name = active ? "hand.draw" : "exclamationmark.triangle"
        }
        statusItem?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "TNT go")
        statusItem?.button?.image?.isTemplate = true
        statusItem?.button?.imagePosition = .imageLeading
        statusItem?.button?.title = model?.batteryPercentage.map { " \($0)%" } ?? ""
        if let model, model.batteryConnected {
            let percentage = model.batteryPercentage.map { "\($0)%" } ?? "读取中…"
            statusItem?.button?.toolTip = "TNT go 电池：\(percentage) · \(model.batteryStateText)"
        } else {
            statusItem?.button?.toolTip = "TNT go"
        }
    }

    @objc private func toggleTouch() {
        guard let model else { return }
        if model.nativeTouchActive {
            model.setNativeTouchEnabled(false)
        } else {
            model.touchEnabled.toggle()
        }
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
