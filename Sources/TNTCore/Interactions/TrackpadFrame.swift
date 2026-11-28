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
    public var confidence: Bool { report.confidence }
    public var scanTime: UInt16 { report.scanTime }
    public var button: Bool { report.button }
    public var point: InputPoint { InputPoint(x: Double(report.x), y: Double(report.y)) }
}

/// All contact samples the device reported with one `scanTime`.
///
/// `activeContacts` applies "later sample wins" per contact id, so a tick that
/// contains both the tip-on and tip-off report of a finger resolves to the last
/// state the device sent for that finger.
public struct TrackpadTick: Equatable, Sendable {
    public let scanTime: UInt16
    public let samples: [TrackpadContactSample]

    public init(scanTime: UInt16, samples: [TrackpadContactSample]) {
        self.scanTime = scanTime
        self.samples = samples
    }

    /// Samples still touching, one per contact id, in first-seen order.
    public var activeContacts: [TrackpadContactSample] {
        var seen: Set<UInt8> = []
        var latest: [UInt8: TrackpadContactSample] = [:]
        var order: [UInt8] = []
        for sample in samples {
            if !seen.contains(sample.contactID) { order.append(sample.contactID) }
            seen.insert(sample.contactID)
            latest[sample.contactID] = sample
        }
        return order.compactMap { latest[$0] }.filter(\.tipSwitch)
    }

    public var activeContactIDs: Set<UInt8> { Set(activeContacts.map(\.contactID)) }

    public var contactCount: Int { activeContacts.count }

    /// Centroid of the contacts still down in this tick.
    public var centroid: InputPoint? {
        let points = activeContacts.map(\.point)
        guard !points.isEmpty else { return nil }
        let total = points.reduce(InputPoint.zero, +)
        return InputPoint(x: total.x / Double(points.count), y: total.y / Double(points.count))
    }

    /// Distance between the first two contacts still down. Two-finger pinch and
    /// rotate both need it, and both want an untorn contact pair, which is why
    /// it is evaluated per tick rather than per report.
    public var firstTwoContactDistance: Double? {
        let points = activeContacts.map(\.point)
        guard points.count == 2 else { return nil }
        return (points[0] - points[1]).length
    }

    /// Angle of the vector between the first two contacts, in radians.
    public var firstTwoContactAngle: Double? {
        let points = activeContacts.map(\.point)
        guard points.count == 2 else { return nil }
        let dx = points[1].x - points[0].x
        let dy = points[1].y - points[0].y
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
    public let sample: TrackpadContactSample

    public init(
        tickIndex: UInt64,
        scanTime: UInt16,
        startsNewTick: Bool,
        completedTick: TrackpadTick?,
        sample: TrackpadContactSample
    ) {
        self.tickIndex = tickIndex
        self.scanTime = scanTime
        self.startsNewTick = startsNewTick
        self.completedTick = completedTick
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
/// Deliberately no timer: a tick is closed by the next tick's first report, and
/// a stream that stops (all fingers up) leaves the last tick open in the builder
/// — the gesture engine never needed the trailing tick, because it acts on each
/// report as it arrives.
public struct TrackpadFrameBuilder: Sendable {
    public private(set) var currentScanTime: UInt16?
    public private(set) var currentSamples: [TrackpadContactSample] = []
    /// Incremented for every tick that starts; 0 while no tick has started.
    public private(set) var tickIndex: UInt64 = 0

    public init() {}

    public var currentTick: TrackpadTick? {
        guard let currentScanTime else { return nil }
        return TrackpadTick(scanTime: currentScanTime, samples: currentSamples)
    }

    public mutating func reset() {
        self = Self()
    }

    public mutating func append(_ report: TouchpadReport, timestamp: TimeInterval) -> TrackpadFrameUpdate {
        let sample = TrackpadContactSample(report: report, timestamp: timestamp)
        let startsNewTick = currentScanTime != report.scanTime
        var completed: TrackpadTick?
        if startsNewTick {
            if let currentScanTime {
                completed = TrackpadTick(scanTime: currentScanTime, samples: currentSamples)
            }
            currentScanTime = report.scanTime
            currentSamples.removeAll(keepingCapacity: true)
            tickIndex += 1
        }
        currentSamples.append(sample)
        return TrackpadFrameUpdate(
            tickIndex: tickIndex,
            scanTime: report.scanTime,
            startsNewTick: startsNewTick,
            completedTick: completed,
            sample: sample
        )
    }
}
