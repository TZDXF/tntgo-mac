import Foundation
import XCTest
import TNTGoRingC

/// Transport-level tests for the shared ring that carries the software-volume
/// PCM from the HAL plug-in to the app. These run in the ordinary test process:
/// the ring is created and attached through the same public API both halves use,
/// so the frame arithmetic, gain application and starvation behaviour are
/// verified without installing a driver.
final class RingTransportTests: XCTestCase {
    private var producer: OpaquePointer?
    private var isolatedShmName: String?
    private var isolatedFallbackPath: String?

    override func setUp() {
        super.setUp()
        // Never touch the production ring while the installed HAL driver is
        // running. A test that unlinks its shm object leaves the driver holding
        // an unreachable mapping and breaks software volume until restart.
        let identifier = UUID().uuidString
        let shmName = "/tntgo_softwarevolume_pcm_test_\(identifier)"
        let fallbackPath = NSTemporaryDirectory()
            + "dev.tntgo.mac.softwarevolume_test_\(identifier).pcm"
        isolatedShmName = shmName
        isolatedFallbackPath = fallbackPath
        setenv("TNTGO_RING_SHM_NAME", shmName, 1)
        setenv("TNTGO_RING_FALLBACK_PATH", fallbackPath, 1)

        producer = tntgo_ring_create()
        XCTAssertNotNil(producer)
    }

    override func tearDown() {
        if let producer {
            tntgo_ring_release(producer)
        }
        producer = nil
        tntgo_ring_remove_backing_store()
        if let isolatedShmName {
            shm_unlink(isolatedShmName)
        }
        if let isolatedFallbackPath {
            unlink(isolatedFallbackPath)
        }
        unsetenv("TNTGO_RING_SHM_NAME")
        unsetenv("TNTGO_RING_FALLBACK_PATH")
        isolatedShmName = nil
        isolatedFallbackPath = nil
        super.tearDown()
    }

