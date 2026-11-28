import Foundation

/// One decoded touchpad contact report together with the time it arrived.
///
/// The device sends **one report per contact**, so several reports sharing one
/// `scanTime` are the same physical sample. `TrackpadFrameBuilder` groups those
/// reports into a `TrackpadTick`; the gesture engine keeps consuming them one by
/// one so the existing action timeline (and every timing threshold) is
/// unchanged, but multi-contact geometry can now be evaluated per tick instead
/// of on a half-updated contact set.
public struct TrackpadContactSample: Equatable, Sendable {
    public let report: TouchpadReport
    public let timestamp: TimeInterval

    public init(report: TouchpadReport, timestamp: TimeInterval) {
        self.report = report
        self.timestamp = timestamp
    }

    public var contactID: UInt8 { report.contactID }
    public var tipSwitch: Bool { report.tipSwitch }
    /// The descriptor's Touch Valid (`0x47`) bit. The frame layer does not
    /// filter on it yet: S0 has to record whether the "empty slot" the device
    /// sends (`id=0 & tip=0`) also clears this bit before it can be used.
    public var confidence: Bool { report.confidence }
    public var scanTime: UInt16 { report.scanTime }
    public var button: Bool { report.button }
    public var point: InputPoint { InputPoint(x: Double(report.x), y: Double(report.y)) }
}

/// All contact samples the device reported with one `scanTime`.
///
/// `activeContacts` applies "later sample wins" per contact id, so a tick that
/// contains both the tip-on and tip-off report of a finger resolves to the last
/// state the device sent for that finger. The resolved list is computed once
/// when the tick is built, because the probe asks for a tick after every report
/// and a per-report recomputation over the whole sample array is quadratic.
public struct TrackpadTick: Equatable, Sendable {
    public let scanTime: UInt16
    /// Every report that belongs to this tick. **After a limit rollover the
    /// carried contacts appear in both the closed tick and its successor**,
    /// because the device sent them once; walking `samples` to measure per-frame
    /// travel or a frame total therefore double counts. Use `activeContacts`
    /// (the resolved contact set) for anything per-frame.
    public let samples: [TrackpadContactSample]
    /// True when this tick was closed by `TrackpadFrameBuilder.Limits` rather
    /// than by the device moving on to a new `scanTime`. A partial tick can hold
    /// only some of the fingers that were really down, yet still reports
    /// two-contact geometry — a recognizer must require `isComplete` before
    /// trusting a distance or an angle.
    public let isPartial: Bool
    /// False for the tick the builder is still filling (`currentTick`). Until the
    /// device moves on to a new `scanTime`, more fingers of **this same frame**
    /// may still arrive, so a half-filled tick can look exactly like a two-finger
    /// frame. Recognition therefore only ever sees closed ticks (through
    /// `TrackpadGestureEngine.lastCompletedTick`); `currentTick` is for diagnostics.
    public let isClosed: Bool
    private let resolvedContacts: [TrackpadContactSample]

    init(
        scanTime: UInt16,
        samples: [TrackpadContactSample],
        activeContacts: [TrackpadContactSample]? = nil,
        isPartial: Bool = false,
        isClosed: Bool = true
    ) {
        self.scanTime = scanTime
        self.samples = samples
        self.isPartial = isPartial
        self.isClosed = isClosed
        self.resolvedContacts = activeContacts ?? Self.resolve(samples)
    }

    /// A tick a recognizer may trust: closed by the device (not the still-open
    /// one) and not truncated by `Limits`.
    public var isComplete: Bool { isClosed && !isPartial }

    /// "Later sample wins", first-seen order, contacts still touching.
    public static func resolve(_ samples: [TrackpadContactSample]) -> [TrackpadContactSample] {
        var latest: [UInt8: TrackpadContactSample] = [:]
        var order: [UInt8] = []
        for sample in samples {
            if latest[sample.contactID] == nil { order.append(sample.contactID) }
            latest[sample.contactID] = sample
        }
        return order.compactMap { latest[$0] }.filter(\.tipSwitch)
    }

