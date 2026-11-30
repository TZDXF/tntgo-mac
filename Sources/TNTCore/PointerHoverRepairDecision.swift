import Foundation

/// Decides whether an `otherMouseDragged` event is the WindowServer hover
/// leak rather than a real drag.
///
/// The leaked movement has no click sequence and no button pressure. A real
/// drag carries a non-zero click state (and usually pressure), even when
/// WindowServer incorrectly reports the global mouse button state as released.
/// Reading these fields from the event itself is local and cheap; querying
/// `CGEventSource.buttonState` from an event-tap callback can block long enough
/// for macOS to disable the tap.
public enum PointerHoverRepairDecision {
    public static func shouldRewriteToMouseMoved(clickState: Int64, pressure: Double) -> Bool {
        clickState == 0 && pressure == 0
    }
}
