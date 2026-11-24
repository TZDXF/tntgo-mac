import AppKit
import CoreFoundation
import CoreGraphics
import Security
import SystemExtensions

private let extensionIdentifier = "dev.tntgo.mac.touchdriver"
private let logURL = URL(fileURLWithPath: "/tmp/tntgo-touch-validation.log")

@_silgen_name("CGDisplayCreateUUIDFromDisplayID")
private func displayUUID(_ id: CGDirectDisplayID) -> Unmanaged<CFUUID>?

private func hasSystemExtensionInstallEntitlement() -> Bool {
    guard let task = SecTaskCreateFromSelf(nil),
          let value = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.system-extension.install" as CFString, nil) else { return false }
    return (value as? Bool) == true
}

@MainActor
private final class LogStore {
    var textView: NSTextView?

    func append(_ message: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] \(message)"
        print(line)
        if let data = (line + "\n").data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                handle.write(data)
            } else {
                try? data.write(to: logURL, options: .atomic)
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let textView = self?.textView else { return }
            textView.textStorage?.append(NSAttributedString(string: line + "\n"))
            textView.scrollToEndOfDocument(nil)
        }
    }
}

private final class DirectTouchRecognizer: NSGestureRecognizer {
    var onEvent: (String) -> Void = { _ in }
    private var lastLocation = NSPoint.zero
    private var lastMovementLog = CFAbsoluteTimeGetCurrent()
    private var activeTouchHashes = Set<Int>()

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = .direct
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func location(in view: NSView?) -> NSPoint {
        lastLocation
    }

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        if let touches = record("began", event: event, force: true) {
            updateActiveTouches(touches)
        }
        state = .began
    }

    override func touchesMoved(with event: NSEvent) {
        super.touchesMoved(with: event)
        record("moved", event: event, force: false)
        state = .changed
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        if let touches = record("ended", event: event, force: true) {
            updateActiveTouches(touches)
        }
        state = activeTouchHashes.isEmpty ? .ended : .changed
    }

    override func touchesCancelled(with event: NSEvent) {
        super.touchesCancelled(with: event)
        if let touches = record("cancelled", event: event, force: true) {
            updateActiveTouches(touches)
        }
        state = activeTouchHashes.isEmpty ? .cancelled : .changed
    }

    override func reset() {
        super.reset()
        lastLocation = .zero
        activeTouchHashes.removeAll()
    }

    @discardableResult
    private func record(_ name: String, event: NSEvent, force: Bool) -> Set<NSTouch>? {
        let now = CFAbsoluteTimeGetCurrent()
        guard force || now - lastMovementLog >= 1.0 / 30.0 else { return nil }
        lastMovementLog = now

        let touches = event.touches(matching: .any, in: view)
        let details = touches.map { touch -> String in
            let point = touch.location(in: view)
            let previous = touch.previousLocation(in: view)
            lastLocation = point
            let type = touch.type == .direct ? "direct" : "indirect(\(touch.type.rawValue))"
            return String(
                format: "id=%@ phase=%lu type=%@ point=(%.1f,%.1f) previous=(%.1f,%.1f)",
                String(describing: touch.identity), touch.phase.rawValue, type,
                point.x, point.y, previous.x, previous.y
            )
        }.joined(separator: " | ")
        onEvent("NATIVE \(name) eventType=\(event.type.rawValue) touches=\(touches.count) \(details)")
        return touches
    }

    private func updateActiveTouches(_ touches: Set<NSTouch>) {
        for touch in touches {
            let hash = touch.identity.hash
            if touch.phase.contains(.ended) || touch.phase.contains(.cancelled) {
                activeTouchHashes.remove(hash)
            } else {
                activeTouchHashes.insert(hash)
            }
        }
    }
}

private final class TouchCaptureView: NSView {
    private let recognizer = DirectTouchRecognizer()

    init(log: LogStore) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 6

        let label = NSTextField(wrappingLabelWithString: "原生直接触控测试区域\n单指、双指触摸这里；只有 NSTouch/.direct 才会记入日志")
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 15)
        label.frame = NSRect(x: 20, y: 65, width: 760, height: 70)
        label.autoresizingMask = [.width]
        addSubview(label)

        recognizer.onEvent = { [weak self] message in
            self?.updateAppearance(active: true)
            log.append(message)
        }
        addGestureRecognizer(recognizer)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private func updateAppearance(active: Bool) {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(active ? 0.17 : 0.08).cgColor
    }
}

private final class ExtensionController: NSObject, OSSystemExtensionRequestDelegate {
    private let log: LogStore

    init(log: LogStore) {
        self.log = log
    }

