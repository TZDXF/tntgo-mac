import Foundation

public enum PencilDeviceIdentity {
    public static let productName = "Smartisan Pencil"

    /// The pen has appeared with spacing/case variants and, on some hosts, a
    /// short suffix after the product name. Keep matching scoped to the full
    /// product phrase so unrelated BLE peripherals are never auto-selected.
    public static func matches(name: String) -> Bool {
        let normalized = name
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        return normalized == productName.lowercased() ||
            normalized.contains(productName.lowercased())
    }
}
