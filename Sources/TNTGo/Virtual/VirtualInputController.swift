import AppKit
import CoreGraphics
import Foundation
import TNTCore

/// Owns the floating touch origin and keyboard: window lifetime, keyboard drag
/// and resize handling, pointer/keyboard event generation and frame persistence.
///
/// Panel keys and pointer gestures are driven by TNT go touches; keyboard
/// chrome additionally accepts mouse hide/drag events. `AppModel` maps each
/// touchscreen contact into global Quartz coordinates and hands the ones that
/// land on a panel to this controller instead of the touch gesture engine.
@MainActor
final class VirtualInputController {
    var onPointerAction: (VirtualPointerAction) -> Void = { _ in }
    var onKeyStroke: (VirtualKeyStroke) -> Void = { _ in }
    /// Display bounds in Quartz coordinates that the panels stay inside. They
    /// must be reachable by the touchscreen, so this is the touch target
    /// display rather than the union of every display.
    var placementBounds: () -> CGRect = { .null }
    /// The user dragged or resized a panel by hand. The auto-show logic uses
    /// this to stop re-positioning a keyboard the user has placed themselves,
    /// and the frame is then theirs to persist.
    var onUserMovedPanels: (VirtualPanelKind) -> Void = { _ in }
    /// The keyboard's own hide button goes through `AppModel` so the menu,
    /// settings toggle, auto-show suppression and touch capture stay in sync.
    var onKeyboardHideRequest: () -> Void = {}

    private(set) var trackpadVisible = false
    private(set) var keyboardVisible = false

    private var trackpadWindow: VirtualPanelWindow?
    private var keyboardWindow: VirtualPanelWindow?
    private var trackpadView: VirtualTrackpadView?
    private var keyboardView: VirtualKeyboardView?

    private var trackpadEngine = VirtualTrackpadEngine()
    private var keyboardState = VirtualKeyboardState()
    /// Decides the iPhone-style touch flow (commit on release, slide
    /// re-targeting, hold-123 temp layer, long-press popups).
    private var keyTouch = VirtualKeyTouchResolver()
    private var activeTouch: ActiveTouch?
    /// The origin's normal shelf position while a contact temporarily moves it
    /// under the finger. Restored on release without changing the saved layout.
    private var trackpadRestingFrame: CGRect?
    private var deleteRepeatTimer: Timer?
    private var deleteRepeatArmed = false
    private var trackpadTimer: Timer?
    /// Input-method candidates mirrored into the keyboard's top bar. Empty
    /// while nothing is composing; the reader keeps this fresh (see M4 wiring).
    var candidates: [String] = [] {
        didSet { keyboardView?.candidates = candidates }
    }
    /// Whether the system input method is currently composing. Gates the
    /// double-space period shortcut so a candidate-committing space never
    /// becomes a stray punctuation stroke.
    var isIMEComposing = false
    /// Last plain 空格 commit, for the double-tap period shortcut.
    private var lastPlainSpaceAt: TimeInterval?
    /// Window order back to front. Kept in sync with the panels actually shown
    /// so hit testing agrees with what the user sees on top.
    private var zOrder: [VirtualPanelKind] = []

    private let defaults = UserDefaults.standard

    private struct ActiveTouch {
        let panel: VirtualPanelKind
        let id: UInt8
        /// Last position **inside the panel window**, in the panel's local
        /// coordinates. Used by the pointer surface (`trackpadEngine.move(to:)`).
        /// The origin moves at touch begin/end, but stays fixed during the stroke.
        var lastPoint: CGPoint
        /// Last position **on screen**, in Quartz global coordinates. Drag and resize
        /// deltas are derived from this, never from `lastPoint`: the window frame
        /// moves with every step of a drag, so a local delta would be measured
        /// against an origin that just moved and would come out at half speed
        /// (one step moving, the next not).
        var lastGlobalPoint: CGPoint
        var zone: VirtualPanelZone
    }

    // MARK: - Visibility

    func setTrackpadVisible(_ visible: Bool) {
        guard visible != trackpadVisible else { return }
        trackpadVisible = visible
        if visible {
            makeTrackpadWindow()
            trackpadWindow?.show()
            raise(.trackpad)
        } else {
            endActiveTouch()
            trackpadEngine.reset()
            trackpadView?.interaction = .idle
            trackpadView?.contactOffset = .zero
            trackpadWindow?.hide()
        }
        saveVisibility()
    }

