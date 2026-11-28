/*
 * TNTGoRingLayout.h
 *
 * The private memory layout behind the opaque TNTGoRing handle. Only the
 * transport implementation (TNTGoRingC.c, compiled into both the driver and
 * the app) includes this header, so the driver and the app share one
 * definition and clients cannot accidentally depend on offsets.
 */
#ifndef TNTGO_RING_LAYOUT_H
#define TNTGO_RING_LAYOUT_H

#include <stddef.h>

#include "TNTGoRingC.h"

/* 'TGOR'; rejects memory that is not our ring. */
#define TNTGO_RING_MAGIC    0x54474F52u
/* Bumped whenever the layout below changes. */
#define TNTGO_RING_VERSION  2u

/* POSIX shared memory is the primary backend. */
#define TNTGO_RING_SHM_NAME      "/tntgo_softwarevolume_pcm"
/* Fallback: the file the sandboxed audio driver host is allowed to write.
 * Keeping the candidate order identical on both sides is why transport
 * selection lives in TNTGoRingC.c. */
#define TNTGO_RING_FALLBACK_PATH "/Library/Preferences/Audio/Data/dev.tntgo.mac.softwarevolume.pcm"

struct TNTGoRing
{
    uint32_t magic;
    uint32_t version;
    uint32_t channels;
    uint32_t sampleRate;
    uint32_t capacityFrames;
    uint32_t headerBytes;

    /* Absolute frame counters: only the driver advances writeFrame, only the
     * app advances readFrame. */
    uint64_t writeFrame;
    uint64_t readFrame;

    uint32_t heartbeat;
    /* Frames the driver dropped because the app did not drain in time. */
    uint32_t overrunFrames;
    /* Frames the app filled with silence because the driver fell behind. */
    uint32_t underrunFrames;
    /* Frames the app skipped to keep the playback latency bounded while the
       driver clock and the USB speaker clock drift apart. */
    uint32_t driftFrames;
    uint32_t flags;
    uint32_t transport;

    /* Creation stamp of the ring, in host ticks, written once by the producer.
     * The app uses it to pick the newest ring when a stale one from an earlier
     * session is still mapped (see tntgo_ring_attach). */
    uint64_t producerSession;

    uint32_t reserved[2];

    /* Interleaved float32, capacityFrames * channels. */
    float data[TNTGO_RING_CAPACITY_FRAMES * TNTGO_RING_CHANNELS];
};

#endif /* TNTGO_RING_LAYOUT_H */
