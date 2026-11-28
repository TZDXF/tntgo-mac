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
    public let samples: [TrackpadContactSample]
    private let resolvedContacts: [TrackpadContactSample]

    public init(
        scanTime: UInt16,
        samples: [TrackpadContactSample],
        activeContacts: [TrackpadContactSample]? = nil
    ) {
        self.scanTime = scanTime
        self.samples = samples
        self.resolvedContacts = activeContacts ?? Self.resolve(samples)
    }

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
        guard let pair = canonicalPairPoints else { return nil }
        return (pair.1 - pair.0).length
    }

    /// Angle of the vector from the lower-id contact to the higher-id contact,
    /// in radians. Stable under report order.
    public var firstTwoContactAngle: Double? {
        guard let pair = canonicalPairPoints else { return nil }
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

    public var currentTick: TrackpadTick? {
        guard let currentScanTime else { return nil }
        return TrackpadTick(
            scanTime: currentScanTime,
            samples: currentSamples,
            activeContacts: currentActiveContacts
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
                    activeContacts: currentActiveContacts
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
    }
}
