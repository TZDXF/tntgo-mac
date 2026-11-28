import Foundation

/// Mask math for the pointer buttons WindowServer still considers pressed after
/// a touchscreen session is cut short. Kept in TNTCore so the bit handling can be
/// tested without posting events into the live WindowServer state.
public enum PointerButtonRecovery {
    /// The physical left/right/middle buttons occupy bits 0...2 and are owned by
    /// `EventPoster.releaseInputs()`. Higher bits come from digitizer contacts:
    /// a native touch forwarded by the dext is not paired by the app, so
    /// unplugging the display mid-contact strands the pressed bit (observed as
    /// bit 29) and blocks window drags in third-party apps until it is released.
    public static func strandedDigitizerButtons(pressed: Int) -> [Int] {
        var buttons: [Int] = []
        // Shift the physical buttons away so bit 0 of the mask is button 3.
        var mask = UInt(bitPattern: pressed) >> 3
        var index = 3
        while mask != 0 {
            if mask & 1 != 0 {
                buttons.append(index)
            }
            mask >>= 1
            index += 1
        }
        return buttons
    }
}
