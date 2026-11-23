import Foundation

public enum BatteryReport {
    /// Parses +BATCG=voltage,percentage,... sent by the TNT go USB serial interface.
    public static func percentage(in line: String) -> Int? {
        let fields = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",")
        guard fields.count >= 2, fields[0].hasPrefix("+BATCG="),
              let value = Int(fields[1]), (0...100).contains(value) else { return nil }
        return value
    }
}