    /// Samples still touching, one per contact id, in first-seen order.
    public var activeContacts: [TrackpadContactSample] { resolvedContacts }

    public var activeContactIDs: Set<UInt8> { Set(resolvedContacts.map(\.contactID)) }

    public var contactCount: Int { resolvedContacts.count }

    /// How many distinct contacts this tick **ever** saw down, ignoring the
    /// "later sample wins" resolution. This is the report-level count: an empty-slot
    /// report (`id=0 & tip=0`) that arrives after a real finger 0 hides it from
    /// `contactCount`, but not from this. Statistics that answer "how many fingers
    /// fit on the pad" must use this or a per-report count, never `contactCount`.
    public var peakContactCount: Int { peakContactIDs.count }

    /// The contact ids that were **ever** down in this tick, i.e. the set behind
    /// `peakContactCount`. Report the finger count and the ids from this same
    /// set, otherwise a line reads `contacts=4 ids=[1,2,3]`.
    public var peakContactIDs: Set<UInt8> {
        var ids: Set<UInt8> = []
        for sample in samples where sample.tipSwitch { ids.insert(sample.contactID) }
        return ids
    }

    /// When this tick and `previous` are two halves of **one physical
    /// contact**, rather than two device frames.
    ///
    /// `Limits` splits a slow frame into two ticks that share one `scanTime`; the
    /// second half is carried over and can therefore look `isComplete`. A
    /// recognizer that fires per tick would then fire twice for one gesture, so
    /// it must require `scanTime != previous.scanTime` (this helper) before
    /// treating a closed tick as new input.
    public func isContinuationOf(_ previous: TrackpadTick?) -> Bool {
        guard let previous else { return false }
        return scanTime == previous.scanTime
    }

    /// Centroid of the contacts still down in this tick.
    public var centroid: InputPoint? {
        let points = resolvedContacts.map(\.point)
        guard !points.isEmpty else { return nil }
        let total = points.reduce(InputPoint.zero, +)
        return InputPoint(x: total.x / Double(points.count), y: total.y / Double(points.count))
    }

    /// The two contacts with the smallest ids, ordered by id.
    ///
    /// Ordering by id instead of by arrival is what keeps rotation monotonic:
    /// the device may report the same pair in either order within one tick, and
    /// arrival order would flip the vector by 180° between two ticks that see
    /// the exact same fingers.
    private var canonicalPairPoints: (InputPoint, InputPoint)? {
        let points = resolvedContacts
            .sorted { $0.contactID < $1.contactID }
            .map(\.point)
        guard points.count == 2 else { return nil }
        return (points[0], points[1])
    }

    /// Distance between the two contacts still down. Two-finger pinch and
    /// rotate both need it, and both want an untorn contact pair, which is why
    /// it is evaluated per tick rather than per report.
    public var firstTwoContactDistance: Double? {
        // Withheld while the tick is still open: a frame whose remaining
        // fingers have not been reported yet can momentarily look like a valid
        // two-contact pair, and a recognizer must never see that.
        guard isClosed, let pair = canonicalPairPoints else { return nil }
        return (pair.1 - pair.0).length
    }

    /// Angle of the vector from the lower-id contact to the higher-id contact,
    /// in radians. Stable under report order.
    public var firstTwoContactAngle: Double? {
        guard isClosed, let pair = canonicalPairPoints else { return nil }
        let dx = pair.1.x - pair.0.x
        let dy = pair.1.y - pair.0.y
        guard dx != 0 || dy != 0 else { return nil }
        return atan2(dy, dx)
    }
}

