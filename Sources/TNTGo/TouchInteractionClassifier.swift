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
    // This classifier runs synchronously on the main-RunLoop HID path. A hung
    // target app must not stall input, so every AX round-trip is capped at the
    // same 250 ms budget FocusedTextInputProbe uses, and one timeout puts the
    // classifier in a short degraded window where new contacts skip AX
    // entirely instead of paying the budget again across the 1+16 sample
    // probes and their parent walks.
    private static let messagingTimeout: Float = 0.25
    private static let degradationWindow: TimeInterval = 1.0
    /// `kAXErrorTimeout` (-25210) — the C constant is not exposed to Swift.
    private static let apiTimeoutRawValue: AXError.RawValue = -25210
    private var degradedUntil: DispatchTime = .now()

    private struct ElementInfo {
        let frame: CGRect?
        let allowsDirectDrag: Bool
        let isInteractive: Bool
        let windowFrame: CGRect?
    }

    init() {
        AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeout)
    }

    /// Returns true on success; a timeout arms the degraded window.
    private func check(_ result: AXError) -> Bool {
        if result.rawValue == Self.apiTimeoutRawValue {
            degradedUntil = DispatchTime.now() + Self.degradationWindow
        }
        return result == .success
    }

    func resolveTouchPoint(at point: InputPoint) -> TouchTargetResolution {
        if DispatchTime.now() < degradedUntil {
            return TouchTargetResolution(point: point, allowsDirectDrag: false)
        }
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
        guard check(AXUIElementCopyElementAtPosition(
            systemWide,
            Float(point.x),
            Float(point.y),
            &hitElement
        )), let hitElement else { return nil }
        return elementInfo(hitElement)
    }

    private func elementInfo(_ start: AXUIElement) -> ElementInfo? {
        var element = start
        var lastFrame: CGRect?
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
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
            guard check(AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &rawParent)),
                  let rawParent, CFGetTypeID(rawParent) == AXUIElementGetTypeID() else { return nil }
            element = rawParent as! AXUIElement
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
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
        guard check(AXUIElementCopyAttributeValue(element, name as CFString, &value)) else { return nil }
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
        guard check(AXUIElementCopyAttributeValue(element, name as CFString, &raw)),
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
