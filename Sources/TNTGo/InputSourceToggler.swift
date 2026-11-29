import Carbon
import Foundation

/// 中/英 切换：直接通过 TIS 选择另一个可选择的输入源，不合成 ⌃Space。
/// "选择上一个输入源" 依赖系统快捷键与切换历史——部分 App 会吞掉该组合键，
/// 历史为空或与当前源相同时按下也没有任何效果，所以虚拟键盘的中/英键
/// 绕开它，直接在「拉丁布局 ⇄ 输入法」两个类别间切换。
enum InputSourceToggler {
    /// Whether the source is a composing input method (CJK or third-party IME)
    /// rather than a plain Latin layout.
    static func isIME(_ source: TISInputSource) -> Bool {
        let id = sourceID(source)
        if id.hasPrefix("com.apple.keylayout.") { return false }
        if ["com.apple.inputmethod.English", "com.apple.inputmethod.AlphabetICU"]
            .contains(where: id.hasPrefix) {
            return false
        }
        return id.contains("inputmethod") || id.contains("SCIM") || id.contains("TCIM")
    }

    /// Switches to the first selectable source in the other category
    /// (拉丁 ⇄ 输入法). No-op when there is nothing to switch to.
    static func toggle() {
        guard let currentRef = TISCopyCurrentKeyboardInputSource() else { return }
        let current = currentRef.takeUnretainedValue()
        let currentIsIME = isIME(current)
        guard let listRef = TISCreateInputSourceList(nil, false) else { return }
        let list = listRef.takeRetainedValue() as? [TISInputSource] ?? []
        let target = list
            .filter { isSelectable($0) && isIME($0) != currentIsIME }
            .first
        guard let target else { return }
        TISSelectInputSource(target)
    }

    /// `kTISPropertyInputSourceIsSelectible` 没有桥接进 Swift，取其字面量。
    private static let isSelectibleKey = "TISInputSourceIsSelectible" as CFString

    private static func isSelectable(_ source: TISInputSource) -> Bool {
        guard let raw = TISGetInputSourceProperty(source, isSelectibleKey) else {
            return false
        }
        return unsafeBitCast(raw, to: CFBoolean.self) == kCFBooleanTrue
    }

    private static func sourceID(_ source: TISInputSource) -> String {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return ""
        }
        return unsafeBitCast(raw, to: CFString.self) as String
    }
}
