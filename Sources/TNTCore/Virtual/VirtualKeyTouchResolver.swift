import CoreGraphics
import Foundation

/// Pure decision engine for one touch on the virtual keyboard.
///
/// The controller feeds touch-down/move/up events plus the long-press timer
/// tick and gets back the actions to perform. All the iPhone-style interaction
/// lives here so it stays unit-testable without AppKit:
///
/// - Keys commit on **touch-up**, not touch-down (⌫ is the exception: it fires
///   immediately and repeats while held, like iOS).
/// - Sliding to another key re-targets the pending key, so drag typing works
///   without lifting the finger between letters.
/// - Holding the mode key (`123`/`#+=`/`ABC`) shows the target layer
///   temporarily; sliding onto a character there commits it and returns to the
///   original layer on release, while releasing on the mode key itself makes
///   the layer switch sticky.
/// - Holding a key with variants raises the popup; sliding selects a variant
///   chip and releasing commits it, releasing on the base cell types the base
///   key, releasing elsewhere cancels.
public struct VirtualKeyTouchResolver: Sendable {
    public enum Action: Equatable, Sendable {
        /// Highlight the key under the finger; nothing is typed yet.
        case pressStarted(VirtualKey)
        /// Clear the highlight; nothing was typed.
        case pressEnded
        /// Commit the key through `VirtualKeyboardState.press(_:at:)`.
        case commit(VirtualKey, TimeInterval)
        /// Commit the key, then switch back to the mode the touch started in
        /// (the hold-123 slide gesture).
        case commitAndRevertMode(VirtualKey, TimeInterval)
        /// ⌫ commits immediately on touch-down; the controller owns the repeat.
        case deleteStarted
        /// The finger left ⌫ (or lifted): stop the repeat.
        case deleteStopped
        /// Show a different layer while the finger stays down. `nil` returns
        /// the display to the state machine's mode.
        case tempLayer(VirtualKeyboardMode?)
        case popupShown(VirtualKeyPopup)
        case popupHidden
        /// Highlight a variant chip under the finger; `nil` selects the base.
        case popupHighlighted(Character?)
        case commitVariant(Character)
    }

    /// One in-flight touch. `key` is the key currently under the finger
    /// (`nil` when the finger is over dead space); `deleteFired` remembers
    /// that ⌫ already committed so re-entering it does not fire twice.
    /// `tempLayer` is the layer previewed while holding a mode key; the
    /// pressed mode key stays pinned, because the same screen position holds a
    /// different mode key in the previewed layer and must not re-target.
    struct Pressing: Equatable, Sendable {
        var key: VirtualKey?
        var tempLayer: VirtualKeyboardMode?
        var deleteFired = false
    }

    enum Phase: Equatable, Sendable {
        case idle
        case pressing(Pressing)
        case popup(VirtualKeyPopup, pendingKey: VirtualKey, highlighted: Character?)
    }

    /// How long a touch must hold before the variant popup appears.
    public static let longPressDuration: TimeInterval = 0.5

    /// The in-flight touch state. Internal: the controller drives everything
    /// through the event methods and their returned actions; tests read it via
    /// `@testable`.
    private(set) var phase: Phase = .idle

    public init() {}

    // MARK: - Events

    public mutating func touchDown(
        key: VirtualKey?,
        layout: VirtualKeyboardLayout,
        timestamp: TimeInterval
    ) -> [Action] {
        phase = .idle
        guard let key else { return [] }
        switch key {
        case .delete:
            phase = .pressing(Pressing(key: key, deleteFired: true))
            return [.pressStarted(key), .deleteStarted]
        case .mode(let target):
            // Holding the mode key previews the target layer, like iOS. The
            // key stays pinned: releasing on it switches the layer sticky,
            // sliding onto a character commits that character and reverts.
            phase = .pressing(Pressing(key: key, tempLayer: target))
            return [.tempLayer(target), .pressStarted(key)]
        default:
            phase = .pressing(Pressing(key: key))
            return [.pressStarted(key)]
        }
    }

