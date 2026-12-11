import AppKit
import ApplicationServices
import CoreGraphics

/// The visible item strip of the system Dock.
///
/// The Dock's normal window is a full-display transparent shield, so its
/// `CGWindow` bounds cannot be used for hit testing. Its accessibility tree,
/// however, exposes a compact `AXList` whose frame is exactly the visible item
/// strip, regardless of whether the Dock is on the bottom, left, or right.
struct DockSurface: Equatable, Sendable {
    let processID: pid_t
    /// Visible Dock strip in Quartz global coordinates, with a small hit slop.
    let frame: CGRect

    static func onDisplay(_ displayBounds: CGRect) -> Self? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.dock"
              ).first else { return nil }

        let application = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.25)
        guard let list = firstList(in: application),
              let rawFrame = frame(of: list),
              !rawFrame.isNull, !rawFrame.isEmpty else { return nil }

        let visibleFrame = rawFrame.intersection(displayBounds)
        guard !visibleFrame.isNull, !visibleFrame.isEmpty else { return nil }
        let hitFrame = rawFrame
            .insetBy(dx: -6, dy: -6)
            .intersection(displayBounds)
        return Self(processID: dock.processIdentifier, frame: hitFrame)
    }

    private static func firstList(in application: AXUIElement) -> AXUIElement? {
        guard let children = elements(kAXChildrenAttribute, of: application) else { return nil }
        if let list = children.first(where: { string(kAXRoleAttribute, of: $0) == "AXList" }) {
            return list
        }
        for child in children {
            guard let descendants = elements(kAXChildrenAttribute, of: child) else { continue }
            if let list = descendants.first(where: {
                string(kAXRoleAttribute, of: $0) == "AXList"
            }) {
                return list
            }
        }
        return nil
    }

    private static func elements(_ attribute: String, of element: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value
        ) == .success, let value, CFGetTypeID(value) == CFArrayGetTypeID() else { return nil }
        return value as? [AXUIElement]
    }

    private static func string(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value
        ) == .success, let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return value as? String
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = point(kAXPositionAttribute, of: element),
              let size = size(kAXSizeAttribute, of: element) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func point(_ attribute: String, of element: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value
        ) == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    private static func size(_ attribute: String, of element: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element, attribute as CFString, &value
        ) == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }
}