/// Result of appending one report to `TrackpadFrameBuilder`.
///
/// Every call carries exactly one sample, so streaming consumers (the gesture
/// engine) keep the report-level cadence they have always had. The tick
/// bookkeeping (`startsNewTick` / `completedTick`) is the information a
/// multi-contact recognizer needs and which plain per-report processing cannot
/// recover.
public struct TrackpadFrameUpdate: Equatable, Sendable {
    /// Monotonic tick counter, so consumers can tell ticks apart even though
    /// `scanTime` wraps at 65536.
    public let tickIndex: UInt64
    public let scanTime: UInt16
    public let startsNewTick: Bool
    /// The tick that just ended, when this sample began a new one.
    public let completedTick: TrackpadTick?
    /// The counter value of the tick that just ended — its own index, not the
    /// index of the tick this sample started. Logging the new index would
    /// mislabel every closed frame by one.
    public let completedTickIndex: UInt64?
    /// True when this tick was closed by `Limits` rather than by a new
    /// `scanTime`, i.e. the device stopped advancing its scan counter.
    public let isRollover: Bool
    public let sample: TrackpadContactSample

    public init(
        tickIndex: UInt64,
        scanTime: UInt16,
        startsNewTick: Bool,
        completedTick: TrackpadTick?,
        completedTickIndex: UInt64?,
        isRollover: Bool,
        sample: TrackpadContactSample
    ) {
        self.tickIndex = tickIndex
        self.scanTime = scanTime
        self.startsNewTick = startsNewTick
        self.completedTick = completedTick
        self.completedTickIndex = completedTickIndex
        self.isRollover = isRollover
        self.sample = sample
    }
}

/// Groups per-contact reports into `scanTime` ticks.
///
/// The device documents `ContactCount` but sometimes writes 0 into it, so the
/// group boundary has to come from `scanTime`: a report whose `scanTime` differs
/// from the current tick starts the next tick and closes the current one. A
/// `scanTime` that repeats after an unrelated value simply starts a fresh tick,
/// which also covers 16-bit wraparound.
///
/// A stalled `scanTime` — the descriptor's `ScanTime` unit declaration is invalid
/// (`0x1001` / `0x0010`), so the real scan period cannot be derived from it —
/// would otherwise leave one tick open forever. `Limits` closes and rolls over
/// such a tick on the sample count or on elapsed time, taking the sample
/// timestamps that were already stored for that purpose. The rollover keeps the
/// contacts that are still down so a static multi-finger hold does not lose its
/// geometry.
public struct TrackpadFrameBuilder: Sendable {
    /// Safety limits for a tick that never sees a new `scanTime`.
    public struct Limits: Equatable, Sendable {
        /// A real tick carries one report per contact, and the descriptor
        /// declares at most 6 contact ids. 64 leaves room for a full hand plus
        /// repeats before the rollover fires.
        public var maximumSamplesPerTick: Int
        /// Cap on tick duration. No legitimate tick spans this long even at
        /// ~100 Hz reporting; the value only exists to break a stalled
        /// `scanTime`.
        public var maximumTickDuration: TimeInterval

        public init(maximumSamplesPerTick: Int = 64, maximumTickDuration: TimeInterval = 0.05) {
            self.maximumSamplesPerTick = maximumSamplesPerTick
            self.maximumTickDuration = maximumTickDuration
        }
    }

    public let limits: Limits

    public private(set) var currentScanTime: UInt16?
    public private(set) var currentSamples: [TrackpadContactSample] = []
    /// Incremental "last sample wins" state, so resolving the current tick is
    /// O(contacts) instead of O(samples).
    private var currentContacts: [UInt8: TrackpadContactSample] = [:]
    private var currentOrder: [UInt8] = []
    /// Every contact id that was down at any point in the open tick, so the
    /// report-level "how many fingers" answer is available without walking the
    /// samples. Mirrors `TrackpadTick.peakContactCount`.
    private var currentPeakIDs: Set<UInt8> = []
    private var tickStartedAt: TimeInterval = 0
    /// Incremented for every tick that starts; 0 while no tick has started.
    public private(set) var tickIndex: UInt64 = 0

