import AppKit
import CoreGraphics
import Foundation
import TNTCore

struct DisplayInfo: Hashable, Identifiable {
    let id: CGDirectDisplayID
    let name: String
    let bounds: CGRect
    let pixelWidth: Int
    let pixelHeight: Int
    let rotation: Double

    var description: String {
        "\(name) · \(Int(bounds.width))×\(Int(bounds.height))"
    }
}

final class DisplayMapper {
    private(set) var displays: [DisplayInfo] = []
    var selectedDisplayID: CGDirectDisplayID = 0

    func refresh() {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(32, &ids, &count) == .success else {
            displays = []
            return
        }

        let screens = NSScreen.screens
        displays = ids.prefix(Int(count)).map { id in
            let screen = screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }
            let fallback = id == CGMainDisplayID() ? "主显示器" : "显示器 \(id)"
            return DisplayInfo(
                id: id,
                name: screen?.localizedName ?? fallback,
                bounds: CGDisplayBounds(id),
                pixelWidth: CGDisplayPixelsWide(id),
                pixelHeight: CGDisplayPixelsHigh(id),
                rotation: CGDisplayRotation(id)
            )
        }
    }

    var targetDisplay: DisplayInfo? {
        if selectedDisplayID != 0, let selected = displays.first(where: { $0.id == selectedDisplayID }) {
            return selected
        }
        if displays.count == 1 { return displays[0] }
        if let exact = displays.first(where: {
            ($0.pixelWidth == 2160 && $0.pixelHeight == 1440) ||
            ($0.pixelWidth == 1440 && $0.pixelHeight == 2160)
        }) {
            return exact
        }
        return displays.first(where: { $0.id == CGMainDisplayID() }) ?? displays.first
    }

    func point(for contact: TouchContact) -> InputPoint? {
        guard let display = targetDisplay else { return nil }
        let x = min(max(Double(contact.x) / TouchScreenReport.maximumX, 0), 1)
        let y = min(max(Double(contact.y) / TouchScreenReport.maximumY, 0), 1)
        let u: Double
        let v: Double
        switch Int(display.rotation.rounded()) % 360 {
        case 90:
            u = y
            v = 1 - x
        case 180:
            u = 1 - x
            v = 1 - y
        case 270:
            u = 1 - y
            v = x
        default:
            u = x
            v = y
        }
        return InputPoint(
            x: display.bounds.minX + u * display.bounds.width,
            y: display.bounds.minY + v * display.bounds.height
        )
    }

    var unitedBounds: CGRect {
        displays.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
    }
}
