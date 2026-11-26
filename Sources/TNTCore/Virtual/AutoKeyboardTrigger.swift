import CoreGraphics

/// What the auto-show logic wants to happen on a focus or permission change.
public enum AutoKeyboardDecision: Equatable, Sendable {
    case none
    case show
    case hide
}

/// Identity of the focused accessibility element, independent of where it
/// happens to be on screen. Geometry is a poor identity: scrolling shifts a
/// field by a few points and AX does not always expose a frame at all, so
/// comparing frames both breaks suppression (a 3 pt scroll re-shows the
/// keyboard) and merges distinct fields that sit at the same place.
public struct AutoKeyboardFieldIdentity: Equatable, Sendable {
    /// Process that owns the element.
    public let pid: Int32
    /// AX role, so two elements in the same app never collide by hash alone.
    public let role: String
    /// `CFHash` of the `AXUIElement` — a handle for the element, not its frame.
    public let token: Int

    public init(pid: Int32, role: String, token: Int) {
        self.pid = pid
        self.role = role
        self.token = token
    }
}

/// A focus snapshot the trigger reasons about.
public struct AutoKeyboardFocus: Equatable, Sendable {
    /// True when the focused element accepts typed text.
    public let isTextInput: Bool
    /// The field's frame in Quartz coordinates, when AX exposed one.
    public let fieldFrame: CGRect?
    /// The display the field lives on.
    public let displayBounds: CGRect?
    /// Stable identity of the focused element, when the AX layer could read one.
    public let identity: AutoKeyboardFieldIdentity?

    public init(
        isTextInput: Bool,
        fieldFrame: CGRect?,
        displayBounds: CGRect?,
        identity: AutoKeyboardFieldIdentity? = nil
    ) {
        self.isTextInput = isTextInput
        self.fieldFrame = fieldFrame
        self.displayBounds = displayBounds
        self.identity = identity
    }

    public static let none = AutoKeyboardFocus(isTextInput: false, fieldFrame: nil, displayBounds: nil)

    /// True when both snapshots point at the same input element.
    ///
    /// Identity first: when both sides carry one, only an exact match counts, so
    /// a scroll inside the field keeps the previous decision while a genuinely
    /// different field does not. When identity is unavailable on either side the
    /// answer is conservatively "same" — the two snapshots cannot be told apart,
    /// and wrongly re-showing (which also releases the user's touch) is worse
    /// than keeping a keyboard up or staying suppressed.
    public func isSameField(as other: AutoKeyboardFocus) -> Bool {
        if let lhs = identity, let rhs = other.identity {
            return lhs == rhs
        }
        return true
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
        guard isEnabled else { return }
        // A drag is a placement decision regardless of what is focused: if a text
        // field happens to gain focus later, the panel must not be moved out from
        // under the user's chosen spot.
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
            // theirs, so the auto logic must not fight them on this field. This
            // holds whether or not a text field happens to be focused right now
            // — "the user put it there" is not conditional on focus, and tying it
            // to focus silently dropped the placement when the panel was opened
            // while nothing was focused.
            isSuppressed = false
            isUserPositioned = true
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
            let previousWasTextInput = previous?.isTextInput == true
            let movedToAnotherField = previousWasTextInput && previous?.isSameField(as: focus) == false
            if movedToAnotherField {
                // Focus really moved to a different element: the overrides that
                // applied to the old one no longer hold, and the new field is
                // allowed to be auto-placed again.
                isUserPositioned = false
                isSuppressed = false
                autoShown = false
            }
            // A manual hide while this field stayed focused must not be undone
            // by AX re-posting the same notification.
            if isSuppressed { return .none }
            // The user placed the panel by hand (possibly before this field got
            // focus): leave it exactly where it is, including its size.
            if isUserPositioned { return .none }
            // This logic already put it up for this same field.
            if autoShown { return .none }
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