    public init(limits: Limits = Limits()) {
        self.limits = limits
    }

    /// Contacts still down in the open tick. Cheap on purpose: the probe reads
    /// this after every report.
    public var currentActiveContacts: [TrackpadContactSample] {
        currentOrder.compactMap { currentContacts[$0] }.filter(\.tipSwitch)
    }

    /// Report-level finger count of the open tick: how many distinct contacts
    /// were ever down in it, ignoring later reports that clear the same id.
    /// Cheaper than building `currentTick` after every report.
    public var currentPeakContactCount: Int { currentPeakIDs.count }

    /// The tick still being filled. Explicitly **not** complete and without
    /// two-contact geometry, so no recognizer can gate on a half-reported frame.
    public var currentTick: TrackpadTick? {
        guard let currentScanTime else { return nil }
        return TrackpadTick(
            scanTime: currentScanTime,
            samples: currentSamples,
            activeContacts: currentActiveContacts,
            isClosed: false
        )
    }

    /// Turns the open tick into a closed one at the end of a capture, once no
    /// further report can arrive. Diagnostics only; recognition never calls it.
    public func captureEndSnapshot() -> TrackpadTick? {
        guard let currentScanTime else { return nil }
        return TrackpadTick(
            scanTime: currentScanTime,
            samples: currentSamples,
            activeContacts: currentActiveContacts,
            isClosed: true
        )
    }

    public mutating func reset() {
        self = Self(limits: limits)
    }

    public mutating func append(_ report: TouchpadReport, timestamp: TimeInterval) -> TrackpadFrameUpdate {
        let sample = TrackpadContactSample(report: report, timestamp: timestamp)
        let sameScanTime = currentScanTime == report.scanTime
        let overLimit = sameScanTime && (
            currentSamples.count >= limits.maximumSamplesPerTick
                || sample.timestamp - tickStartedAt >= limits.maximumTickDuration
        )
        let startsNewTick = currentScanTime == nil || !sameScanTime || overLimit

        var completed: TrackpadTick?
        var completedIndex: UInt64?
        if startsNewTick {
            if let previousScanTime = currentScanTime {
                completed = TrackpadTick(
                    scanTime: previousScanTime,
                    samples: currentSamples,
                    activeContacts: currentActiveContacts,
                    // A rollover means the device stopped advancing its scan
                    // counter, so this tick may hold only some of the fingers.
                    isPartial: overLimit
                )
                completedIndex = tickIndex
            }
            // A limit rollover keeps the same `scanTime` and the same fingers:
            // carrying the contacts over is what makes a stalled stream still
            // look like a multi-finger hold instead of an empty tick.
            let carried = overLimit ? currentActiveContacts : []
            currentScanTime = report.scanTime
            currentSamples = carried
            currentContacts = [:]
            currentOrder = []
            currentPeakIDs = []
            for carriedSample in carried { remember(carriedSample) }
            tickIndex += 1
            tickStartedAt = sample.timestamp
        }

        currentSamples.append(sample)
        remember(sample)
        return TrackpadFrameUpdate(
            tickIndex: tickIndex,
            scanTime: report.scanTime,
            startsNewTick: startsNewTick,
            completedTick: completed,
            completedTickIndex: completedIndex,
            isRollover: overLimit,
            sample: sample
        )
    }

    private mutating func remember(_ sample: TrackpadContactSample) {
        if currentContacts[sample.contactID] == nil { currentOrder.append(sample.contactID) }
        currentContacts[sample.contactID] = sample
        if sample.tipSwitch { currentPeakIDs.insert(sample.contactID) }
    }
}

