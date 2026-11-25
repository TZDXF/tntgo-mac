import CoreGraphics

/// One synthetic key event a chord is broken into. `flags` is what the event
/// must carry when it is posted; `isDown` distinguishes the press from the
/// release. `TNTCore` owns this plan so the ordering (hold modifiers, press the
/// character, release in reverse) can be asserted in unit tests instead of only
/// living inside the AppKit poster.
public struct VirtualKeyEvent: Equatable, Sendable {
    public let keyCode: CGKeyCode
    public let isDown: Bool
    public let flags: CGEventFlags

    public init(keyCode: CGKeyCode, isDown: Bool, flags: CGEventFlags) {
        self.keyCode = keyCode
        self.isDown = isDown
        self.flags = flags
    }
}

public enum VirtualKeyChord {
    /// Physical modifier key codes: `⌃ 59`, `⌥ 58`, `⇧ 56`, `⌘ 55`.
    public static let controlKey: CGKeyCode = 59
    public static let optionKey: CGKeyCode = 58
    public static let shiftKey: CGKeyCode = 56
    public static let commandKey: CGKeyCode = 55

    /// The events that make up one key press with the given modifiers, in the
    /// order macOS expects them: each modifier key held down (accumulating its
    /// flag), the character key down and up carrying the full flag set, then
    /// each modifier released in reverse with the flag removed again.
    ///
    /// The character events carry the complete flag set themselves, so an app
    /// that only reads flags (not the modifier key stream) still sees ⌘C, and
    /// an app that waits for a real `⌘` keyDown sees that too.
    public static func events(keyCode: CGKeyCode, modifiers: VirtualModifiers) -> [VirtualKeyEvent] {
        var result: [VirtualKeyEvent] = []
        var flags: CGEventFlags = []
        var held: [(CGKeyCode, CGEventFlags)] = []
        for (code, flag) in deviceModifiers(for: modifiers) {
            flags.insert(flag)
            result.append(VirtualKeyEvent(keyCode: code, isDown: true, flags: flags))
            held.append((code, flag))
        }
        result.append(VirtualKeyEvent(keyCode: keyCode, isDown: true, flags: flags))
        result.append(VirtualKeyEvent(keyCode: keyCode, isDown: false, flags: flags))
        for (code, flag) in held.reversed() {
            flags.remove(flag)
            result.append(VirtualKeyEvent(keyCode: code, isDown: false, flags: flags))
        }
        return result
    }

    /// Physical modifier keys in the order macOS holds them.
    public static func deviceModifiers(for modifiers: VirtualModifiers) -> [(CGKeyCode, CGEventFlags)] {
        var pairs: [(CGKeyCode, CGEventFlags)] = []
        if modifiers.contains(.control) { pairs.append((controlKey, .maskControl)) }
        if modifiers.contains(.option) { pairs.append((optionKey, .maskAlternate)) }
        if modifiers.contains(.shift) { pairs.append((shiftKey, .maskShift)) }
        if modifiers.contains(.command) { pairs.append((commandKey, .maskCommand)) }
        return pairs
    }
}
