import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import IOKit
import TNTCore

/// Reads the system focus and answers "is a text field focused, and where is it?"
///
/// Only the element's role, subrole and frame are read — never its value, its
/// text, or its selection, so this cannot be mistaken for keystroke logging.
/// Every AX call runs off the main thread with a short messaging timeout, because
/// accessibility queries are synchronous IPC and a slow app must not stall the
/// panels.
final class FocusedTextInputProbe {
    /// How long one AX round trip may take before we give up and report
    /// "unknown". Short enough that a hung app costs one frame, long enough for
    /// a busy editor to answer.
    static let messagingTimeout: Float = 0.25

    private let systemWide = AXUIElementCreateSystemWide()
    private let work = DispatchQueue(label: "dev.tntgo.mac.focused-input", qos: .utility)
    private var generation = 0

    var isTrusted: Bool { AXIsProcessTrusted() }

    init() {
        AXUIElementSetMessagingTimeout(systemWide, Self.messagingTimeout)
    }

    /// Asynchronously probes the focused element. The completion runs on the
    /// main thread. `displayBounds` receives the frame of the display the field
    /// lives on, resolved from `displays`.
    func probe(
        displays: [CGRect],
        fallbackDisplay: CGRect,
        completion: @escaping @MainActor (AutoKeyboardFocus) -> Void
    ) {
        guard isTrusted else {
            Task { @MainActor in completion(.none) }
            return
        }
        generation += 1
        let token = generation
        work.async { [weak self] in
            guard let self else { return }
            var focused: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(
                self.systemWide,
                kAXFocusedUIElementAttribute as CFString,
                &focused
            )
            guard result == .success,
                  let focused, CFGetTypeID(focused) == AXUIElementGetTypeID()
            else {
                Task { @MainActor in self.deliver(.none, token: token, completion: completion) }
                return
            }
            let element = focused as! AXUIElement
            AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
            let role = Self.string(kAXRoleAttribute, of: element) ?? ""
            let subrole = Self.string(kAXSubroleAttribute, of: element) ?? ""
            let isTextInput = AutoKeyboardFocusRoles.isTextInputRole(role)
                || Self.textInputSubroles.contains(subrole)
            // Identity comes from the element handle, so it survives a scroll,
            // an AX frame that is momentarily unavailable, and a field moving
            // by a few points. Geometry alone cannot do that job.
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            let identity = AutoKeyboardFieldIdentity(
                pid: Int32(pid),
                role: role.isEmpty ? subrole : role,
                token: Int(CFHash(element))
            )
            let frame = Self.frame(of: element).flatMap { Self.visibleRect(of: $0) }
            let display = frame.map {
                AutoKeyboardPlacement.display(
                    containing: $0,
                    among: displays,
                    fallback: fallbackDisplay
                )
            }
            Task { @MainActor in
                self.deliver(
                    AutoKeyboardFocus(
                        isTextInput: isTextInput,
                        fieldFrame: frame,
                        displayBounds: display ?? fallbackDisplay,
                        identity: identity
                    ),
                    token: token,
                    completion: completion
                )
            }
        }
    }

    /// Drops stale answers when a newer probe already started.
    @MainActor
    private func deliver(
        _ focus: AutoKeyboardFocus,
        token: Int,
        completion: @MainActor (AutoKeyboardFocus) -> Void
    ) {
        guard token == generation else { return }
        completion(focus)
    }

    /// Combo/search fields report the text role through `AXSubrole` on newer
    /// apps, so both are checked.
    private static let textInputSubroles: Set<String> = [
        "AXSearchField", "AXTextInputArea", "AXTextField",
    ]

    private static func string(_ name: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = point(kAXPositionAttribute, of: element),
              let size = size(kAXSizeAttribute, of: element)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func point(_ name: String, of element: AXUIElement) -> CGPoint? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var value = CGPoint.zero
        guard AXValueGetValue(raw as! AXValue, .cgPoint, &value) else { return nil }
        return value
    }

    private static func size(_ name: String, of element: AXUIElement) -> CGSize? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var value = CGSize.zero
        guard AXValueGetValue(raw as! AXValue, .cgSize, &value) else { return nil }
        return value
    }

    /// Clips an AX frame to the union of the displays so a field scrolled mostly
    /// off-screen still yields a usable anchor instead of a wild coordinate.
    private static func visibleRect(of frame: CGRect) -> CGRect? {
        guard frame.width > 0, frame.height > 0, frame.width.isFinite, frame.height.isFinite else {
            return nil
        }
        // A field taller than a display (scrolled editor) is clipped to a
        // screen-sized band so the keyboard can be placed beside it.
        guard frame.height < 10_000, frame.width < 10_000 else { return nil }
        return frame
    }
}

/// Enumerates keyboard-capable HID devices (Generic Desktop usage page `0x01`,
/// usage `0x06`) through the IORegistry. This only counts devices; it never opens
/// them or reads a single key event.
enum ExternalKeyboardMonitor {
    static func devices() -> [KeyboardDeviceInfo] {
        var iterator = io_iterator_t()
        let matching = IOServiceMatching("IOHIDDevice")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [KeyboardDeviceInfo] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let page = property(service, "PrimaryUsagePage"), page == 0x01,
                  let usage = property(service, "PrimaryUsage"), usage == 0x06
            else { continue }
            result.append(
                KeyboardDeviceInfo(
                    product: stringProperty(service, "Product") ?? "未知键盘",
                    transport: stringProperty(service, "Transport") ?? "unknown",
                    isBuiltIn: boolProperty(service, "Built-In"),
                    vendorID: property(service, "VendorID"),
                    productID: property(service, "ProductID")
                )
            )
        }
        return result
    }

    static func hasExternalKeyboard() -> Bool {
        ExternalKeyboardPresence.hasExternalKeyboard(devices())
    }

    /// The devices that make the check fail, named for the status message.
    static func blockingDevices(ignoring ignoredIdentifiers: Set<String> = []) -> [KeyboardDeviceInfo] {
        ExternalKeyboardPresence.blockingDevices(devices(), ignoring: ignoredIdentifiers)
    }

    private static func property(_ service: io_service_t, _ key: String) -> Int? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }

    private static func stringProperty(_ service: io_service_t, _ key: String) -> String? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    private static func boolProperty(_ service: io_service_t, _ key: String) -> Bool? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }
}
