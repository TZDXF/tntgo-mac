import Combine
import Foundation
import TNTCore

/// Live digitizer-pen status for the settings page, split out of `AppModel`.
///
/// Pen reports arrive at digitizer rate (60–133 Hz). Keeping these `@Published`
/// properties on `AppModel` made every report re-render the whole settings
/// window; as a standalone observable, only the pencil page re-renders, and
/// only at the throttle below. The drawing board does not go through here: it
/// subscribes to `samples`, which still receives every report unchanged.
///
/// `barrelClickSent` doubles as input-pipeline state (it decides whether a
/// contact posts a right click), so `AppModel` writes it directly.
@MainActor
final class PenStatusModel: ObservableObject {
    @Published var barrelClickSent = false
    @Published private(set) var active = false
    @Published private(set) var inRange = false
    @Published private(set) var pressure: UInt16 = 0
    @Published private(set) var tiltX: Int8 = 0
    @Published private(set) var tiltY: Int8 = 0
    @Published private(set) var sample: PenInputSample?

    /// Every decoded pen report, in report order — the drawing board's feed.
    let samples = PassthroughSubject<PenInputSample, Never>()

    private static let statusInterval: TimeInterval = 0.05
    private var lastFlush: TimeInterval = 0

    /// Publishes one report. Status fields flush at ~20 Hz and immediately on
    /// a hover/contact transition; `samples` is forwarded unconditionally.
    func update(pen: PenReport, sample: PenInputSample) {
        samples.send(sample)
        let now = ProcessInfo.processInfo.systemUptime
        let transition = pen.inRange != inRange || pen.isContact != active
        guard transition || now - lastFlush >= Self.statusInterval else { return }
        lastFlush = now
        inRange = pen.inRange
        pressure = pen.pressure
        tiltX = pen.tiltX
        tiltY = pen.tiltY
        active = pen.isContact
        self.sample = sample
    }

    /// Ends an active contact without a report to hang it on (an external
    /// pointer took over the session). Input-pipeline entry point, not UI.
    func endContact() {
        active = false
    }

    func reset() {
        barrelClickSent = false
        active = false
        inRange = false
        pressure = 0
        tiltX = 0
        tiltY = 0
        sample = nil
        lastFlush = 0
    }
}