    @MainActor func activate() {
        log.append("Requesting activation of \(extensionIdentifier)")
        let request = OSSystemExtensionRequest.activationRequest(
            forExtensionWithIdentifier: extensionIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    @MainActor func deactivate() {
        log.append("Requesting deactivation of \(extensionIdentifier)")
        let request = OSSystemExtensionRequest.deactivationRequest(
            forExtensionWithIdentifier: extensionIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in
            log.append("USER ACTION: approve the system extension in System Settings, then retry if needed")
        }
    }

    func request(
        _ request: OSSystemExtensionRequest,
        actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension extension: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            log.append("System extension request finished: \(result.rawValue)")
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            log.append("System extension request FAILED: \(error)")
        }
    }
}

@MainActor
private final class RootViewController: NSViewController {
    private let log: LogStore
    private let extensions: ExtensionController
    private var logView: NSTextView!
    private var statusLabel: NSTextField!

    init(log: LogStore) {
        self.log = log
        self.extensions = ExtensionController(log: log)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 720))

        let title = NSTextField(labelWithString: "TNT go · DriverKit 原生触控验证")
        title.font = .boldSystemFont(ofSize: 22)
        title.frame = NSRect(x: 24, y: 674, width: 700, height: 30)
        view.addSubview(title)

        statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 24, y: 613, width: 852, height: 54)
        statusLabel.autoresizingMask = [.width, .minYMargin]
        view.addSubview(statusLabel)

        let touchView = TouchCaptureView(log: log)
        touchView.frame = NSRect(x: 24, y: 412, width: 852, height: 190)
        touchView.autoresizingMask = [.width, .minYMargin]
        view.addSubview(touchView)

        let buttonBar = NSStackView()
        buttonBar.orientation = .horizontal
        buttonBar.spacing = 8
        buttonBar.frame = NSRect(x: 24, y: 366, width: 852, height: 32)
        buttonBar.autoresizingMask = [.width, .minYMargin]
        view.addSubview(buttonBar)
        let canInstall = hasSystemExtensionInstallEntitlement()
        let installButton = addButton("安装 / 更新 Dext", action: #selector(activate), to: buttonBar)
        let uninstallButton = addButton("卸载 Dext", action: #selector(deactivate), to: buttonBar)
        installButton.isEnabled = canInstall
        uninstallButton.isEnabled = canInstall
        installButton.toolTip = canInstall ? nil : "需要正式签名及 system-extension.install entitlement"
        uninstallButton.toolTip = installButton.toolTip
        addButton("系统扩展状态", action: #selector(extensionStatus), to: buttonBar)
        addButton("复制日志", action: #selector(copyLog), to: buttonBar)
        addButton("清空显示", action: #selector(clearLog), to: buttonBar)

        let scrollView = NSScrollView(frame: NSRect(x: 24, y: 24, width: 852, height: 330))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        logView = NSTextView(frame: scrollView.contentView.bounds)
        logView.isEditable = false
        logView.isSelectable = true
        logView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.autoresizingMask = [.width, .height]
        logView.textContainer?.widthTracksTextView = true
        scrollView.documentView = logView
        view.addSubview(scrollView)
        log.textView = logView

        let mode = canInstall ? "可请求安装 Dext" : "仅基线模式：缺少有效系统扩展签名 entitlement"
        statusLabel.stringValue = "\(mode)。实验驱动只匹配 USB 31CE:5101、Digitizer 0x0D/0x04。测试前退出 TNT Go 主程序，避免 CGEvent 干扰。日志同时写入 /tmp/tntgo-touch-validation.log。"
        log.append("Host started. Baseline must be collected before loading the Dext.")
        for screen in NSScreen.screens {
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            var uuid = "unavailable"
            if let id, let value = displayUUID(CGDirectDisplayID(id.uint32Value))?.takeRetainedValue(),
               let string = CFUUIDCreateString(nil, value) {
                uuid = string as String
            }
            log.append("DISPLAY name=\(screen.localizedName) id=\(id?.stringValue ?? "?") uuid=\(uuid) touchCapabilities=\(screen.touchCapabilities.rawValue)")
        }
        log.append("TOUCH PROBE READY: no direct touch has been observed yet")
    }

    @discardableResult
    private func addButton(_ title: String, action: Selector, to stack: NSStackView) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        stack.addArrangedSubview(button)
        return button
    }

    @objc private func activate() { extensions.activate() }
    @objc private func deactivate() { extensions.deactivate() }

    @objc private func extensionStatus() {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/systemextensionsctl")
        process.arguments = ["list"]
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            log.append("systemextensionsctl:\n\(output)")
        } catch {
            log.append("Unable to inspect system extensions: \(error)")
        }
    }

    @objc private func copyLog() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(logView.string, forType: .string)
        log.append("Visible log copied to clipboard")
    }

    @objc private func clearLog() {
        logView.string = ""
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = LogStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "TNT Touch Validation"
        window.minSize = NSSize(width: 760, height: 620)
        window.contentViewController = RootViewController(log: log)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
