import ApplicationServices
import AppKit
import CoreGraphics
import Foundation
import IOKit.hid

final class PermissionManager {
    var inputMonitoringGranted: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    var eventPostingGranted: Bool {
        AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    func requestInputMonitoring() {
        if !inputMonitoringGranted {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        openSettings(anchor: "Privacy_ListenEvent")
    }

    func requestEventPosting() {
        if !eventPostingGranted {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            _ = CGRequestPostEventAccess()
        }
        openSettings(anchor: "Privacy_Accessibility")
    }

    func openSettings(anchor: String) {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)",
            "x-apple.systempreferences:com.apple.preference.security?\(anchor)",
        ]
        for string in urls {
            if let url = URL(string: string) {
                NSWorkspace.shared.open(url)
                return
            }
        }
    }
}