    func testConsumerAttachesTheRingTheDriverCreated() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("consumer could not attach the ring")
        }
        defer { tntgo_ring_release(consumer) }

        XCTAssertEqual(tntgo_ring_load_write_frame(consumer), tntgo_ring_load_write_frame(producer))
        XCTAssertEqual(tntgo_ring_load_read_frame(consumer), 0)
        XCTAssertNotEqual(tntgo_ring_transport(consumer), 0)
    }

    func testFramesRoundTripInOrder() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        let frames: UInt32 = 256
        var source = [Float](repeating: 0, count: Int(frames) * 2)
        for index in 0..<source.count {
            source[index] = Float(index)
        }
        source.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, frames, 1.0)
            }
        }

        var destination = [Float](repeating: -1, count: Int(frames) * 2)
        destination.withUnsafeMutableBufferPointer { buffer in
            let copied = tntgo_ring_read_frames(consumer, buffer.baseAddress, frames)
            XCTAssertEqual(copied, frames)
        }
        XCTAssertEqual(destination, source)
        XCTAssertEqual(tntgo_ring_load_underrun(consumer), UInt32(0))
    }

    func testGainScalesEverySampleIncludingTheWraparound() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        // Move the read/write cursors close to the end of the buffer so the
        // next write crosses the wraparound boundary.
        let capacityFrames = Int(TNTGO_RING_CAPACITY_FRAMES)
        let smallFrames: UInt32 = 1024
        let filler = [Float](repeating: 0.25, count: Int(smallFrames) * 2)
        filler.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, smallFrames, 0.5)
            }
        }
        // Drain, then jump the producer to the last chunk before the boundary
        // by writing almost a full ring.
        var drain = [Float](repeating: 0, count: Int(smallFrames) * 2)
        drain.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames(consumer, buffer.baseAddress, smallFrames)
        }
        XCTAssertEqual(drain.first, 0.125)

        let bigFrames = UInt32(capacityFrames - 16)
        let big = [Float](repeating: 0.5, count: Int(bigFrames) * 2)
        big.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, bigFrames, 0.5)
            }
        }
        var drop = [Float](repeating: 0, count: Int(bigFrames) * 2)
        drop.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames(consumer, buffer.baseAddress, bigFrames)
        }
        XCTAssertEqual(drop.first, 0.25)

        // This write wraps: it must still be scaled, with no garbage at the
        // boundary.
        let crossingFrames: UInt32 = 32
        let crossing = [Float](repeating: 0.8, count: Int(crossingFrames) * 2)
        crossing.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, crossingFrames, 0.5)
            }
        }
        var crossed = [Float](repeating: -1, count: Int(crossingFrames) * 2)
        crossed.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames(consumer, buffer.baseAddress, crossingFrames)
        }
        XCTAssertEqual(crossed.first ?? 0, 0.4, accuracy: 0.0001)
        XCTAssertEqual(crossed.last ?? 0, 0.4, accuracy: 0.0001)
        XCTAssertFalse(crossed.contains(-1))
    }

    func testFullGainOfZeroProducesSilence() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        let frames: UInt32 = 512
        let source = [Float](repeating: 0.9, count: Int(frames) * 2)
        source.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, frames, 0.0)
            }
        }
        var destination = [Float](repeating: 1, count: Int(frames) * 2)
        destination.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames(consumer, buffer.baseAddress, frames)
        }
        XCTAssertEqual(destination.max(), 0)
    }

    func testStarvedConsumerGetsSilenceAndCountsUnderruns() {
        guard let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        let frames: UInt32 = 480
        var destination = [Float](repeating: 1, count: Int(frames) * 2)
        destination.withUnsafeMutableBufferPointer { buffer in
            let copied = tntgo_ring_read_frames(consumer, buffer.baseAddress, frames)
            XCTAssertEqual(copied, 0)
        }
        XCTAssertEqual(destination.max(), 0)
        XCTAssertEqual(tntgo_ring_load_underrun(consumer), UInt32(frames))
    }

    func testProducerDropsNewFramesWhenTheConsumerFallsBehind() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        let capacityFrames = Int(TNTGO_RING_CAPACITY_FRAMES)
        let frames: UInt32 = UInt32(capacityFrames)
        let source = [Float](repeating: 0.5, count: Int(frames) * 2 * 2)
        var written: UInt32 = 0
        source.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                written = tntgo_ring_write_frames(producer, base, frames, 1.0)
            }
        }
        XCTAssertEqual(written, frames)
        // The second write must not overwrite unread audio.
        let more = [Float](repeating: 0.75, count: 1024)
        more.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, 512, 1.0)
            }
        }
        XCTAssertGreaterThan(tntgo_ring_load_overrun(consumer), UInt32(0))

        // The oldest audio is still intact.
        var destination = [Float](repeating: 0, count: 8)
        destination.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames(consumer, buffer.baseAddress, 4)
        }
        XCTAssertEqual(destination.first, 0.5)
    }

    func testSeekingToTheWriteHeadDiscardsStaleAudio() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        // Audio captured while the app was not routing must not be replayed.
        let stale = [Float](repeating: 1, count: 256 * 2)
        stale.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, 256, 1.0)
            }
        }
        tntgo_ring_seek_to_write_head(consumer)
        XCTAssertEqual(
            tntgo_ring_load_read_frame(consumer),
            tntgo_ring_load_write_frame(consumer)
        )

        var destination = [Float](repeating: 1, count: 64)
        destination.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames(consumer, buffer.baseAddress, 32)
        }
        XCTAssertEqual(destination.max(), 0)
    }

    func testBacklogBeyondTheTargetSkipsTheOldestAudio() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        // Two seconds of audio queued while the speaker only asks for one
        // buffer per cycle: the route must skip ahead instead of playing
        // seconds-old sound.
        let queuedFrames: UInt32 = 4096
        var source = [Float](repeating: 0, count: Int(queuedFrames) * 2)
        for index in 0..<source.count { source[index] = Float(index) }
        source.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, queuedFrames, 1.0)
            }
        }

        let targetBacklog = UInt32(TNTGO_RING_TARGET_BACKLOG_FRAMES)
        let requestFrames: UInt32 = 480
        var destination = [Float](repeating: -1, count: Int(requestFrames) * 2)
        destination.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames_with_backlog(
                consumer, buffer.baseAddress, requestFrames, targetBacklog
            )
        }
        // The first sample must come from near the write head, not from the
        // beginning of the backlog.
        XCTAssertGreaterThan(destination.first ?? -1, (Float(queuedFrames) - 480 - 2048 - 1))
        XCTAssertEqual(tntgo_ring_load_drift(consumer),
                       queuedFrames - requestFrames - targetBacklog)
    }

    func testEveryRingCarriesItsCreationSession() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }
        // A stale ring from an earlier session must be distinguishable from the
        // live one; the session stamp is what `tntgo_ring_attach` compares.
        XCTAssertNotEqual(tntgo_ring_load_producer_session(producer), 0)
        XCTAssertEqual(
            tntgo_ring_load_producer_session(producer),
            tntgo_ring_load_producer_session(consumer)
        )
    }

    func testSessionStampSurvivesReboots() {
        // A session stamp must be comparable across boots, because the file
        // fallback ring is written to disk and survives a reboot while shm does
        // not. Uptime restarts at zero on every boot, so the stamp is anchored to
        // the kernel boot time instead: two stamps a moment apart still order, and
        // the value sits far above any plausible one-boot uptime counter.
        let first = tntgo_ring_producer_session_stamp()
        let second = tntgo_ring_producer_session_stamp()
        XCTAssertNotEqual(first, 0)
        XCTAssertGreaterThanOrEqual(second, first)
        // Boot time in microseconds is at least a few hundred million for any
        // real Mac (i.e. well above 2020), and no boot lasts that long in
        // uptime-based ticks, so a stale stamp from an earlier boot cannot mask
        // the live ring of this boot.
        XCTAssertGreaterThan(first, 100_000_000_000)
    }

    func testAttachPrefersTheNewerSessionWhenBothBackendsSurvive() {
        // Rule used by attach when a leftover ring (shm the sandboxed driver
        // could not unlink) sits next to the live one: the newer session wins,
        // and only a tie falls to the file ring.
        XCTAssertNotEqual(tntgo_ring_prefer_file_ring(100, 200), 0)
        XCTAssertEqual(tntgo_ring_prefer_file_ring(200, 100), 0)
        XCTAssertNotEqual(tntgo_ring_prefer_file_ring(150, 150), 0)
    }

    func testFileBackendIsUsableWhenSharedMemoryIsRefused() {
        // `TNTGO_RING_FORCE_FILE` is how the file fallback (the path the HAL
        // driver host is allowed to write when POSIX shm is denied) is proven:
        // the producer takes the file backend, and a consumer still attaches.
        setenv("TNTGO_RING_FORCE_FILE", "1", 1)
        defer { unsetenv("TNTGO_RING_FORCE_FILE") }

        guard let fileRing = tntgo_ring_create() else {
            return XCTFail("file backend unavailable")
        }
        defer { tntgo_ring_release(fileRing) }
        XCTAssertEqual(tntgo_ring_transport(fileRing), UInt32(TNTGO_RING_TRANSPORT_FILE))

        guard let consumer = tntgo_ring_attach() else {
            return XCTFail("consumer could not attach the file ring")
        }
        defer { tntgo_ring_release(consumer) }
        XCTAssertEqual(
            tntgo_ring_load_producer_session(consumer),
            tntgo_ring_load_producer_session(fileRing)
        )

        let frames: UInt32 = 64
        let source = [Float](repeating: 0.25, count: Int(frames) * 2)
        source.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(fileRing, base, frames, 1.0)
            }
        }
        var destination = [Float](repeating: 1, count: Int(frames) * 2)
        destination.withUnsafeMutableBufferPointer { buffer in
            _ = tntgo_ring_read_frames(consumer, buffer.baseAddress, frames)
        }
        XCTAssertEqual(destination.first ?? 0, 0.25)
    }

    func testCycleHeartbeatAndMuteFlagArePublishedToTheConsumer() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        defer { tntgo_ring_release(consumer) }

        XCTAssertEqual(tntgo_ring_load_heartbeat(consumer), UInt32(0))
        tntgo_ring_note_cycle(producer, UInt32(TNTGO_RING_FLAG_MUTED))
        XCTAssertEqual(tntgo_ring_load_heartbeat(consumer), UInt32(1))
        XCTAssertEqual(tntgo_ring_load_flags(consumer) & UInt32(TNTGO_RING_FLAG_MUTED), UInt32(TNTGO_RING_FLAG_MUTED))
        tntgo_ring_note_cycle(producer, 0)
        XCTAssertEqual(tntgo_ring_load_heartbeat(consumer), UInt32(2))
        XCTAssertEqual(tntgo_ring_load_flags(consumer) & UInt32(TNTGO_RING_FLAG_MUTED), 0)
    }

    func testCreatingAgainDiscardsTheObsoleteRing() {
        guard let producer, let consumer = tntgo_ring_attach() else {
            return XCTFail("ring unavailable")
        }
        let stale = [Float](repeating: 1, count: 32 * 2)
        stale.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                _ = tntgo_ring_write_frames(producer, base, 32, 1.0)
            }
        }
        XCTAssertGreaterThan(tntgo_ring_load_write_frame(consumer), 0)

        // A second create (a new plug-in load) must reset the counters so the
        // app cannot replay audio from the previous driver instance.
        let replacement = tntgo_ring_create()
        XCTAssertNotNil(replacement)
        if let replacement {
            XCTAssertEqual(tntgo_ring_load_write_frame(replacement), 0)
            XCTAssertEqual(tntgo_ring_load_read_frame(replacement), 0)
            tntgo_ring_release(replacement)
        }
        tntgo_ring_release(consumer)
    }
}
