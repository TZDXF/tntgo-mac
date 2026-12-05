import AppKit
import CoreGraphics
import Foundation
import TNTCore

/// Owns the floating touch origin: window lifetime, drag/reposition handling,
/// pointer event generation and frame persistence.
///
/// The origin is driven by TNT go touches; `AppModel` maps each touchscreen
/// contact into global Quartz coordinates and hands the ones that land inside
/// the origin's hit area to this controller. The on-screen keyboard is the
/// system Accessibility Keyboard, owned by `SystemKeyboardController`.
@MainActor
final class VirtualInputController {
    var onPointerAction: (VirtualPointerAction) -> Void = { _ in }
    /// Display bounds in Quartz coordinates that the origin stays inside. It
    /// must be reachable by the touchscreen, so this is the touch target
    /// display rather than the union of every display.
    var placementBounds: () -> CGRect = { .null }
    var onPanelHitAreasChanged: () -> Void = {}

    private(set) var trackpadVisible = false

    private var trackpadWindow: VirtualPanelWindow?
    private var trackpadView: VirtualTrackpadView?

    private var trackpadEngine = VirtualTrackpadEngine()
    private var activeTouch: ActiveTouch?
    /// The origin's resting frame before the contact moved it under the finger.
    private var trackpadRestingFrame: CGRect?
    /// Updated only when a finger drags after entering repositioning mode.
    private var trackpadPlacementFrame: CGRect?
    private var trackpadTimer: Timer?

    private let defaults = UserDefaults.standard

    private struct ActiveTouch {
        let id: UInt8
        /// Last position on screen, in Quartz global coordinates. Placement
        /// deltas come from this, never from a window-local point: the window
        /// moves with every step of a drag, so a local delta would be measured
        /// against an origin that just moved.
        var lastGlobalPoint: CGPoint
    }

    // MARK: - Visibility

    func setTrackpadVisible(_ visible: Bool) {
        guard visible != trackpadVisible else { return }
        trackpadVisible = visible
        if visible {
            makeTrackpadWindow()
            trackpadWindow?.show()
            trackpadWindow?.bringToFront()
            onPanelHitAreasChanged()
        } else {
            endActiveTouch()
            trackpadEngine.reset()
            trackpadView?.interaction = .idle
            trackpadView?.contactOffset = .zero
            trackpadWindow?.hide()
            onPanelHitAreasChanged()
        }
        saveVisibility()
    }

    func restoreVisibility() {
        setTrackpadVisible(defaults.bool(forKey: Keys.trackpadVisible))
    }

    func hideAll() {
        trackpadVisible = false
        endActiveTouch()
        trackpadEngine.reset()
        trackpadView?.interaction = .idle
        trackpadView?.contactOffset = .zero
        trackpadWindow?.hide()
        onPanelHitAreasChanged()
    }

    // MARK: - Hit testing

    /// The origin as a panel frame, or an empty list when it is hidden.
    var panelFrames: [VirtualPanelFrame] {
        guard trackpadVisible, let trackpadWindow else { return [] }
        return [VirtualPanelFrame(kind: .trackpad, frame: trackpadWindow.frame)]
    }

    func panel(at point: InputPoint) -> VirtualPanelKind? {
        VirtualPanelHitTesting(frames: panelFrames).panel(at: point.cgPoint)
    }

    /// Moves the origin if it ended up outside the current display layout.
    func clampToVisibleBounds() {
        let bounds = placementBounds()
        guard !bounds.isNull, !bounds.isEmpty, let window = trackpadWindow else { return }
        let frame = storedTrackpadFrame(in: bounds) ?? defaultFrame(for: .trackpad)
        if activeTouch != nil {
            trackpadRestingFrame = frame
            if let placement = trackpadPlacementFrame {
                let clamped = clampedTrackpadFrame(placement, in: bounds)
                trackpadPlacementFrame = clamped
                window.setFrame(clamped)
            }
        } else {
            window.setFrame(frame)
        }
    }

    /// Puts the origin back at its default shelf position, discarding any stored
    /// drag state.
    func resetFrames() {
        endActiveTouch()
        defaults.removeObject(forKey: Keys.trackpadOrigin)
        if trackpadWindow != nil {
            trackpadWindow?.hide()
            trackpadWindow = nil
            trackpadView = nil
        }
        trackpadEngine.reset()
        trackpadView?.interaction = .idle
        trackpadView?.contactOffset = .zero
        if trackpadVisible {
            makeTrackpadWindow()
            trackpadWindow?.show()
        }
        onPanelHitAreasChanged()
    }

    // MARK: - Touch driving

