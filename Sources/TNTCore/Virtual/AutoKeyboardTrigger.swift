import CoreGraphics

/// What the auto-show logic wants to happen on a focus or permission change.
public enum AutoKeyboardDecision: Equatable, Sendable {
    case none
    case show
    case hide
}

/// A focus snapshot the trigger reasons about.
public struct AutoKeyboardFocus: Equatable, Sendable {
    /// True when the focused element accepts typed text.
    public let isTextInput: Bool
    /// The field's frame in Quartz coordinates, when AX exposed one.
    public let fieldFrame: CGRect?
    /// The display the field lives on.
    public let displayBounds: CGRect?

    public init(isTextInput: Bool, fieldFrame: CGRect?, displayBounds: CGRect?) {
        self.isTextInput = isTextInput
        self.fieldFrame = fieldFrame
        self.displayBounds = displayBounds
    }

    public static let none = AutoKeyboardFocus(isTextInput: false, fieldFrame: nil, displayBounds: nil)
}

/// State machine behind "focusing a text field automatically shows the virtual
/// keyboard". Kept in `TNTCore` so the manual-override rules can be asserted
/// without an AppKit run loop.
///
/// Rules:
/// - disabled → never acts;
/// - focus landing on a text input shows the keyboard, unless the user hid it
///   by hand while that same field was focused;
/// - leaving the field clears that suppression, so the next field behaves
///   normally again;
/// - a focus change to a non-text input hides the keyboard only when the user
///   asked for that, and only when this logic is what showed it.
public struct AutoKeyboardTrigger: Sendable {
    public var isEnabled: Bool {
        didSet { if !isEnabled { reset() } }
    }
    public var hidesOnFocusLoss: Bool
    /// The user closed the panel by hand while the auto logic had it open.
    public private(set) var isSuppressed = false
    /// Whether the keyboard currently visible was opened by this logic.
    public private(set) var autoShown = false
    public private(set) var lastFocus: AutoKeyboardFocus?

    public init(isEnabled: Bool = false, hidesOnFocusLoss: Bool = false) {
        self.isEnabled = isEnabled
        self.hidesOnFocusLoss = hidesOnFocusLoss
    }

    public mutating func reset() {
        isSuppressed = false
        autoShown = false
        lastFocus = nil
    }

    /// Records the user toggling the keyboard by hand. Hiding it while a text
    /// field is focused suppresses auto-show until the focus moves elsewhere;
    /// showing it by hand counts as the user taking over, so later auto-hides
    /// must not fight them.
    public mutating func noteManualVisibility(_ visible: Bool) {
        autoShown = false
        guard isEnabled else { return }
        if visible {
            isSuppressed = false
        } else if lastFocus?.isTextInput == true {
            isSuppressed = true
        }
    }

    /// Called whenever the focused element changes.
    public mutating func noteFocus(_ focus: AutoKeyboardFocus) -> AutoKeyboardDecision {
        let previous = lastFocus
        lastFocus = focus
        guard isEnabled else { return .none }

        if focus.isTextInput {
            // A manual hide while this field stayed focused must not be undone
            // by AX re-posting the same notification.
            if isSuppressed { return .none }
            if previous?.isTextInput == true, autoShown { return .none }
            autoShown = true
            return .show
        }

        isSuppressed = false
        if hidesOnFocusLoss, autoShown {
            autoShown = false
            return .hide
        }
        autoShown = false
        return .none
    }

    /// Called when the panel is closed for an unrelated reason (touch disabled,
    /// display change, …) so the state does not claim it is still shown.
    public mutating func noteExternallyHidden() {
        autoShown = false
        isSuppressed = false
    }
}

/// Which AX role counts as "this element accepts typing". Only the role is
/// inspected - never the field's content or value.
public enum AutoKeyboardFocusRoles {
    public static let textInputRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
        "AXSecureTextField", "AXWebArea",
    ]

    public static func isTextInputRole(_ role: String) -> Bool {
        textInputRoles.contains(role)
    }
}
