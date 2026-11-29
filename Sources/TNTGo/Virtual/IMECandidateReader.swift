import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import CoreText
import Foundation

/// Mirrors the composing candidates of the active input method into the
/// virtual keyboard's top bar.
///
/// Runs a low-rate poll while the keyboard is visible and an input-method
/// source is active; when the input method has no candidate window on screen
/// the snapshot is simply empty, which turns the keyboard's top strip back
/// into a plain drag handle. The callback fires on the main thread. Candidate
/// index `i` maps to digit key `i + 1` through the number bridge.
///
/// The window-to-candidates parsing follows the AX structure the diagnostics
/// dump observes; until that run confirms the exact shape, `parseCandidates`
/// keeps a defensive generic extraction.
final class IMECandidateMonitor {
    /// Latest candidate words in display order, delivered on the main thread.
    @MainActor var onCandidates: ([String]) -> Void = { _ in }

    private let work = DispatchQueue(label: "dev.tntgo.mac.ime-candidates", qos: .utility)
    @MainActor private var timer: Timer?
    @MainActor private var lastSourceCheckAt: TimeInterval = 0
    @MainActor private var isIMEActive = false
    @MainActor private var generation = 0
    @MainActor private var lastSnapshot: [String] = []
    /// Resolved input-method process element; only touched from `work`.
    private var appElementCache: (pid: pid_t, element: AXUIElement, resolvedAt: TimeInterval)?

    /// Poll cadence. Fast enough to feel live while composing, cheap enough
    /// to leave running whenever the keyboard is visible.
    static let pollInterval: TimeInterval = 0.2

    @MainActor
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @MainActor
    func stop() {
        timer?.invalidate()
        timer = nil
        generation += 1
        deliver([])
    }

    @MainActor
    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSourceCheckAt >= 1 {
            lastSourceCheckAt = now
            isIMEActive = IMECandidateReader.activeSourceIsIME()
        }
        guard isIMEActive, AXIsProcessTrusted() else {
            deliver([])
            return
        }
        generation += 1
        let token = generation
        work.async { [weak self] in
            let snapshot = self?.poll(now: now) ?? []
            Task { @MainActor [weak self] in
                guard let self, token == self.generation else { return }
                self.deliver(snapshot)
            }
        }
    }

    @MainActor
    private func deliver(_ snapshot: [String]) {
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        onCandidates(snapshot)
    }

    // MARK: - Poll (utility queue)

    private func poll(now: TimeInterval) -> [String] {
        guard let element = appElement(now: now) else { return [] }
        let windows = IMECandidateReader.attribute(
            kAXWindowsAttribute, of: element
        ) as? [AXUIElement] ?? []
        // The candidate window is the largest overlay the input method shows.
        let candidate = windows
            .compactMap { window -> (AXUIElement, CGRect)? in
                guard let frame = IMECandidateReader.frame(of: window),
                      frame.width > 24, frame.height > 10
                else { return nil }
                return (window, frame)
            }
            .max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }?
            .0
        guard let window = candidate else { return [] }
        var strings: [String] = []
        var budget = 60
        collectStrings(from: window, depth: 0, into: &strings, budget: &budget)
        return Self.parseCandidates(from: strings)
    }

    /// The pid is re-resolved every couple of seconds, so an input-source
    /// switch or an IME restart self-heals without main-thread signalling.
    private func appElement(now: TimeInterval) -> AXUIElement? {
        if let cached = appElementCache, now - cached.resolvedAt < 2 {
            return cached.element
        }
        guard let pid = IMECandidateReader.inputMethodProcess() else {
            appElementCache = nil
            return nil
        }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, IMECandidateReader.messagingTimeout)
        appElementCache = (pid, element, now)
        return element
    }

    private func collectStrings(
        from element: AXUIElement,
        depth: Int,
        into strings: inout [String],
        budget: inout Int
    ) {
        guard depth <= 4, budget > 0 else { return }
        budget -= 1
        for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
            if let text = IMECandidateReader.attribute(name, of: element) as? String,
               !text.isEmpty, text.count <= 200 {
                strings.append(text)
            }
        }
        guard let children = IMECandidateReader.attribute(kAXChildrenAttribute, of: element)
            as? [AXUIElement]
        else { return }
        for child in children {
            collectStrings(from: child, depth: depth + 1, into: &strings, budget: &budget)
        }
    }

    /// Turns the raw strings collected from the candidate window into an
    /// ordered candidate list. Handles both one-string-per-candidate windows
    /// and the combined "1你好 2你 3好" style, defensive about noise.
    static func parseCandidates(from strings: [String]) -> [String] {
        var result: [String] = []
        for raw in strings {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            // "1你好 2你 3好" — digit-prefixed items inside one string.
            let items = text.split(separator: " ")
            let numbered = items.filter { !$0.isEmpty && $0.first?.isNumber == true }
            if items.count > 1, numbered.count == items.count {
                for item in items {
                    let word = item.drop { $0.isNumber }
                    let value = word.trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty { result.append(value) }
                }
            } else if text.range(of: #"^\d+\s*\S"#, options: .regularExpression) != nil {
                // Single combined string without spaces: strip the digits.
                let stripped = text.replacingOccurrences(
                    of: #"\d+"#, with: "", options: .regularExpression
                )
                if !stripped.isEmpty { result.append(stripped) }
            } else {
                result.append(text)
            }
            if result.count >= 9 { break }
        }
        return Array(result.prefix(9))
    }
}

