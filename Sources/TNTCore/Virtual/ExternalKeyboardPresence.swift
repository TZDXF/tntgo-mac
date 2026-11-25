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

    public static func hasExternalKeyboard(_ devices: [KeyboardDeviceInfo]) -> Bool {
        !blockingDevices(devices).isEmpty
    }

    /// The devices that made the check fail, in enumeration order. The status
    /// message names them so the user can judge whether ignoring the check is
    /// safe — a receiver whose keyboard is switched off looks exactly like a
    /// keyboard in use to the system, and only the user knows which it is.
    public static func blockingDevices(_ devices: [KeyboardDeviceInfo]) -> [KeyboardDeviceInfo] {
        devices.filter { device in
            guard !device.isTNTGoInterface else { return false }
            guard !device.isBuiltInKeyboard else { return false }
            if device.product.lowercased().contains(tntGoProductName) { return false }
            return true
        }
    }
}
