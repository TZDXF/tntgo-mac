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

    /// True when both snapshots point at the same input box. A caret moving
    /// inside one field changes the frame by a point or two, so the comparison
    /// is tolerant; a genuinely different field differs by far more.
    public func isSameField(as other: AutoKeyboardFocus) -> Bool {
        guard let lhs = fieldFrame, let rhs = other.fieldFrame else { return false }
        let tolerance: CGFloat = 2
        return abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }
}

/// State machine behind "focusing a text field automatically shows the virtual
/// keyboard". Kept in `TNTCore` so the manual-override rules can be asserted
/// without an AppKit run loop.
///
/// Rules:
/// - disabled → never acts;
/// - focus landing on a text input shows the keyboard, unless the user hid it
///   by hand while that same field was focused;
/// - if the user opened or moved the keyboard by hand while this field is
///   focused, the auto logic stays out of the way: no re-show, no re-placement,
///   until the focus really leaves that field;
/// - leaving the field clears both overrides, so the next field behaves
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
    /// The user put the keyboard where it is: opened it by hand, or dragged /
    /// resized it while this field was focused. The auto logic must not move it
    /// until the focus leaves, or a hand-placed panel would jump back.
    public private(set) var isUserPositioned = false
    public private(set) var lastFocus: AutoKeyboardFocus?

    public init(isEnabled: Bool = false, hidesOnFocusLoss: Bool = false) {
        self.isEnabled = isEnabled
        self.hidesOnFocusLoss = hidesOnFocusLoss
    }

    public mutating func reset() {
        isSuppressed = false
        autoShown = false
        isUserPositioned = false
        lastFocus = nil
    }

    /// Records that the user dragged or resized the keyboard panel. While a text
    /// field is focused this marks the placement as theirs, so the next probe
    /// neither re-shows nor re-positions it.
    public mutating func noteUserMovedKeyboard() {
        guard isEnabled, lastFocus?.isTextInput == true else { return }
        isUserPositioned = true
        autoShown = false
    }

    /// Records the user toggling the keyboard by hand. Hiding it while a text
    /// field is focused suppresses auto-show until the focus moves elsewhere;
    /// showing it by hand counts as the user taking over, so later auto-hides
    /// must not fight them.
    public mutating func noteManualVisibility(_ visible: Bool) {
        autoShown = false
        guard isEnabled else { return }
        if visible {
            // The user opened it themselves: the size and place they choose are
            // theirs, so the auto logic must not fight them on this field.
            isSuppressed = false
            if lastFocus?.isTextInput == true { isUserPositioned = true }
        } else if lastFocus?.isTextInput == true {
            isSuppressed = true
            isUserPositioned = false
        }
    }

    /// Called whenever the focused element changes.
    public mutating func noteFocus(_ focus: AutoKeyboardFocus) -> AutoKeyboardDecision {
        let previous = lastFocus
        lastFocus = focus
        guard isEnabled else { return .none }

        if focus.isTextInput {
            let stayedOnSameField = previous?.isTextInput == true && previous?.isSameField(as: focus) == true
            if !stayedOnSameField {
                // Focus really moved (another text field counts as a move): the
                // overrides applied to the old field no longer hold.
                isUserPositioned = false
                isSuppressed = false
            }
            // A manual hide while this field stayed focused must not be undone
            // by AX re-posting the same notification.
            if isSuppressed { return .none }
            // The user placed the panel on this field by hand: leave it exactly
            // where it is, including its size.
            if stayedOnSameField, isUserPositioned { return .none }
            if stayedOnSameField, autoShown { _ = focus; return .none }
            autoShown = true
            return .show
        }

        isSuppressed = false
        isUserPositioned = false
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
        isUserPositioned = false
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