    func setKeyboardVisible(_ visible: Bool) {
        setKeyboardVisible(visible, frame: nil)
    }

    /// Shows the keyboard, optionally moving it to `frame` first (used by the
    /// auto-show path, which places the panel under the focused text field).
    /// A nil frame keeps the stored/default position.
    func setKeyboardVisible(_ visible: Bool, frame: CGRect?) {
        if visible, let frame {
            pendingKeyboardFrame = frame
        }
        guard visible != keyboardVisible else {
            if visible, frame != nil { applyPendingKeyboardFrame() }
            return
        }
        keyboardVisible = visible
        if visible {
            if frame == nil {
                // Shown without a solver frame: this is the user opening it, so
                // the frame it opens at is theirs. A leftover auto-shrunk frame
                // is NOT their size: read their own stored frame (or the
                // default) right now, in case it changed since the auto show.
                dropAutoPlacedKeyboardFrame()
                keyboardFrameIsAutoPlaced = false
            }
            makeKeyboardWindow()
            applyPendingKeyboardFrame()
            keyboardWindow?.show()
            raise(.keyboard)
        } else {
            endActiveTouch()
            keyboardWindow?.hide()
            // Put the window back to the user's own frame while it is hidden:
            // a solver-shrunk frame must never survive a hide, or the next
            // manual open / relaunch could inherit a size the user never chose.
            dropAutoPlacedKeyboardFrame()
        }
        saveVisibility()
    }

    /// Throws away a solver-placed frame: the panel goes back to the user's own
    /// stored size/position (or the default), and the flag is cleared so a later
    /// manual show cannot inherit an auto-shrunk size.
    private func dropAutoPlacedKeyboardFrame() {
        guard keyboardFrameIsAutoPlaced else { return }
        keyboardFrameIsAutoPlaced = false
        // The window may not exist yet on the first show after launch; in that
        // case `makeKeyboardWindow` reads the same stored frame itself.
        guard let window = keyboardWindow else { return }
        window.setFrame(storedFrame(for: .keyboard) ?? defaultFrame(for: .keyboard))
    }

    /// The keyboard frame currently on screen, or `.zero` when hidden.
    var keyboardFrame: CGRect { keyboardWindow?.frame ?? .zero }

    /// The size the user prefers: the frame they last placed, or the default.
    /// The auto-popup solver works from this so an auto-shrunk panel cannot
    /// shrink itself further on the next field.
    var preferredKeyboardSize: CGSize {
        (storedFrame(for: .keyboard) ?? defaultFrame(for: .keyboard)).size
    }

    /// Position the keyboard is asked to occupy the next time it is shown.
    private var pendingKeyboardFrame: CGRect?

    /// The frame currently on screen came from the auto-popup solver (which may
    /// shrink the panel below the manual minimum), so it must not be persisted:
    /// restoring it would grow the height back to the minimum and push the
    /// bottom edge off-screen. Only a frame the user dragged/resized is saved.
    private var keyboardFrameIsAutoPlaced = false

    private func applyPendingKeyboardFrame() {
        guard let frame = pendingKeyboardFrame else { return }
        pendingKeyboardFrame = nil
        guard let window = keyboardWindow else { return }
        // Keep the fixed aspect ratio: the placement decided the height, the
        // width must follow it or the key grid would distort. The height is NOT
        // clamped back up to `minimumHeight`: the auto-placement deliberately
        // shrinks below the manual minimum to keep clear of the focused field,
        // and re-clamping here would undo that and cover the caret again.
        //
        // The width, not the floor, is the last word: a display narrower than
        // `shrinkFloorHeight * aspectRatio` cannot hold the panel at the floor,
        // and letting the floor lift the height again would push the right edge
        // off-screen (320 / 360 pt wide displays overflow by 48 / 8 pt).
        window.setFrame(AutoKeyboardPlacement.fittedToDisplay(
            frame: frame,
            aspectRatio: VirtualKeyboardLayout.aspectRatio,
            bounds: placementBounds()
        ))
        keyboardFrameIsAutoPlaced = true
    }

    func restoreVisibility() {
        let trackpad = defaults.bool(forKey: Keys.trackpadVisible)
        let keyboard = defaults.bool(forKey: Keys.keyboardVisible)
        // The panels are shown in a deliberate order (trackpad first, keyboard
        // on top) rather than replaying save order, so the keyboard is always
        // reachable even when the panels overlap.
        setTrackpadVisible(trackpad)
        setKeyboardVisible(keyboard)
    }

