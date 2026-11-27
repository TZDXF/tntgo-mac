import CoreGraphics

public enum VirtualPanelKind: Equatable, Sendable {
    case trackpad
    case keyboard
}

/// A visible floating panel expressed in Quartz global display coordinates
/// (the same space the touch mapper and `CGEvent.location` use).
public struct VirtualPanelFrame: Equatable, Sendable {
    public let kind: VirtualPanelKind
    public let frame: CGRect

    public init(kind: VirtualPanelKind, frame: CGRect) {
        self.kind = kind
        self.frame = frame
    }
}

/// Decides whether a touch belongs to a floating virtual panel or to the
/// normal touch pipeline. Frames are listed in window order, back to front, so
/// the last frame containing the point is the panel the user sees on top.
public struct VirtualPanelHitTesting: Sendable {
    public var frames: [VirtualPanelFrame]

    public init(frames: [VirtualPanelFrame]) {
        self.frames = frames
    }

    public func panel(at point: CGPoint) -> VirtualPanelKind? {
        frames.last { panel in
            switch panel.kind {
            case .trackpad:
                return VirtualTrackpadLayout.touchHitAreaContains(point, frame: panel.frame)
            case .keyboard:
                return panel.frame.contains(point)
            }
        }?.kind
    }
}
