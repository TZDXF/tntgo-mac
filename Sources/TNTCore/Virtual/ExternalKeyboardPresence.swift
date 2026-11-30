import Foundation

/// One keyboard-capable HID device, reduced to the fields the "do I have a
/// physical keyboard?" decision needs. The AppKit layer reads these from
/// IORegistry (Generic Desktop usage page `0x01`, usage `0x06`) and never
/// inspects key events.
public struct KeyboardDeviceInfo: Equatable, Sendable {
    public let product: String
    public let transport: String
    /// `Built-In` property from IORegistry, when the device exposes it.
    public let isBuiltIn: Bool?
    public let vendorID: Int?
    public let productID: Int?

    public init(
        product: String,
        transport: String,
        isBuiltIn: Bool? = nil,
        vendorID: Int? = nil,
        productID: Int? = nil
    ) {
        self.product = product
        self.transport = transport
        self.isBuiltIn = isBuiltIn
        self.vendorID = vendorID
        self.productID = productID
    }

    /// True for the TNT go's own composite keyboard interface. That device
    /// carries the touchscreen's trackpad report and is not a keyboard the
    /// user can type on, so it must not count as "a keyboard is attached".
    public var isTNTGoInterface: Bool {
        vendorID == TNTGoUSB.vendorID && productID == TNTGoUSB.productID
    }

    /// True for the laptop's own keyboard (Apple's built-in transport).
    public var isBuiltInKeyboard: Bool {
        if isBuiltIn == true { return true }
        let transports = ["built-in", "builtin", "internal", "spi", "spu"]
        return transports.contains(transport.lowercased())
    }

    /// Stable key used to remember a user's per-keyboard ignore choice across
    /// disconnects. VID/PID identify the device when the IORegistry exposes
    /// them; otherwise the normalized product and transport are the best
    /// identifier available. IORegistry entry IDs are deliberately not used:
    /// they change when a Bluetooth keyboard reconnects.
    public var persistentIdentifier: String {
        if let vendorID, let productID {
            return String(format: "vid:%04X:pid:%04X", vendorID, productID)
        }
        let productName = product
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return "name:\(productName):transport:\(transport.lowercased())"
    }
}

/// Decides whether a *physical* keyboard is attached. The built-in keyboard
/// deliberately does not count: on a TNT go docked to a laptop the laptop keys
/// are already there, and the point of the feature is the case where the user
/// has no easy keys — an external/Bluetooth board is what makes the virtual
/// keyboard unnecessary.
public enum ExternalKeyboardPresence {
    /// Names that mean "this is the TNT go itself", used when the vendor/product
    /// IDs are not readable.
    static let tntGoProductName = "smartisan tnt go"

    public static func hasExternalKeyboard(
        _ devices: [KeyboardDeviceInfo],
        ignoring ignoredIdentifiers: Set<String> = []
    ) -> Bool {
        !blockingDevices(devices, ignoring: ignoredIdentifiers).isEmpty
    }

    /// Every external keyboard currently present, including devices the user
    /// chose to ignore. The settings pane uses this for its selectable device
    /// list; ignored devices remain visible so the selection can be changed.
    public static func externalDevices(_ devices: [KeyboardDeviceInfo]) -> [KeyboardDeviceInfo] {
        var seen = Set<String>()
        return devices
            .filter(isExternalDevice)
            .filter { seen.insert($0.persistentIdentifier).inserted }
            .sorted {
                let lhs = "\($0.product.lowercased())|\($0.persistentIdentifier)"
                let rhs = "\($1.product.lowercased())|\($1.persistentIdentifier)"
                return lhs < rhs
            }
    }

    /// The devices that made the check fail, after applying the user's
    /// per-device selections. The status message names them so the user can
    /// judge whether another keyboard should be ignored — a receiver whose
    /// keyboard is switched off looks exactly like a keyboard in use to the
    /// system, and only the user knows which it is.
    public static func blockingDevices(
        _ devices: [KeyboardDeviceInfo],
        ignoring ignoredIdentifiers: Set<String> = []
    ) -> [KeyboardDeviceInfo] {
        externalDevices(devices).filter {
            !ignoredIdentifiers.contains($0.persistentIdentifier)
        }
    }

    private static func isExternalDevice(_ device: KeyboardDeviceInfo) -> Bool {
        guard !device.isTNTGoInterface else { return false }
        guard !device.isBuiltInKeyboard else { return false }
        if device.product.lowercased().contains(tntGoProductName) { return false }
        return true
    }
}