/// Log lines the diagnostic probe prints, kept in `TNTCore` so their shape is
/// unit-tested instead of drifting away from the external analyzer.
///
/// `s0-analyze.py` (the S0 capture analyzer) parses `tip`, `confidence` and
/// `button` as single digits, so these must never print Swift's `true`/`false`.
public enum TrackpadProbeLog {
    public static func padLine(_ report: TouchpadReport) -> String {
        " PAD id=\(report.contactID) tip=\(report.tipSwitch ? 1 : 0) confidence=\(report.confidence ? 1 : 0) x=\(report.x) y=\(report.y) count=\(report.contactCount) button=\(report.button ? 1 : 0) scan=\(report.scanTime)"
    }

    /// One `TICK` diagnostic line. `contacts` and `ids` both come from
    /// `peakContactIDs`, so they always agree: the resolved set can hide a finger
    /// behind a trailing empty-slot report and would print `contacts=4 ids=[1,2,3]`.
    public static func tickLine(
        index: UInt64,
        tick: TrackpadTick
    ) -> String {
        let ids = tick.peakContactIDs.sorted()
        let span = tick.firstTwoContactDistance.map { String(format: "%.0f", $0) } ?? "-"
        let partial = tick.isPartial ? " partial=1" : ""
        return "TICK \(index) scan=\(tick.scanTime) contacts=\(ids.count) ids=\(ids) firstTwoSpan=\(span)\(partial)"
    }

    /// One `PADSTALL` diagnostic line, printed when a `scanTime` stops advancing.
    public static func stallLine(report: TouchpadReport, run: Int, reports: Int) -> String {
        "PADSTALL scan=\(report.scanTime) run=\(run) reports=\(reports) — scanTime 未推进，已连续 \(run) 条报文；分析器会把它们并成一帧"
    }

    /// The analyzer's own framing rule spans the whole log line, so the probe
    /// prefix is part of the contract too: `<timestamp> page=0x1 usage=0x6 …`.
    public static func logLine(
        timestamp: String,
        usagePage: Int,
        usage: Int,
        reportID: UInt8,
        hex: String,
        decoded: String
    ) -> String {
        "\(timestamp) page=0x\(String(usagePage, radix: 16)) usage=0x\(String(usage, radix: 16)) id=\(reportID) [\(hex)]\(decoded)"
    }
}

/// Counts how many reports in a row share one stalled `scanTime`.
///
/// The external S0 analyzer groups only by `scanTime` and has no such fallback,
/// so a device that freezes its scan counter would hand the user a log where a
/// whole capture collapses into one frame. The probe prints one warning per run
/// so that case is visible in the captured log instead of silently corrupting
/// the analysis.
public struct TrackpadStallWatchdog: Equatable, Sendable {
    /// Reports in one stalled run that trigger the warning. Comfortably above a
    /// real multi-finger frame (a tick carries one report per finger, at most 6
    /// contact ids), so a healthy capture never prints it.
    public static let defaultWarningRun = 32

    public let warningRun: Int
    public private(set) var currentRun = 0
    public private(set) var maximumRun = 0
    public private(set) var warnings = 0
    private var previousScanTime: UInt16?

    public init(warningRun: Int = TrackpadStallWatchdog.defaultWarningRun) {
        self.warningRun = warningRun
    }

    /// Returns true exactly when this report crosses `warningRun` repeats of the
    /// same `scanTime`.
    ///
    /// Counts repeats of the **same** `scanTime` value, not "reports since the
    /// last tick started": `Limits` keeps closing ticks inside a stalled stream
    /// (every rollover used to reset the counter), so a report period above
    /// ~1.56 ms would never reach the threshold even though the analyzer merges
    /// the whole capture into one frame.
    public mutating func record(scanTime: UInt16) -> Bool {
        defer { previousScanTime = scanTime }
        guard previousScanTime == scanTime else {
            currentRun = 0
            return false
        }
        currentRun += 1
        maximumRun = max(maximumRun, currentRun)
        if currentRun == warningRun {
            warnings += 1
            return true
        }
        return false
    }
}