    func hideAll() {
        trackpadVisible = false
        keyboardVisible = false
        zOrder.removeAll()
        endActiveTouch()
        trackpadEngine.reset()
        trackpadView?.interaction = .idle
        trackpadView?.contactOffset = .zero
        trackpadWindow?.hide()
        keyboardWindow?.hide()
        // Leaving the panels hidden on shutdown/touch-off: put the keyboard back
        // to the user's own frame so the next session cannot inherit a
        // solver-shrunk one (the window survives, so clearing the flag alone
        // would leave the shrunk frame on screen next time).
        dropAutoPlacedKeyboardFrame()
    }

    // MARK: - Hit testing

    /// Panels in hit-test order: the most recently shown panel is on top.
    var panelFrames: [VirtualPanelFrame] {
        var frames: [VirtualPanelFrame] = []
        for kind in zOrder {
            switch kind {
            case .trackpad:
                guard trackpadVisible, let trackpadWindow else { continue }
                frames.append(VirtualPanelFrame(kind: .trackpad, frame: trackpadWindow.frame))
            case .keyboard:
                guard keyboardVisible, let keyboardWindow else { continue }
                frames.append(VirtualPanelFrame(kind: .keyboard, frame: keyboardWindow.frame))
            }
        }
        return frames
    }

    func panel(at point: InputPoint) -> VirtualPanelKind? {
        VirtualPanelHitTesting(frames: panelFrames).panel(at: point.cgPoint)
    }

    /// Moves a panel that ended up outside the current display layout.
    func clampToVisibleBounds() {
        let bounds = placementBounds()
        guard !bounds.isNull, !bounds.isEmpty else { return }
        for window in [trackpadWindow, keyboardWindow].compactMap({ $0 }) {
            if window.kind == .trackpad {
                let frame = defaultFrame(for: .trackpad)
                if activeTouch?.panel == .trackpad {
                    trackpadRestingFrame = frame
                } else {
                    window.setFrame(frame)
                }
                continue
            }
            var frame = window.frame
            if let clamped = VirtualPanelResize.clampedToVisible(frame: frame, visibleBounds: bounds) {
                window.setFrame(clamped)
            }
        }
    }

    /// Puts both panels back at their default size and shelf position, discarding
    /// any stored drag/resize state.
    func resetFrames() {
        endActiveTouch()
        defaults.removeObject(forKey: Keys.trackpadFrame)
        defaults.removeObject(forKey: Keys.keyboardFrame)
        if trackpadWindow != nil { trackpadWindow?.hide(); trackpadWindow = nil; trackpadView = nil }
        if keyboardWindow != nil { keyboardWindow?.hide(); keyboardWindow = nil; keyboardView = nil }
        keyboardFrameIsAutoPlaced = false
        trackpadEngine.reset()
        trackpadView?.interaction = .idle
        trackpadView?.contactOffset = .zero
        if trackpadVisible { makeTrackpadWindow(); trackpadWindow?.show() }
        if keyboardVisible { makeKeyboardWindow(); keyboardWindow?.show() }
        zOrder = [.trackpad, .keyboard]
    }

    // MARK: - Touch driving