/// Reads the candidate words shown by the active input method so the virtual
/// keyboard can mirror them in its top bar.
///
/// The system input methods draw their candidate window inside their own
/// process; there is no public API to ask an input method for its candidate
/// list. The workaround is to find that overlay window through the window list,
/// attach to the owning process via the accessibility API and read the static
/// texts it renders. Only the input method's own overlay is read — never the
/// focused document, so this cannot be mistaken for keystroke logging. Candidate
/// snapshots live in memory only.
///
///AX windows are enumerated per process, unlike `FocusedTextInputProbe`, which
/// only ever touches the system-wide focused element. Every call still uses a
/// short messaging timeout and runs off the main thread for the same reason:
/// accessibility queries are synchronous IPC.
enum IMECandidateReader {
    static let messagingTimeout: Float = 0.25

    // MARK: - Diagnostics (spike)

    /// One-shot diagnostic dump answering "can we read the candidate window at
    /// all?" Lists every on-screen window of input-method processes, walks each
    /// window's accessibility tree and samples the candidate area with
    /// element-at-point. The report is only shown in the settings page and is
    /// never written to disk.
    static func diagnostics(completion: @escaping @MainActor (String) -> Void) {
        DispatchQueue(label: "dev.tntgo.mac.ime-diagnostics", qos: .utility).async {
            let report = dumpCandidateWindows()
            Task { @MainActor in completion(report) }
        }
    }

    private static func dumpCandidateWindows() -> String {
        guard AXIsProcessTrusted() else {
            return "没有辅助功能权限。请在系统设置中授权后重试。"
        }
        var lines: [String] = []

        // 组词与否决定候选窗是否存在，先确认输入法进程在运行。
        lines.append("== 输入法进程清单 ==")
        let imeApps = NSWorkspace.shared.runningApplications.filter { isInputMethod($0) }
        if imeApps.isEmpty {
            lines.append("没有发现运行中的输入法进程——当前输入源可能不是拼音等输入法。")
        } else {
            let windowPids = Set(onScreenWindows().map(\.pid))
            for app in imeApps {
                let hasWindow = windowPids.contains(app.processIdentifier)
                lines.append(
                    "PID \(app.processIdentifier) \(app.localizedName ?? "?") "
                        + "bundle=\(app.bundleIdentifier ?? "?") "
                        + "屏上窗口=\(hasWindow ? "有" : "无")"
                        + (hasWindow ? "" : "（未组词，或候选窗不在窗口列表）")
                )
            }
        }
        lines.append("")

        // 决定性探测：直接枚举输入法进程的 AX 窗口。SCIM 这类候选窗不进
        // CGWindowList，但 AX 的窗口属性仍然看得到（组词时）。
        lines.append("== 输入法 AX 窗口 ==")
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)
        for app in imeApps {
            guard let element = appElement(for: app.processIdentifier) else {
                lines.append("PID \(app.processIdentifier)：AXUIElementCreateApplication 失败")
                continue
            }
            let axWindows = attribute(kAXWindowsAttribute, of: element) as? [AXUIElement] ?? []
            if axWindows.isEmpty {
                lines.append(
                    "PID \(app.processIdentifier) \(app.localizedName ?? "?")：AX 窗口 0 个"
                        + "（此刻没有组词）"
                )
                continue
            }
            for window in axWindows {
                let frame = Self.frame(of: window).map { " frame=\($0)" } ?? ""
                lines.append("PID \(app.processIdentifier) 窗口\(frame)：")
                var budget = 200
                walk(element: window, depth: 1, into: &lines, budget: &budget)
            }
        }
        lines.append("")

