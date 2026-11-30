import CoreGraphics

/// Why the auto-show logic is (or is not) doing something, as a value the UI
/// can render. Keeping the classification in `TNTCore` means the wording can be
/// asserted in unit tests instead of being checked by eye — the previous
/// version reported "keyboard was hidden by hand" for the much more common
/// "already shown, same field, de-duplicated" case.
public enum AutoKeyboardStatusReason: Equatable, Sendable {
    /// Focused a text field, keyboard placed below it.
    case shownBelow
    /// Focused a text field, keyboard placed above it.
    case shownAbove
    /// Focused a text field, keyboard stopped at the screen's bottom shelf.
    case shownAtBottom
    /// Focused a text field and the keyboard had to be shrunk to stay clear of it.
    case shownShrunk(side: AutoKeyboardPlacement.Side)
    /// Focused a text field, keyboard placed but it necessarily covers part of
    /// the field because the display has no free side.
    case shownOverlappingField
    /// Focused a text field and the keyboard is already up: nothing to do.
    case alreadyShown
    /// Focused a text field, but the user closed the keyboard by hand for this
    /// focus; auto-show stays off until the focus moves.
    case suppressedByManualHide
    /// Focused a text field and the keyboard is up because the user opened or
    /// placed it themselves: the auto logic deliberately leaves it alone.
    case userPositioned
    /// Focus is not a text input.
    case notTextInput
    /// Focus left the text field and the keyboard was hidden.
    case hiddenOnFocusLoss
}

public enum AutoKeyboardStatus {
    /// Classifies the outcome of one focus probe. `placement` is only present
    /// when the decision was `.show`.
    public static func reason(
        decision: AutoKeyboardDecision,
        focus: AutoKeyboardFocus,
        autoShown: Bool,
        isSuppressed: Bool,
        isUserPositioned: Bool = false,
        placement: AutoKeyboardPlacement? = nil
    ) -> AutoKeyboardStatusReason {
        switch decision {
        case .show:
            guard focus.isTextInput else { return .notTextInput }
            guard let placement else {
                return focus.fieldFrame == nil ? .shownAtBottom : .shownBelow
            }
            if placement.overlapsField { return .shownOverlappingField }
            if focus.fieldFrame == nil { return .shownAtBottom }
            if placement.isShrunk { return .shownShrunk(side: placement.side) }
            return placement.side == .below ? .shownBelow : .shownAbove
        case .hide:
            return .hiddenOnFocusLoss
        case .none:
            if focus.isTextInput {
                // Suppressed wins: the user really did close it by hand.
                if isSuppressed { return .suppressedByManualHide }
                // The user opened or placed it themselves: nothing is hidden and
                // nothing is being overridden, so never claim a manual hide here.
                if isUserPositioned { return .userPositioned }
                // Otherwise the common case is "this logic already put it up and
                // the same field is still focused" — never "hidden by hand".
                if autoShown { return .alreadyShown }
                // Last remaining case: a text field is focused and this logic is
                // neither showing nor suppressed — treat it as "already up" too,
                // because there is no evidence of a manual hide.
                return .alreadyShown
            }
            return .notTextInput
        }
    }

    /// The sentence shown in the settings pane. `devices` is rendered verbatim so
    /// the user can see exactly which device is holding the feature back.
    public static func message(for reason: AutoKeyboardStatusReason) -> String {
        switch reason {
        case .shownBelow:
            return "已聚焦文本输入框，键盘显示在输入框下方。"
        case .shownAbove:
            return "已聚焦文本输入框，键盘显示在输入框上方。"
        case .shownAtBottom:
            return "已聚焦文本输入框（未取到输入框位置），键盘放在屏幕底部。"
        case .shownShrunk(let side):
            return "已聚焦文本输入框，为避免遮挡输入框，键盘按可用高度缩放后显示在输入框"
                + (side == .below ? "下方。" : "上方。")
        case .shownOverlappingField:
            return "已聚焦文本输入框，但屏幕两侧都放不下键盘，键盘会遮住部分输入框；可以缩小输入框所在窗口或缩小键盘。"
        case .alreadyShown:
            return "已聚焦文本输入框，键盘已显示。"
        case .suppressedByManualHide:
            return "已聚焦文本输入框，但键盘被手动关闭，本次聚焦不再自动弹出。"
        case .userPositioned:
            return "已聚焦文本输入框，键盘是你手动打开或摆放的，自动逻辑不会再移动或缩放它，直到焦点离开该输入框。"
        case .notTextInput:
            return "当前聚焦的不是文本输入框。"
        case .hiddenOnFocusLoss:
            return "焦点已移出文本输入框，虚拟键盘已隐藏。"
        }
    }

    /// Suppression by a physical keyboard. The message names every device that
    /// counted, so the user can decide whether ignoring the check is safe.
    public static func suppressedMessage(devices: [KeyboardDeviceInfo]) -> String {
        let names = devices.map(describe).joined(separator: "、")
        let detail = names.isEmpty ? "未识别到设备名" : names
        return "检测到外接实体键盘（\(detail)），自动弹出不生效。"
            + "如果这个键盘当前并未在使用，可在「虚拟键盘」设置中打开「忽略外接键盘检查」并勾选该键盘。"
    }

    /// `Product (VID:PID)` — enough for the user to match a device in System
    /// Information.
    public static func describe(_ device: KeyboardDeviceInfo) -> String {
        var text = device.product
        if let vendor = device.vendorID, let product = device.productID {
            text += String(format: " (0x%04X:0x%04X)", vendor, product)
        }
        return text
    }
}
