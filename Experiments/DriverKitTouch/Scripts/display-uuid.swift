import AppKit
import CoreFoundation
import CoreGraphics

@_silgen_name("CGDisplayCreateUUIDFromDisplayID")
private func displayUUID(_ id: CGDirectDisplayID) -> Unmanaged<CFUUID>?

_ = NSApplication.shared
for screen in NSScreen.screens {
    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
          let value = displayUUID(CGDirectDisplayID(number.uint32Value))?.takeRetainedValue(),
          let uuid = CFUUIDCreateString(nil, value) else { continue }
    let isMain = CGDisplayIsMain(number.uint32Value) != 0 ? 1 : 0
    print("\(number.uint32Value)\t\(uuid)\t\(screen.touchCapabilities.rawValue)\t\(isMain)\t\(screen.localizedName)")
}