        // 点击诊断按钮会结束组词，所以扫描由倒计时触发、在候选窗仍显示时
        // 运行。采样前悬浮面板已被暂时藏起（见 AppModel），否则自己的键盘
        // 会挡住文本框周边。
        lines.append("== 聚焦框周边采样 ==")
        sampleAroundFocusedElement(into: &lines)
        lines.append("")

        lines.append("== CG 窗口扫描 ==")
        let windows = onScreenWindows()
        let imeWindows = Dictionary(
            grouping: windows.filter { isInputMethodWindow($0) },
            by: { $0.pid }
        )
        if imeWindows.isEmpty {
            lines.append("窗口列表中没有输入法进程的窗口（很多系统的候选窗不进"
                + "CGWindowList，以上两段才是关键）。")
            lines.append("")
            lines.append(otherFloatingWindowsSummary(windows))
            return lines.joined(separator: "\n")
        }
        for (pid, entries) in imeWindows.sorted(by: { $0.key < $1.key }) {
            let app = NSRunningApplication(processIdentifier: pid)
            lines.append(
                "PID \(pid) \(app?.localizedName ?? entries.first?.ownerName ?? "?") "
                    + "bundle=\(app?.bundleIdentifier ?? "(无 bundle)") 窗口数=\(entries.count)"
            )
            for entry in entries {
                lines.append("  CG 窗口 layer=\(entry.layer) bounds=\(entry.bounds)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Samples around the focused text element for elements owned by another
    /// process — while composing, the candidate window is the topmost overlay
    /// near the insertion point, so element-at-point hits it even when
    /// CGWindowList does not carry it. The app's own floating panels are
    /// hidden by AppModel during the run, otherwise they shadow the field.
    private static func sampleAroundFocusedElement(into lines: inout [String]) {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)
        var focused: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focused
        )
        guard result == .success, let focused,
              CFGetTypeID(focused) == AXUIElementGetTypeID()
        else {
            lines.append("读不到聚焦元素——点击一个文本框（光标在其中闪烁）再运行。")
            return
        }
        let field = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(field, messagingTimeout)
        var focusedPid: pid_t = 0
        AXUIElementGetPid(field, &focusedPid)
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let role = string(kAXRoleAttribute, of: field) ?? "?"
        lines.append("聚焦元素 PID=\(focusedPid) role=\(role)")

        // 候选窗出现在插入点附近：沿文本框上下边缘一圈采样。
        guard var frame = Self.frame(of: field), frame.width > 4, frame.height > 4 else {
            lines.append("聚焦元素读不到位置，跳过采样。")
            return
        }
        frame = frame.intersection(CGRect(x: -20_000, y: -20_000, width: 40_000, height: 40_000))
        let steps = max(3, min(6, Int(frame.width / 100) + 2))
        var points: [CGPoint] = []
        for index in 0..<steps {
            let x = frame.minX + (frame.width - 1) * CGFloat(index) / CGFloat(steps - 1)
            points.append(CGPoint(x: x, y: frame.minY - 16))
            points.append(CGPoint(x: x, y: frame.minY - 5))
            points.append(CGPoint(x: x, y: frame.minY + 8))
            points.append(CGPoint(x: x, y: frame.maxY + 8))
            points.append(CGPoint(x: x, y: frame.maxY + 16))
        }
        var sampledForeign = false
        for point in points.prefix(30) {
            var hit: AXUIElement?
            let hitResult = AXUIElementCopyElementAtPosition(
                systemWide, Float(point.x), Float(point.y), &hit
            )
            guard hitResult == .success, let hit else { continue }
            var pid: pid_t = 0
            AXUIElementGetPid(hit, &pid)
            guard pid != focusedPid, pid != ownPid else { continue }
            sampledForeign = true
            let hitRole = string(kAXRoleAttribute, of: hit) ?? "?"
            lines.append("异进程元素 @ \(point) PID=\(pid) role=\(hitRole)：")
            var budget = 24
            walk(element: hit, depth: 2, into: &lines, budget: &budget)
        }
        if !sampledForeign {
            lines.append("聚焦框周边没有发现其它进程的元素——候选窗显示时请再运行一次；")
            lines.append("若始终如此，说明候选窗不在辅助功能命中范围内（需换 OCR 路线）。")
        }
    }

    private struct CGWindowEntry {
        let pid: pid_t
        let ownerName: String
        let layer: Int
        let bounds: CGRect
    }

    private static func onScreenWindows() -> [CGWindowEntry] {
        let raw = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []
        return raw.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? Int else { return nil }
            var bounds = CGRect.null
            if let boundsDict = info[kCGWindowBounds as String] {
                _ = CGRectMakeWithDictionaryRepresentation(boundsDict as! CFDictionary, &bounds)
            }
            return CGWindowEntry(
                pid: pid_t(pid),
                ownerName: info[kCGWindowOwnerName as String] as? String ?? "",
                layer: info[kCGWindowLayer as String] as? Int ?? -1,
                bounds: bounds
            )
        }
    }

