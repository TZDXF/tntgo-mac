import ApplicationServices
import CoreGraphics
import Foundation
import TNTCore

struct TouchTargetResolution {
    let point: InputPoint
    let allowsDirectDrag: Bool
}

/// Uses accessibility geometry to distinguish direct manipulation from panning
/// and to add a small, non-visual hit slop around controls and window edges.
final class TouchInteractionClassifier {
    private let systemWide = AXUIElementCreateSystemWide()
    private let hitSlop = TouchHitTesting.defaultHitSlop

    private struct ElementInfo {
        let frame: CGRect?
        let allowsDirectDrag: Bool
        let isInteractive: Bool
        let windowFrame: CGRect?
    }

    func resolveTouchPoint(at point: InputPoint) -> TouchTargetResolution {
        let exact = elementInfo(at: point)
        let exactResolution = resolution(for: exact, originalPoint: point, allowControlHitSlop: false)
        if exact?.allowsDirectDrag == true || exact?.isInteractive == true, let exactResolution {
            return exactResolution
        }

        // Only pay for extra accessibility lookups when the exact target was not
        // actionable. Sampling happens once at the start of a contact, not per frame.
        for radius in [hitSlop / 2, hitSlop] {
            var best: TouchTargetResolution?
            var bestDistance = Double.infinity
            for index in 0..<8 {
                let angle = Double(index) * .pi / 4
                let sample = InputPoint(
                    x: point.x + cos(angle) * radius,
                    y: point.y + sin(angle) * radius
                )
                guard let info = elementInfo(at: sample),
                      let candidate = resolution(for: info, originalPoint: point, allowControlHitSlop: true)
                else { continue }
                let distance = (candidate.point - point).length
                if distance < bestDistance {
                    best = candidate
                    bestDistance = distance
                }
            }
            if let best { return best }
        }

        return exactResolution ?? TouchTargetResolution(point: point, allowsDirectDrag: exact?.allowsDirectDrag ?? false)
    }

    func allowsDirectDrag(at point: InputPoint) -> Bool {
        resolveTouchPoint(at: point).allowsDirectDrag
    }

    private func resolution(
        for info: ElementInfo?,
        originalPoint: InputPoint,
        allowControlHitSlop: Bool
    ) -> TouchTargetResolution? {
        guard let info else { return nil }
        if let windowFrame = info.windowFrame,
           let point = TouchHitTesting.windowManipulationPoint(originalPoint, frame: windowFrame, hitSlop: hitSlop) {
            return TouchTargetResolution(point: point, allowsDirectDrag: true)
        }
        guard info.allowsDirectDrag || info.isInteractive else { return nil }
        if allowControlHitSlop, let frame = info.frame {
            guard let point = TouchHitTesting.snappedPoint(originalPoint, to: frame, hitSlop: hitSlop) else { return nil }
            return TouchTargetResolution(point: point, allowsDirectDrag: info.allowsDirectDrag)
        }
        return TouchTargetResolution(point: originalPoint, allowsDirectDrag: info.allowsDirectDrag)
    }

    private func elementInfo(at point: InputPoint) -> ElementInfo? {
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            systemWide,
            Float(point.x),
            Float(point.y),
            &hitElement
        ) == .success, let hitElement else { return nil }
        return elementInfo(hitElement)
    }

    private func elementInfo(_ start: AXUIElement) -> ElementInfo? {
        var element = start
        var lastFrame: CGRect?
        for _ in 0..<12 {
            guard let role = stringAttribute(kAXRoleAttribute, of: element) else { return nil }
            let subrole = stringAttribute(kAXSubroleAttribute, of: element) ?? ""
            let frame = frameAttribute(of: element) ?? lastFrame
            lastFrame = frame

            if role == "AXWindow" {
                return ElementInfo(frame: frame, allowsDirectDrag: false, isInteractive: false, windowFrame: frame)
            }
            if directDragRoles.contains(role) {
                return ElementInfo(frame: frame, allowsDirectDrag: true, isInteractive: true, windowFrame: nil)
            }
            if interactiveRoles.contains(role) || interactiveSubroles.contains(subrole) {
                return ElementInfo(frame: frame, allowsDirectDrag: false, isInteractive: true, windowFrame: nil)
            }
            if panningRoles.contains(role) {
                return ElementInfo(frame: frame, allowsDirectDrag: false, isInteractive: false, windowFrame: nil)
            }

            var rawParent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &rawParent) == .success,
                  let rawParent, CFGetTypeID(rawParent) == AXUIElementGetTypeID() else { return nil }
            element = rawParent as! AXUIElement
        }
        return nil
    }

    private let directDragRoles: Set<String> = [
        "AXSlider", "AXScrollBar", "AXSplitter", "AXValueIndicator", "AXImage", "AXIcon", "AXRow", "AXCell",
        "AXOutlineRow", "AXTextArea", "AXTextField",
    ]

    private let interactiveRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton",
        "AXDisclosureTriangle", "AXLink", "AXTab", "AXSegmentedControl", "AXComboBox", "AXStepper",
    ]

    private let interactiveSubroles: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton", "AXToolbarButton",
        "AXTabButton", "AXSortButton",
    ]

    private let panningRoles: Set<String> = [
        "AXScrollArea", "AXWebArea", "AXList", "AXTable", "AXOutline", "AXBrowser",
    ]

    private func stringAttribute(_ name: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func frameAttribute(of element: AXUIElement) -> CGRect? {
        guard let origin = valueAttribute(kAXPositionAttribute, of: element, type: .cgPoint) as? CGPoint,
              let size = valueAttribute(kAXSizeAttribute, of: element, type: .cgSize) as? CGSize
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private func valueAttribute(_ name: String, of element: AXUIElement, type: AXValueType) -> Any? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = raw as! AXValue
        switch type {
        case .cgPoint:
            var point = CGPoint.zero
            guard AXValueGetValue(value, type, &point) else { return nil }
            return point
        case .cgSize:
            var size = CGSize.zero
            guard AXValueGetValue(value, type, &size) else { return nil }
            return size
        default:
            return nil
        }
    }
}