    func beginTouch(id: UInt8, panel: VirtualPanelKind, at point: InputPoint) {
        raise(panel)
        let window = window(for: panel)
        switch panel {
        case .trackpad:
            if let window {
                trackpadRestingFrame = window.frame
                let layout = trackpadView?.layout ?? VirtualTrackpadLayout(
                    bounds: CGRect(origin: .zero, size: window.frame.size)
                )
                window.setFrame(layout.frame(centeredAt: point.cgPoint))
            }
            let local = localPoint(point.cgPoint, in: window)
            let zone = trackpadView?.layout.zone(at: local) ?? .none
            activeTouch = ActiveTouch(panel: panel, id: id, lastPoint: local, lastGlobalPoint: point.cgPoint, zone: zone)
            emitTrackpadActions(trackpadEngine.begin(
                zone: zone,
                at: local,
                timestamp: ProcessInfo.processInfo.systemUptime
            ))
            startTrackpadTimer()
        case .keyboard:
            let local = localPoint(point.cgPoint, in: window)
            let layout = keyboardView?.layout
            if layout?.hideButtonRect.contains(local) == true {
                onKeyboardHideRequest()
            } else if layout?.bottomGripRect.contains(local) == true {
                activeTouch = ActiveTouch(panel: panel, id: id, lastPoint: local, lastGlobalPoint: point.cgPoint, zone: .resizeBottom)
            } else if layout?.handleRect.contains(local) == true {
                activeTouch = ActiveTouch(panel: panel, id: id, lastPoint: local, lastGlobalPoint: point.cgPoint, zone: .handle)
            } else {
                activeTouch = ActiveTouch(panel: panel, id: id, lastPoint: local, lastGlobalPoint: point.cgPoint, zone: .none)
                guard let layout = currentKeyboardLayout() else { return }
                // Candidate chips shadow the drag strip while composing; a tap
                // on one posts the matching digit immediately.
                if let chip = layout.candidateChip(at: local, candidates: candidates) {
                    selectCandidate(chip)
                    activeTouch = nil
                    return
                }
                applyKeyActions(keyTouch.touchDown(
                    key: layout.key(at: local),
                    layout: layout,
                    timestamp: ProcessInfo.processInfo.systemUptime
                ))
            }
        }
    }

    func continueTouch(id: UInt8, at point: InputPoint) {
        guard var touch = activeTouch, touch.id == id else { return }
        let window = window(for: touch.panel)
        let local = localPoint(point.cgPoint, in: window)
        // Chrome drags/resizes move the window under the finger, so their delta
        // must come from the contact's global movement: `lastPoint` is re-based
        // against a frame that just moved, which halves the travel (one step
        // moving, the next not). See `VirtualPanelDragDelta`.
        let delta = VirtualPanelDragDelta.between(touch.lastGlobalPoint, point.cgPoint)
        touch.lastPoint = local
        touch.lastGlobalPoint = point.cgPoint
        activeTouch = touch
        guard delta != .zero, let window else { return }

        switch touch.panel {
        case .trackpad:
            emitTrackpadActions(trackpadEngine.move(to: local))

        case .keyboard:
            switch touch.zone {
            case .handle:
                moveKeyboard(by: delta)
            case .resizeBottom:
                // The floor depends on where the panel started: an auto-shrunk
                // panel must grow from its own height instead of jumping back to
                // the manual minimum on the first pixel of drag.
                let startHeight = window.frame.height
                let floor = max(
                    AutoKeyboardPlacement.shrinkFloorHeight,
                    min(startHeight, VirtualKeyboardLayout.minimumHeight)
                )
                let resized = VirtualPanelResize.proportionalFromBottomClamped(
                    frame: window.frame,
                    deltaHeight: delta.height,
                    aspectRatio: VirtualKeyboardLayout.aspectRatio,
                    minimumHeight: floor,
                    // The panel grows from a fixed top-left corner, so the bottom
                    // edge and then the width are the only clamps. The width cap
                    // wins over the floor here too, for the same reason as the
                    // auto-placement guard: a display narrower than 360 pt would
                    // otherwise hang the right edge off-screen.
                    visibleBounds: placementBounds()
                )
                window.setFrame(resized)
                keyboardFrameIsAutoPlaced = false
                onUserMovedPanels(.keyboard)
            case .resizeLeft, .resizeRight, .move, .leftButton, .rightButton:
                break
            case .none:
                // Slide re-targeting / popup chip selection while the finger
                // moves over the key area.
                if let layout = currentKeyboardLayout() {
                    applyKeyActions(keyTouch.touchMoved(to: local, layout: layout))
                }
            }
        }
    }

    func secondaryTouch() {
        guard activeTouch?.panel == .trackpad else { return }
        emitTrackpadActions(trackpadEngine.secondaryTouch())
    }

    func secondaryTouchEnded() {
        guard activeTouch?.panel == .trackpad else { return }
        trackpadEngine.secondaryTouchEnded()
    }

    func endTouch(id: UInt8) {
        guard let touch = activeTouch, touch.id == id else { return }
        stopDeleteRepeat()
        switch touch.panel {
        case .trackpad:
            stopTrackpadTimer()
            emitTrackpadActions(trackpadEngine.end(timestamp: ProcessInfo.processInfo.systemUptime))
            restoreTrackpadOrigin()
        case .keyboard:
            // Commit on release (or cancel) through the resolver; the touch-up
            // actions own the highlight and the delete-repeat state.
            if let layout = currentKeyboardLayout() {
                applyKeyActions(keyTouch.touchUp(
                    at: touch.lastPoint,
                    layout: layout,
                    timestamp: ProcessInfo.processInfo.systemUptime
                ))
            } else {
                stopDeleteRepeat()
                keyboardView?.pressedKey = nil
            }
            persistKeyboardFrame()
        }
        activeTouch = nil
    }

