import Foundation

public enum TNTGoUSB {
    public static let vendorID = 0x31CE
    public static let productID = 0x5101
}

public struct TouchContact: Equatable, Sendable {
    public let id: UInt8
    public let tipSwitch: Bool
    public let x: UInt16
    public let y: UInt16

    public var isActive: Bool { id != 0 && tipSwitch }
}

public struct TouchScreenReport: Equatable, Sendable {
    public static let reportID: UInt8 = 43
    public static let byteCount = 54
    public static let maximumX: Double = 2159
    public static let maximumY: Double = 1439

    public let contacts: [TouchContact]
    public let contactCount: UInt8
    public let scanTime: UInt16

    public init?(bytes: UnsafePointer<UInt8>, count: Int) {
        guard count >= Self.byteCount, bytes[0] == Self.reportID else { return nil }

        var parsedContacts: [TouchContact] = []
        parsedContacts.reserveCapacity(10)
        for slot in 0..<10 {
            let offset = 1 + slot * 5
            let flags = bytes[offset]
            parsedContacts.append(TouchContact(
                id: flags & 0x0F,
                tipSwitch: flags & 0x10 != 0,
                x: UInt16(bytes[offset + 1]) | UInt16(bytes[offset + 2]) << 8,
                y: UInt16(bytes[offset + 3]) | UInt16(bytes[offset + 4]) << 8
            ))
        }

        contacts = parsedContacts
        contactCount = bytes[51]
        scanTime = UInt16(bytes[52]) | UInt16(bytes[53]) << 8
    }
}

public struct TouchpadReport: Equatable, Sendable {
    public static let reportID: UInt8 = 2
    public static let byteCount = 8
    public static let maximumX: Double = 2751
    public static let maximumY: Double = 1771

    public let contactID: UInt8
    public let confidence: Bool
    public let tipSwitch: Bool
    public let x: UInt16
    public let y: UInt16
    public let scanTime: UInt16
    public let contactCount: UInt8
    public let button: Bool

    public init?(bytes: UnsafePointer<UInt8>, count: Int) {
        guard count >= Self.byteCount, bytes[0] == Self.reportID else { return nil }
        confidence = bytes[1] & 0x01 != 0
        tipSwitch = bytes[1] & 0x02 != 0
        contactID = bytes[1] >> 4
        x = UInt16(bytes[2]) | UInt16(bytes[3] & 0x0F) << 8
        y = UInt16(bytes[3] >> 4) | UInt16(bytes[4]) << 4
        scanTime = UInt16(bytes[5]) | UInt16(bytes[6]) << 8
        contactCount = bytes[7] & 0x0F
        button = bytes[7] & 0x80 != 0
    }
}

public struct RelativeMouseReport: Equatable, Sendable {
    public static let reportID: UInt8 = 10
    public static let byteCount = 5

    public let buttons: UInt8
    public let deltaX: Int8
    public let deltaY: Int8
    public let wheel: Int8

    public init?(bytes: UnsafePointer<UInt8>, count: Int) {
        guard count >= Self.byteCount, bytes[0] == Self.reportID else { return nil }
        buttons = bytes[1]
        deltaX = Int8(bitPattern: bytes[2])
        deltaY = Int8(bitPattern: bytes[3])
        wheel = Int8(bitPattern: bytes[4])
    }
}
