import Foundation

/// TNT go stylus report exposed by the touchscreen HID interface.
///
/// HID report descriptor for report 0x2D:
/// - Digitizer Tip Pressure, 12 bits, 0...4095
/// - Tip Switch, In Range, Barrel Switch, Eraser, 1 bit each
/// - Tilt X / Tilt Y, signed 8 bits in -90...90 degrees
/// - X / Y, 16 bits, matching the 2160x1440 digitizer coordinate space
/// - Scan Time, 16 bits
public struct PenReport: Equatable, Sendable {
    public static let reportID: UInt8 = 45
    public static let byteCount = 11
    public static let maximumPressure: UInt16 = 4095
    public static let maximumX = TouchScreenReport.maximumX
    public static let maximumY = TouchScreenReport.maximumY

    public let pressure: UInt16
    public let tipSwitch: Bool
    public let inRange: Bool
    public let barrelSwitch: Bool
    public let eraser: Bool
    public let tiltX: Int8
    public let tiltY: Int8
    public let x: UInt16
    public let y: UInt16
    public let scanTime: UInt16

    public var isContact: Bool {
        tipSwitch || pressure > 0
    }

    public var normalizedPressure: Double {
        Double(pressure) / Double(Self.maximumPressure)
    }

    public var normalizedTiltX: Double {
        Double(tiltX) / 90
    }

    public var normalizedTiltY: Double {
        Double(tiltY) / 90
    }

    public init?(bytes: UnsafePointer<UInt8>, count: Int) {
        guard count >= Self.byteCount, bytes[0] == Self.reportID else { return nil }

        let status = UInt16(bytes[1]) | UInt16(bytes[2]) << 8
        pressure = status & 0x0FFF
        tipSwitch = status & 0x1000 != 0
        inRange = status & 0x2000 != 0
        barrelSwitch = status & 0x4000 != 0
        eraser = status & 0x8000 != 0
        tiltX = Int8(bitPattern: bytes[3])
        tiltY = Int8(bitPattern: bytes[4])
        x = UInt16(bytes[5]) | UInt16(bytes[6]) << 8
        y = UInt16(bytes[7]) | UInt16(bytes[8]) << 8
        scanTime = UInt16(bytes[9]) | UInt16(bytes[10]) << 8
    }
}
