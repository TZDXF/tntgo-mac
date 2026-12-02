import AppKit
import CoreGraphics

struct ExposeWindow: Equatable, Sendable {
    let shieldID: CGWindowID
    let processID: pid_t

    static func onDisplay(_ displayBounds: CGRect) -> Self? {
        guard let windowManager = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        // On macOS 27.3, Mission Control and App Exposé both have a
        // full-display WindowManager shield at layer 19. Show Desktop's
        // overlay is at layer 18. Window titles need screen recording access.
        let shield = windows.first {
            guard ($0[kCGWindowOwnerPID as String] as? pid_t) == windowManager.processIdentifier,
                  ($0[kCGWindowLayer as String] as? Int) == 19,
                  let bounds = $0[kCGWindowBounds as String] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: bounds) == displayBounds
        }
        guard let shieldID = shield?[kCGWindowNumber as String] as? CGWindowID else { return nil }
        return Self(shieldID: shieldID, processID: windowManager.processIdentifier)
    }
}