    func beginTouch(id: UInt8, panel: VirtualPanelKind, at point: InputPoint) {
        guard panel == .trackpad, let window = trackpadWindow else { return }
        window.bringToFront()
        let layout = VirtualTrackpadLayout(bounds: CGRect(origin: .zero, size: window.frame.size))
        trackpadRestingFrame = window.frame
        window.setFrame(layout.frame(centeredAt: point.cgPoint))
        let local = localPoint(point.cgPoint, in: window)
        activeTouch = ActiveTouch(id: id, lastGlobalPoint: point.cgPoint)
        emitTrackpadActions(trackpadEngine.begin(
            zone: layout.zone(at: local),
            at: local,
            timestamp: ProcessInfo.processInfo.systemUptime
        ))
        startTrackpadTimer()
    }

    func continueTouch(id: UInt8, at point: InputPoint) {
        guard var touch = activeTouch, touch.id == id, let window = trackpadWindow else { return }
        let local = localPoint(point.cgPoint, in: window)
        touch.lastGlobalPoint = point.cgPoint
        activeTouch = touch

        if trackpadEngine.interaction == .repositioning {
            let layout = VirtualTrackpadLayout(bounds: CGRect(origin: .zero, size: window.frame.size))
            let frame = layout.frame(centeredAt: point.cgPoint)
            let placement = clampedTrackpadFrame(frame, in: placementBounds())
            trackpadPlacementFrame = placement
            window.setFrame(placement)
        } else {
            emitTrackpadActions(trackpadEngine.move(to: local))
        }
    }

    func secondaryTouch() {
        guard activeTouch != nil else { return }
        emitTrackpadActions(trackpadEngine.secondaryTouch())
    }

    func secondaryTouchEnded() {
        guard activeTouch != nil else { return }
        trackpadEngine.secondaryTouchEnded()
    }

    func endTouch(id: UInt8) {
        guard let touch = activeTouch, touch.id == id else { return }
        stopTrackpadTimer()
        emitTrackpadActions(trackpadEngine.end(timestamp: ProcessInfo.processInfo.systemUptime))
        finishTrackpadPlacement()
        activeTouch = nil
    }

    private func finishTrackpadPlacement() {
        if let placement = trackpadPlacementFrame {
            defaults.set(
                [Double(placement.minX), Double(placement.minY)],
                forKey: Keys.trackpadOrigin
            )
        } else if let frame = trackpadRestingFrame {
            trackpadWindow?.setFrame(frame)
        }
        trackpadPlacementFrame = nil
        trackpadRestingFrame = nil
        onPanelHitAreasChanged()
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
                guard let self, self.activeTouch != nil else { return }
                self.emitTrackpadActions(
                    self.trackpadEngine.tick(timestamp: ProcessInfo.processInfo.systemUptime)
                )
                if self.trackpadEngine.interaction == .repositioning {
                    self.stopTrackpadTimer()
                }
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

    // MARK: - Window

    private func makeTrackpadWindow() {
        guard trackpadWindow == nil else { return }
        let frame = storedTrackpadFrame(in: placementBounds()) ?? defaultFrame(for: .trackpad)
        let view = VirtualTrackpadView(frame: CGRect(origin: .zero, size: frame.size))
        view.allowedTouchTypes = [.direct]
        let window = VirtualPanelWindow(kind: .trackpad, frame: frame, contentView: view)
        window.onFrameChange = { [weak self] in
            guard let self, self.trackpadRestingFrame == nil else { return }
            self.onPanelHitAreasChanged()
        }
        trackpadView = view
        trackpadWindow = window
        window.show()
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

    private func storedTrackpadFrame(in bounds: CGRect) -> CGRect? {
        guard let origin = defaults.array(forKey: Keys.trackpadOrigin) as? [Double],
              origin.count == 2, origin.allSatisfy(\.isFinite) else { return nil }
        let frame = CGRect(
            origin: CGPoint(x: origin[0], y: origin[1]),
            size: VirtualTrackpadLayout.defaultSize
        )
        return clampedTrackpadFrame(frame, in: bounds)
    }

    private func clampedTrackpadFrame(_ frame: CGRect, in bounds: CGRect) -> CGRect {
        VirtualPanelResize.clampedToVisible(
            frame: frame,
            visibleBounds: bounds,
            margin: 0
        ) ?? frame
    }

    private func saveVisibility() {
        defaults.set(trackpadVisible, forKey: Keys.trackpadVisible)
    }

    private enum Keys {
        static let trackpadVisible = "virtualTrackpadVisible"
        static let trackpadOrigin = "virtualTrackpadOrigin"
    }
}