    private func restoreTrackpadOrigin() {
        guard let frame = trackpadRestingFrame else { return }
        trackpadRestingFrame = nil
        trackpadWindow?.setFrame(frame)
    }

    private func emitTrackpadActions(_ actions: [VirtualPointerAction]) {
        trackpadView?.interaction = trackpadEngine.interaction
        trackpadView?.contactOffset = trackpadEngine.contactOffset
        for action in actions { onPointerAction(action) }
    }

    private func startTrackpadTimer() {
        stopTrackpadTimer()
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activeTouch?.panel == .trackpad else { return }
                self.emitTrackpadActions(
                    self.trackpadEngine.tick(timestamp: ProcessInfo.processInfo.systemUptime)
                )
            }
        }
        trackpadTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopTrackpadTimer() {
        trackpadTimer?.invalidate()
        trackpadTimer = nil
    }

    private func endActiveTouch() {
        guard let touch = activeTouch else { return }
        endTouch(id: touch.id)
    }

    // MARK: - Keyboard

    /// The state-truth layout the resolver reasons about. It always reflects
    /// `keyboardState`; the temp-layer preview lives only in the view.
    private func currentKeyboardLayout() -> VirtualKeyboardLayout? {
        guard let window = keyboardWindow else { return nil }
        return VirtualKeyboardLayout(
            bounds: CGRect(origin: .zero, size: window.frame.size),
            mode: keyboardState.mode,
            isShifted: keyboardState.isShifted,
            isCapsLocked: keyboardState.isCapsLocked,
            modifiers: keyboardState.modifiers,
            lastArmedModifierSide: keyboardState.lastArmedModifierSide
        )
    }

    private func applyKeyActions(_ actions: [VirtualKeyTouchResolver.Action]) {
        for action in actions {
            switch action {
            case .pressStarted(let key):
                keyboardView?.pressedKey = key
                armLongPressTimer()
            case .pressEnded:
                disarmLongPressTimer()
                keyboardView?.pressedKey = nil
            case .commit(let key, let timestamp):
                disarmLongPressTimer()
                commitKey(key, at: timestamp)
            case .commitAndRevertMode(let key, let timestamp):
                // The temp layer is display-only — the state machine never left
                // its mode, so "revert" is the display flip already covered by
                // the paired `.tempLayer(nil)` action.
                disarmLongPressTimer()
                commitKey(key, at: timestamp)
            case .deleteStarted:
                disarmLongPressTimer()
                keyboardView?.pressedKey = .delete
                if let stroke = keyboardState.press(.delete) {
                    applyKeyboardState()
                    onKeyStroke(stroke)
                    // Repeats carry the flags the first deletion went out with
                    // (⌘+⌫ keeps deleting with ⌘ held).
                    if case .key(_, let flags) = stroke {
                        startDeleteRepeat(flags: flags)
                    }
                }
            case .deleteStopped:
                disarmLongPressTimer()
                stopDeleteRepeat()
            case .tempLayer(let mode):
                keyboardView?.displayModeOverride = mode
            case .popupShown(let popup):
                disarmLongPressTimer()
                keyboardView?.activePopup = popup
            case .popupHidden:
                disarmLongPressTimer()
                keyboardView?.activePopup = nil
                keyboardView?.popupHighlighted = nil
            case .popupHighlighted(let character):
                keyboardView?.popupHighlighted = character
            case .commitVariant(let character):
                disarmLongPressTimer()
                keyboardView?.pressedKey = nil
                onKeyStroke(.text(String(character)))
            }
        }
    }

    /// One committed key. State-only keys flash instead of typing; a plain
    /// second 空格 inside the shortcut window becomes ". " like on the iPhone.
    private func commitKey(_ key: VirtualKey, at timestamp: TimeInterval) {
        keyboardView?.pressedKey = nil
        guard let stroke = keyboardState.press(key, at: timestamp) else {
            applyKeyboardState()
            flashKey(key)
            return
        }
        applyKeyboardState()
        if case .key(VirtualKeyCode.space, let flags) = stroke {
            if flags.isEmpty && !isIMEComposing
                && VirtualSpaceShortcut.shouldTypePeriod(lastSpaceAt: lastPlainSpaceAt, at: timestamp) {
                lastPlainSpaceAt = nil
                onKeyStroke(.text(". "))
                return
            }
            if flags.isEmpty { lastPlainSpaceAt = timestamp }
        } else if case .key = stroke {
            lastPlainSpaceAt = nil
        }
        onKeyStroke(stroke)
    }

    /// Taps candidate chip `index` → posts digit key `index + 1`, which the
    /// composing input method consumes to commit that candidate — the same
    /// path a physical keyboard's number selection takes.
    private func selectCandidate(_ index: Int) {
        let digit = index + 1
        guard let code = VirtualKeyCode.forCharacter(Character(String(digit))) else { return }
        onKeyStroke(.key(code, []))
    }

    private var longPressTimer: Timer?

    /// Rearmed on every highlight change, so sliding between keys restarts
    /// the hold clock like iOS does.
    private func armLongPressTimer() {
        disarmLongPressTimer()
        let timer = Timer(
            timeInterval: VirtualKeyTouchResolver.longPressDuration,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeTouch?.panel == .keyboard,
                      self.activeTouch?.zone == .none
                else { return }
                if let layout = self.currentKeyboardLayout() {
                    self.applyKeyActions(self.keyTouch.longPressFired(layout: layout))
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        longPressTimer = timer
    }

    private func disarmLongPressTimer() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    private func applyKeyboardState() {
        keyboardView?.mode = keyboardState.mode
        keyboardView?.isShifted = keyboardState.isShifted
        keyboardView?.isCapsLocked = keyboardState.isCapsLocked
        keyboardView?.modifiers = keyboardState.modifiers
        keyboardView?.lastArmedModifierSide = keyboardState.lastArmedModifierSide
    }

    /// State-only keys briefly show as pressed even though no text is typed.
    private func flashKey(_ key: VirtualKey) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            if self?.keyboardView?.pressedKey == key {
                self?.keyboardView?.pressedKey = nil
            }
        }
    }

    /// iOS-style ⌫ hold: a short pause after the first deletion, then a steady
    /// repeat until the finger leaves the key or lifts (`deleteStopped`).
    private func startDeleteRepeat(flags: VirtualModifiers) {
        stopDeleteRepeat()
        deleteRepeatArmed = true
        let delay = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.deleteRepeatArmed else { return }
                self.onKeyStroke(.key(VirtualKeyCode.delete, flags))
                let repeatTimer = Timer(timeInterval: 0.12, repeats: true) { _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.deleteRepeatArmed else { return }
                        self.onKeyStroke(.key(VirtualKeyCode.delete, flags))
                    }
                }
                RunLoop.main.add(repeatTimer, forMode: .common)
                self.deleteRepeatTimer = repeatTimer
            }
        }
        RunLoop.main.add(delay, forMode: .common)
        deleteRepeatTimer = delay
    }

    private func stopDeleteRepeat() {
        deleteRepeatArmed = false
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
    }

    private func moveKeyboard(by delta: CGSize) {
        guard let keyboardWindow else { return }
        keyboardWindow.setFrame(VirtualPanelResize.dragged(
            frame: keyboardWindow.frame,
            delta: delta,
            handleHeight: VirtualKeyboardLayout.handleHeight,
            visibleBounds: placementBounds()
        ))
        keyboardFrameIsAutoPlaced = false
        onUserMovedPanels(.keyboard)
    }

    // MARK: - Windows

    private func makeTrackpadWindow() {
        guard trackpadWindow == nil else { return }
        // The origin has no resize chrome and always returns to its bottom-right
        // shelf. Ignore frames persisted by the old resizable trackpad panel.
        defaults.removeObject(forKey: Keys.trackpadFrame)
        let frame = defaultFrame(for: .trackpad)
        let view = VirtualTrackpadView(frame: CGRect(origin: .zero, size: frame.size))
        let window = VirtualPanelWindow(kind: .trackpad, frame: frame, contentView: view)
        trackpadView = view
        trackpadWindow = window
        window.show()
    }

    private func makeKeyboardWindow() {
        guard keyboardWindow == nil else { return }
        let frame = storedFrame(for: .keyboard) ?? defaultFrame(for: .keyboard)
        let view = VirtualKeyboardView(frame: CGRect(origin: .zero, size: frame.size))
        view.mode = keyboardState.mode
        view.isShifted = keyboardState.isShifted
        view.isCapsLocked = keyboardState.isCapsLocked
        view.modifiers = keyboardState.modifiers
        view.lastArmedModifierSide = keyboardState.lastArmedModifierSide
        view.onHide = { [weak self] in self?.onKeyboardHideRequest() }
        view.onDrag = { [weak self] delta in self?.moveKeyboard(by: delta) }
        view.onDragEnd = { [weak self] in self?.persistKeyboardFrame() }
        view.onSelectCandidate = { [weak self] index in self?.selectCandidate(index) }
        let window = VirtualPanelWindow(kind: .keyboard, frame: frame, contentView: view)
        keyboardView = view
        keyboardWindow = window
        window.show()
    }

    private func window(for panel: VirtualPanelKind) -> VirtualPanelWindow? {
        panel == .trackpad ? trackpadWindow : keyboardWindow
    }

    /// Puts the panel on top visually and in hit-test order, so what the user
    /// sees on top is what receives the touch.
    private func raise(_ panel: VirtualPanelKind) {
        zOrder.removeAll { $0 == panel }
        zOrder.append(panel)
        window(for: panel)?.bringToFront()
    }

    private func localPoint(_ point: CGPoint, in window: VirtualPanelWindow?) -> CGPoint {
        guard let window else { return point }
        // Panel views are flipped, so their local origin is the top-left corner
        // of the frame, which is exactly Quartz's y-down convention.
        return CGPoint(x: point.x - window.frame.minX, y: point.y - window.frame.minY)
    }

    private func defaultFrame(for panel: VirtualPanelKind) -> CGRect {
        let bounds = placementBounds()
        let anchor = bounds.isNull || bounds.isEmpty
            ? CGDisplayBounds(CGMainDisplayID())
            : bounds
        return VirtualPanelPlacement.defaultFrame(kind: panel, anchor: anchor)
    }

    private func storedFrame(for panel: VirtualPanelKind) -> CGRect? {
        guard panel == .keyboard,
              defaults.integer(forKey: Keys.keyboardFrameVersion) == Keys.currentKeyboardFrameVersion,
              let string = defaults.string(forKey: Keys.keyboardFrame) else {
            return nil
        }
        let rect = NSRectFromString(string)
        guard rect.width >= 40, rect.height >= 40 else { return nil }
        let height = max(VirtualKeyboardLayout.minimumHeight, rect.height)
        // Growing the height keeps the origin, which can push the bottom edge
        // past the display; pull the whole panel back inside.
        return VirtualPanelResize.sanitizedForRestore(
            frame: CGRect(
                x: rect.minX,
                y: rect.minY,
                width: height * VirtualKeyboardLayout.aspectRatio,
                height: height
            ),
            minimumSize: CGSize(width: VirtualKeyboardLayout.minimumHeight * VirtualKeyboardLayout.aspectRatio,
                                height: VirtualKeyboardLayout.minimumHeight),
            visibleBounds: placementBounds()
        )
    }

    private func persistKeyboardFrame() {
        // An auto-placed frame is deliberately allowed to be smaller than the
        // manual minimum; saving it would come back grown and off-screen, so it
        // is never written. Only a frame the user placed is theirs to keep.
        guard !keyboardFrameIsAutoPlaced else { return }
        guard let frame = keyboardWindow?.frame else { return }
        defaults.set(NSStringFromRect(frame), forKey: Keys.keyboardFrame)
        defaults.set(Keys.currentKeyboardFrameVersion, forKey: Keys.keyboardFrameVersion)
    }

    private func saveVisibility() {
        defaults.set(trackpadVisible, forKey: Keys.trackpadVisible)
        defaults.set(keyboardVisible, forKey: Keys.keyboardVisible)
    }

    private enum Keys {
        // Ignore frames from earlier layouts once so the iPhone-grid default
        // takes effect on existing installs. New manual resizes keep persisting.
        static let currentKeyboardFrameVersion = 4
        static let keyboardFrameVersion = "virtualKeyboardFrameVersion"
        static let trackpadVisible = "virtualTrackpadVisible"
        static let keyboardVisible = "virtualKeyboardVisible"
        static let trackpadFrame = "virtualTrackpadFrame"
        static let keyboardFrame = "virtualKeyboardFrame"
    }
}