    /// System input methods run as `com.apple.inputmethod.*`; third-party ones
    /// usually carry 输入法/拼音 in the process name. Everything else is only
    /// listed in the floating-window summary so a surprise window can still be
    /// identified manually.
    private static func isInputMethodWindow(_ entry: CGWindowEntry) -> Bool {
        let app = NSRunningApplication(processIdentifier: entry.pid)
        if let bundle = app?.bundleIdentifier, bundle.hasPrefix("com.apple.inputmethod.") {
            return true
        }
        let name = app?.localizedName ?? entry.ownerName
        return ["输入法", "拼音", "Pinyin", "Squirrel", "鼠须管", "Fcitx", "微信输入法"]
            .contains { name.contains($0) }
    }

    private static func otherFloatingWindowsSummary(_ windows: [CGWindowEntry]) -> String {
        let floating = windows
            .filter { $0.layer != 0 && $0.bounds.width > 8 && $0.bounds.height > 8 }
            .prefix(30)
        guard !floating.isEmpty else { return "（没有其他悬浮窗口）" }
        var lines = ["== 其他悬浮窗（非输入法进程，供人工辨认）=="]
        for entry in floating {
            let app = NSRunningApplication(processIdentifier: entry.pid)
            lines.append(
                "PID \(entry.pid) \(app?.localizedName ?? entry.ownerName) "
                    + "bundle=\(app?.bundleIdentifier ?? "?") layer=\(entry.layer) "
                    + "bounds=\(entry.bounds)"
            )
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - AX traversal

    private static func appElement(for pid: pid_t) -> AXUIElement? {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return element
    }

    /// The pid of a running input-method process, for `AXUIElementCreateApplication`.
    static func inputMethodProcess() -> pid_t? {
        for app in NSWorkspace.shared.runningApplications where isInputMethod(app) {
            return app.processIdentifier
        }
        return nil
    }

    static func isInputMethod(_ app: NSRunningApplication) -> Bool {
        if let bundle = app.bundleIdentifier, bundle.hasPrefix("com.apple.inputmethod.") {
            return bundle != "com.apple.inputmethod.EmojiPalette"
                && bundle != "com.apple.inputmethod.CharacterPalette"
        }
        let name = app.localizedName ?? ""
        return ["输入法", "拼音", "Pinyin", "Squirrel", "鼠须管", "Fcitx", "微信输入法"]
            .contains { name.contains($0) }
    }

    /// Whether the active text input source is an input method (CJK or a
    /// third-party IME) rather than plain Latin typing. Latin sources never
    /// compose, so the poll can skip them entirely.
    static func activeSourceIsIME() -> Bool {
        guard let tis = TISCopyCurrentKeyboardInputSource()?.takeUnretainedValue() else {
            return false
        }
        guard let raw = TISGetInputSourceProperty(tis, kTISPropertyInputSourceID) else {
            return false
        }
        let id = unsafeBitCast(raw, to: CFString.self) as String
        let latin = ["com.apple.inputmethod.English", "com.apple.inputmethod.AlphabetICU",
                     "com.apple.keylayout."]
        if latin.contains(where: id.hasPrefix) { return false }
        return id.contains("inputmethod") || id.contains("SCIM") || id.contains("TCIM")
    }

    static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = point(kAXPositionAttribute, of: element),
              let size = size(kAXSizeAttribute, of: element)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func point(_ name: String, of element: AXUIElement) -> CGPoint? {
        guard let raw = attribute(name, of: element),
              CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        var value = CGPoint.zero
        guard AXValueGetValue(raw as! AXValue, .cgPoint, &value) else { return nil }
        return value
    }

    private static func size(_ name: String, of element: AXUIElement) -> CGSize? {
        guard let raw = attribute(name, of: element),
              CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        var value = CGSize.zero
        guard AXValueGetValue(raw as! AXValue, .cgSize, &value) else { return nil }
        return value
    }

    /// Depth-limited tree walk. Records role, title, description and any string
    /// value — the candidate words live in one of these on every input method
    /// tried so far. The node budget keeps a pathological window from producing
    /// an endless dump.
    private static func walk(
        element: AXUIElement,
        depth: Int,
        into lines: inout [String],
        budget: inout Int
    ) {
        guard depth <= 5, budget > 0 else { return }
        budget -= 1
        let indent = String(repeating: "  ", count: depth)
        let role = string(kAXRoleAttribute, of: element) ?? "?"
        var detail: [String] = []
        if let title = string(kAXTitleAttribute, of: element), !title.isEmpty {
            detail.append("title=\(title)")
        }
        if let description = string(kAXDescriptionAttribute, of: element), !description.isEmpty {
            detail.append("desc=\(description)")
        }
        if let value = string(kAXValueAttribute, of: element), !value.isEmpty {
            detail.append("value=\(value)")
        }
        lines.append("\(indent)[\(role)] \(detail.joined(separator: " "))")
        guard let children = attribute(kAXChildrenAttribute, of: element)
            as? [AXUIElement]
        else { return }
        for child in children {
            walk(element: child, depth: depth + 1, into: &lines, budget: &budget)
        }
    }

    private static func string(_ name: String, of element: AXUIElement) -> String? {
        attribute(name, of: element) as? String
    }

    /// The candidate window may be an AX-invisible overlay while its texts are
    /// reachable from the top. Sampling the window center with element-at-point
    /// answers that directly.
    private static func sampleElementAtPoint(
        systemWide: AXUIElement,
        in bounds: CGRect,
        into lines: inout [String]
    ) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        lines.append("  == element-at-point 采样 \(center) ==")
        var element: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(systemWide, Float(center.x), Float(center.y), &element)
        guard result == .success, let hit = element else {
            lines.append("  采样失败：\(result.rawValue)")
            return
        }
        AXUIElementSetMessagingTimeout(hit, messagingTimeout)
        var budget = 40
        walk(element: hit, depth: 2, into: &lines, budget: &budget)
    }
}
