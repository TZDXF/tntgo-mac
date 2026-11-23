import ApplicationServices
import Foundation
import TNTCore

/// Uses the touched accessibility element to distinguish object manipulation
/// from tablet-style panning. The decision is made once per touch contact.
final class TouchInteractionClassifier {
    private let systemWide = AXUIElementCreateSystemWide()

    func allowsDirectDrag(at point: InputPoint) -> Bool {
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            systemWide,
            Float(point.x),
            Float(point.y),
            &hitElement
        ) == .success, let hitElement else { return false }

        var element = hitElement
        for _ in 0..<10 {
            guard let role = stringAttribute(kAXRoleAttribute, of: element) else { return false }
            switch role {
            case "AXSlider", "AXScrollBar", "AXValueIndicator", "AXWindow",
                 "AXImage", "AXIcon", "AXRow", "AXCell", "AXOutlineRow",
                 "AXTextArea", "AXTextField":
                return true
            case "AXScrollArea", "AXWebArea", "AXList", "AXTable",
                 "AXOutline", "AXBrowser":
                return false
            default:
                break
            }

            var rawParent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &rawParent) == .success,
                  let rawParent else { return false }
            element = rawParent as! AXUIElement
        }
        return false
    }

    private func stringAttribute(_ name: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
