import CoreGraphics

/// Metrics of the macOS Accessibility Keyboard — the system virtual keyboard
/// the app shows instead of drawing its own.
///
/// The values are measured from the live `AXAssistiveControlPanel` window on
/// macOS 27 at 100% zoom. The panel is the system's own floating keyboard; the
/// app only decides when it is visible and where it goes, so the placement
/// solver still needs a stable preferred size.
public enum SystemKeyboardMetrics {
    /// Natural size of the Accessibility Keyboard panel in its normal typing
    /// layout (the "ANSI small" panel), measured from the AX window.
    public static let defaultSize = CGSize(width: 598, height: 280)

    /// Width follows height so the key grid keeps its shape when the auto
    /// placement has to shrink the panel beside a focused field.
    public static let aspectRatio: CGFloat = defaultSize.width / defaultSize.height

    /// The panel refuses to shrink below this height; below it the keyboard
    /// stops scaling and stays at its minimum.
    public static let minimumHeight: CGFloat = 180

    /// The system caps the panel at this height (measured 380 pt). The solver
    /// never asks for anything larger, but the value documents the ceiling the
    /// AX resize enforces.
    public static let maximumHeight: CGFloat = 380
}