    public mutating func touchMoved(
        to point: CGPoint,
        layout: VirtualKeyboardLayout
    ) -> [Action] {
        switch phase {
        case .idle:
            return []
        case .popup(let popup, let pendingKey, let highlighted):
            let hit = popup.hit(at: point)
            switch hit {
            case .variant(let character) where character != highlighted:
                phase = .popup(popup, pendingKey: pendingKey, highlighted: character)
                return [.popupHighlighted(character)]
            case .baseKey where highlighted != nil:
                phase = .popup(popup, pendingKey: pendingKey, highlighted: nil)
                return [.popupHighlighted(nil)]
            default:
                return []
            }
        case .pressing(var pressing):
            guard let newKey = effectiveLayout(for: pressing, base: layout).key(at: point) else {
                if pressing.key == nil { return [] }
                var actions: [Action] = []
                if pressing.deleteFired {
                    actions.append(.deleteStopped)
                    pressing.deleteFired = false
                } else {
                    actions.append(.pressEnded)
                }
                pressing.key = nil
                phase = .pressing(pressing)
                return actions
            }
            if pressing.tempLayer != nil, case .mode = newKey {
                // Inside a temp layer every other mode key is ignored — the
                // pressed mode key stays pinned to its sticky-switch meaning.
                return []
            }
            guard newKey != pressing.key else { return [] }
            var actions: [Action] = []
            if pressing.deleteFired {
                actions.append(.deleteStopped)
                pressing.deleteFired = false
            }
            if case .mode(let target) = newKey, pressing.tempLayer == nil {
                // Slid onto a mode key: preview that layer from now on.
                pressing.tempLayer = target
                actions.append(.tempLayer(target))
            }
            pressing.key = newKey
            phase = .pressing(pressing)
            actions.append(.pressStarted(newKey))
            return actions
        }
    }

    public mutating func touchUp(
        at point: CGPoint,
        layout: VirtualKeyboardLayout,
        timestamp: TimeInterval
    ) -> [Action] {
        let ending = phase
        phase = .idle
        switch ending {
        case .idle:
            return []
        case .popup(let popup, let pendingKey, _):
            switch popup.hit(at: point) {
            case .variant(let character):
                return [.popupHidden, .commitVariant(character)]
            case .baseKey:
                return [.popupHidden, .commit(pendingKey, timestamp)]
            case .none:
                return [.popupHidden, .pressEnded]
            }
        case .pressing(let pressing):
            guard let key = pressing.key else { return [.pressEnded] }
            if key == .delete && pressing.deleteFired {
                return [.deleteStopped]
            }
            if pressing.tempLayer != nil {
                if case .mode = key {
                    // Still on the pinned mode key: sticky layer switch.
                    return [.tempLayer(nil), .commit(key, timestamp)]
                }
                // Released on a character of the previewed layer: type it and
                // fall back to the mode the touch started in.
                return [.tempLayer(nil), .commitAndRevertMode(key, timestamp)]
            }
            return [.commit(key, timestamp)]
        }
    }

    /// The long-press timer fired while the finger is still down.
    public mutating func longPressFired(layout: VirtualKeyboardLayout) -> [Action] {
        guard case .pressing(let pressing) = phase, let key = pressing.key,
              pressing.tempLayer == nil, !pressing.deleteFired
        else { return [] }
        guard let frame = layout.frame(for: key),
              let base = baseCharacter(for: key, layout: layout),
              let variants = VirtualKeyVariants.variants(for: key)
        else { return [] }
        let casedVariants = VirtualKeyVariants.cased(
            variants,
            uppercase: layout.isCapsLocked != layout.isShifted
        )
        guard let popup = VirtualKeyPopup.build(
            keyFrame: frame,
            baseCharacter: base,
            variants: casedVariants,
            panelBounds: layout.bounds
        ) else { return [] }
        phase = .popup(popup, pendingKey: key, highlighted: nil)
        return [.popupShown(popup)]
    }

    /// Drops any in-flight touch without actions; used when the window loses
    /// the touch (panel hidden, cancellation).
    public mutating func cancel() -> [Action] {
        let ending = phase
        phase = .idle
        switch ending {
        case .pressing(let pressing) where pressing.deleteFired:
            return [.deleteStopped]
        case .popup:
            return [.popupHidden]
        default:
            return []
        }
    }

    // MARK: - Helpers

    /// While a temp layer is up, keys re-hit against the previewed layer.
    func effectiveLayout(
        for pressing: Pressing,
        base: VirtualKeyboardLayout
    ) -> VirtualKeyboardLayout {
        guard let target = pressing.tempLayer else { return base }
        return VirtualKeyboardLayout(
            bounds: base.bounds,
            mode: target,
            isShifted: false,
            isCapsLocked: false,
            modifiers: []
        )
    }

    func baseCharacter(for key: VirtualKey, layout: VirtualKeyboardLayout) -> Character? {
        switch key {
        case .letter(let character):
            let uppercase = layout.isCapsLocked != layout.isShifted
            let text = uppercase ? String(character).uppercased() : String(character)
            return text.first
        case .digit(let digit):
            return Character(String(digit))
        case .symbol(let symbol):
            return symbol.first
        default:
            return nil
        }
    }
}
