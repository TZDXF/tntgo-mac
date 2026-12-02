import AppKit
import CoreGraphics

struct MissionControlWindow: Equatable, Sendable {
    let shieldID: CGWindowID
    let processID: pid_t

    static func onDisplay(_ displayBounds: CGRect) -> Self? {
        guard let windowManager = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }

        // On macOS 27, Mission Control shows the Spaces bar (layer 14)
        // and a per-display Exposé shield (layer 19). These fields are
        // available without screen recording access, unlike window titles.
        let managerWindows = windows.filter {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == windowManager.processIdentifier
        }
        guard managerWindows.contains(where: { ($0[kCGWindowLayer as String] as? Int) == 14 }) else { return nil }
        let shield = managerWindows.first {
            guard ($0[kCGWindowLayer as String] as? Int) == 19,
                  let bounds = $0[kCGWindowBounds as String] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: bounds) == displayBounds
        }
        guard let shieldID = shield?[kCGWindowNumber as String] as? CGWindowID else { return nil }
        return Self(shieldID: shieldID, processID: windowManager.processIdentifier)
    }
}
