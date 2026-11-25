import Foundation

public enum BatteryChargingState: Equatable {
    case charging
    case discharging
    case notCharging
}

public struct BatteryStatus: Equatable {
    public let voltageMillivolts: Int
    public let percentage: Int
    public let statusCode: Int
    public let currentMilliamps: Int
    public let temperatureTenthsCelsius: Int
    public let auxiliaryValue: Int
    public let rawReport: String

    public init(
        voltageMillivolts: Int,
        percentage: Int,
        statusCode: Int,
        currentMilliamps: Int,
        temperatureTenthsCelsius: Int,
        auxiliaryValue: Int,
        rawReport: String
    ) {
        self.voltageMillivolts = voltageMillivolts
        self.percentage = percentage
        self.statusCode = statusCode
        self.currentMilliamps = currentMilliamps
        self.temperatureTenthsCelsius = temperatureTenthsCelsius
        self.auxiliaryValue = auxiliaryValue
        self.rawReport = rawReport
    }

    public var chargingState: BatteryChargingState {
        if currentMilliamps > 0 { return .charging }
        if currentMilliamps < 0 { return .discharging }
        return .notCharging
    }
}

public enum BatteryReport {
    private static let prefix = "+BATCG="

    /// Parses +BATCG=voltage,percentage,... sent by the TNT go USB serial interface.
    public static func percentage(in line: String) -> Int? {
        let fields = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
        guard fields.count >= 2, fields[0].hasPrefix(prefix),
              let value = Int(fields[1]), (0...100).contains(value) else { return nil }
        return value
    }

    /// Parses voltage (mV), charge (%), device status, signed current (mA),
    /// temperature (0.1 °C), and the final, currently unidentified value.
    public static func status(in line: String) -> BatteryStatus? {
        let report = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = report.split(separator: ",")
        guard fields.count >= 6, fields[0].hasPrefix(prefix),
              let voltage = Int(fields[0].dropFirst(prefix.count)),
              let percentage = Int(fields[1]), (0...100).contains(percentage),
              let statusCode = Int(fields[2]),
              let current = Int(fields[3]),
              let temperature = Int(fields[4]),
              let auxiliaryValue = Int(fields[5]) else { return nil }
        return BatteryStatus(
            voltageMillivolts: voltage,
            percentage: percentage,
            statusCode: statusCode,
            currentMilliamps: current,
            temperatureTenthsCelsius: temperature,
            auxiliaryValue: auxiliaryValue,
            rawReport: report
        )
    }
}
