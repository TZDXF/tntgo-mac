import Foundation

public enum PencilChargingState: Equatable, Sendable {
    case unknown
    case charging
    case notCharging
}

public enum PencilChargingNotification {
    /// The pencil's vendor characteristic `2090` periodically reports `20`
    /// on charger insertion and then `21` while charging. Plugging the charger
    /// in makes these notifications appear; unplugging makes them stop.
    public static func isChargingHeartbeat(_ data: Data) -> Bool {
        guard data.count == 1, let value = data.first else { return false }
        return value == 0x20 || value == 0x21
    }
}
