import AppKit
import ApplicationServices
import CoreGraphics
import CoreText
import Foundation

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
        lines.append("== 输入法窗口扫描 ==")

        let windows = onScreenWindows()
        let imeWindows = Dictionary(
            grouping: windows.filter { isInputMethodWindow($0) },
            by: { $0.pid }
        )
        if imeWindows.isEmpty {
            lines.append("未发现输入法窗口。请先在任意文本框用拼音等输入法开始组词，")
            lines.append("保持候选窗显示，再点击「候选窗诊断」。")
            lines.append("")
            lines.append(otherFloatingWindowsSummary(windows))
            return lines.joined(separator: "\n")
        }

        let systemWide = AXUIElementCreateSystemWide()
        var sampled = false
        for (pid, entries) in imeWindows.sorted(by: { $0.key < $1.key }) {
            let app = NSRunningApplication(processIdentifier: pid)
            let bundle = app?.bundleIdentifier ?? "(无 bundle)"
            let name = app?.localizedName ?? entries.first?.ownerName ?? "?"
            lines.append("PID \(pid) \(name) bundle=\(bundle) 窗口数=\(entries.count)")
            guard let appElement = appElement(for: pid) else {
                lines.append("  AXUIElementCreateApplication 失败")
                continue
            }
            let axWindows = attribute(kAXWindowsAttribute, of: appElement) as? [AXUIElement] ?? []
            for window in axWindows {
                guard let frame = Self.frame(of: window) else { continue }
                let matched = entries.contains { entry in
                    entry.bounds.insetBy(dx: -2, dy: -2).intersects(frame)
                }
                lines.append(
                    "  窗口 frame=\(frame) \(matched ? "(候选窗)" : "")"
                )
                var budget = 200
                walk(element: window, depth: 1, into: &lines, budget: &budget)
                if matched, !sampled {
                    sampleElementAtPoint(
                        systemWide: systemWide,
                        in: frame,
                        into: &lines
                    )
                    sampled = true
                }
            }
            lines.append("")
        }
        if !sampled {
            lines.append("（未对候选窗做 element-at-point 采样：没有匹配到 CG 窗口的 AX 窗口）")
        }
        return lines.joined(separator: "\n")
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

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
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
