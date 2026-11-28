import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: AppModel?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var cancellation: AnyCancellable?
    private var pencilCancellation: AnyCancellable?
    private var batteryPercentageMenuItem: NSMenuItem?
    private var batteryStateMenuItem: NSMenuItem?
    private var pencilBatteryMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        setupVirtualAudioItem(model, menu: menu)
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

    /// The software-volume controls live in their own menu item view, so the
    /// slider keeps working while the menu is open and its state can be
    /// refreshed from the router on every menu update.
    private func setupVirtualAudioItem(_ model: AppModel, menu: NSMenu) {
        let item = NSMenuItem(title: "TNT go 软件音量", action: nil, keyEquivalent: "")
        item.tag = 14
        let hosting = NSHostingView(rootView: VirtualAudioMenuView(
            router: model.virtualAudio,
            onPrimaryAction: { [weak self] in self?.performVirtualAudioPrimaryAction() },
            onDeactivate: { [weak self] in self?.model?.virtualAudio.deactivate() },
            onUninstall: { [weak self] in self?.confirmVirtualAudioUninstall() }
        ))
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 196)
        item.view = hosting
        menu.insertItem(item, at: 3)
    }

    /// Authorized removal of the installed driver. Asking first keeps a
    /// mis-click from tearing the driver out; the confirmation says what happens
    /// to the default output.
    private func confirmVirtualAudioUninstall() {
        guard let model else { return }
        let alert = NSAlert()
        alert.messageText = "卸载 TNT go 软件音量驱动？"
        // Written without continuation indentation: a multi-line Swift string
        // literal keeps its leading whitespace, which used to show up as runs of
        // eight spaces in the rendered alert.
        alert.informativeText = """
        卸载前会先把系统默认输出切回 TNT go USB 扬声器（未连接时切回内置扬声器），
        然后请求管理员授权删除 /Library/Audio/Plug-Ins/HAL 下的驱动并重启 coreaudiod。
        卸载后“TNT go 软件音量”会从系统声音设置里消失。
        """
        alert.addButton(withTitle: "卸载")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.virtualAudio.uninstall { result in
            if case .failure(let error) = result {
                model.lastError = error.localizedDescription
            }
        }
    }

    /// Installs the driver first when it is missing, then activates the route.
    private func performVirtualAudioPrimaryAction() {
        guard let model else { return }
        if model.virtualAudio.virtualDevicePresent {
            Task { @MainActor in
                do {
                    try await model.virtualAudio.activate()
                } catch {
                    model.virtualAudio.refresh()
                    model.lastError = error.localizedDescription
                }
                model.virtualAudio.refresh()
            }
            return
        }
        installVirtualAudioDriver()
    }

    private func installVirtualAudioDriver() {
        guard let model else { return }
        VirtualAudioInstaller.install { result in
            switch result {
            case .success:
                // The installer restarts coreaudiod; the new device appears a
                // moment later, so refresh after the daemon has come back.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    model.virtualAudio.refresh()
                }
            case .failure(let error):
                model.lastError = error.localizedDescription
                model.virtualAudio.refresh()
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model?.virtualAudio.refresh()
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
        menu.item(withTag: 10)?.state = model.nativeTouchActive || model.touchEnabled ? .on : .off
        menu.item(withTag: 11)?.state = model.trackpadEnabled ? .on : .off
        menu.item(withTag: 12)?.state = model.virtualTrackpadVisible ? .on : .off
        menu.item(withTag: 13)?.state = model.virtualKeyboardVisible ? .on : .off
        menu.item(withTag: 14)?.isHidden = !model.virtualAudio.shouldShowMenuControls
    }

    private func updateStatusIcon() {
        let active = model?.touchActive == true || model?.trackpadActive == true
        if let model, model.batteryConnected, let percentage = model.batteryPercentage {
            statusItem?.button?.image = Self.batteryImage(percentage: percentage)
        } else if let model, model.batteryConnected {
            statusItem?.button?.image = NSImage(
                systemSymbolName: model.batterySymbolName,
                accessibilityDescription: "TNT go"
            )
        } else {
            let name = active ? "hand.draw" : "exclamationmark.triangle"
            statusItem?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "TNT go")
        }
        statusItem?.button?.image?.isTemplate = true
        statusItem?.button?.imagePosition = .imageOnly
        statusItem?.button?.title = ""
        if let model, model.batteryConnected {
            let percentage = model.batteryPercentage.map { "\($0)%" } ?? "读取中…"
            statusItem?.button?.toolTip = "TNT go 电池：\(percentage) · \(model.batteryStateText)"
        } else {
            statusItem?.button?.toolTip = "TNT go"
        }
    }

    private static func batteryImage(percentage: Int) -> NSImage {
        let size = NSSize(width: 30, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let body = NSRect(x: 1, y: 2, width: 25, height: 14)
            let outline = NSBezierPath(roundedRect: body, xRadius: 3.5, yRadius: 3.5)
            outline.lineWidth = 1.4
            outline.stroke()

            let terminal = NSRect(x: 27, y: 6, width: 2, height: 6)
            NSBezierPath(roundedRect: terminal, xRadius: 1, yRadius: 1).fill()

            let fontSize: CGFloat = percentage == 100 ? 8 : 9.5
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: NSColor.black,
            ]
            let text = NSAttributedString(string: "\(percentage)", attributes: attributes)
            let textSize = text.size()
            let textRect = NSRect(
                x: body.midX - textSize.width / 2,
                y: body.midY - textSize.height / 2,
                width: textSize.width,
                height: textSize.height
            )
            text.draw(in: textRect)
            return true
        }
        image.accessibilityDescription = "TNT go 电池电量 \(percentage)%"
        return image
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
