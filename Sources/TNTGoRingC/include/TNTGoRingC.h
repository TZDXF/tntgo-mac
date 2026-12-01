/*
 * TNTGoRingC.h
 *
 * Shared-memory PCM transport between the TNT go software-volume HAL plug-in
 * (Audio/TNTGoSoftwareVolume) and the TNT go app.
 *
 * The driver is the single producer: on every IO cycle its WriteMix stage
 * applies the software volume/mute to the mixed stereo frames and pushes them
 * here. The app is the single consumer: it pulls frames and plays them to the
 * physical TNT go USB speaker.
 *
 * Why a shared ring instead of a virtual input stream: macOS 13 has no audio
 * process tap, and reading a loopback device as an input would require a
 * virtual input stream plus microphone permission. The product keeps
 * microphone input on the physical USB endpoint, so the virtual device
 * declares an output stream only and hands its audio over out of band.
 *
 * The struct layout is private to TNTGoRingC.c on purpose: both sides use this
 * opaque handle API, so neither can drift from the other's memory layout.
 * No third-party code is involved; see THIRD_PARTY_NOTICES.md.
 *
 * Copyright (c) 2026 TZDXF. Own implementation.
 */
#ifndef TNTGO_RING_C_H
#define TNTGO_RING_C_H

#include <stdint.h>

/* Ring format. Both halves of the route are fixed at 48 kHz stereo float32,
 * which is the canonical HAL format, so no resampling or conversion happens
 * anywhere in the path. */
#define TNTGO_RING_SAMPLE_RATE      48000u
#define TNTGO_RING_CHANNELS         2u
/* 32768 frames ~= 683 ms at 48 kHz: enough slack for a UI hiccup, small enough
 * that a drift-related backlog cannot become audible latency. A power of two
 * keeps the wraparound a mask on both sides of the ring. */
#define TNTGO_RING_CAPACITY_FRAMES  32768u
/* Backlog, in frames, the route keeps in the ring before it starts skipping the
 * oldest audio (~43 ms at 48 kHz). Big enough to absorb scheduling hiccups and
 * the driver's buffer granularity, small enough that a clock mismatch cannot
 * turn into audible latency. */
#define TNTGO_RING_TARGET_BACKLOG_FRAMES  2048u

/* Which backend produced the live ring; reported by the status UI. */
enum
{
    TNTGO_RING_TRANSPORT_NONE = 0,
    TNTGO_RING_TRANSPORT_SHM  = 1,
    TNTGO_RING_TRANSPORT_FILE = 2
};

/* Flags mirrored from the driver into the ring header. */
enum
{
    TNTGO_RING_FLAG_MUTED = 1u << 0
};

typedef struct TNTGoRing TNTGoRing;

/* Producer side: creates (or re-creates) the ring and resets every counter.
 * A stale ring from an earlier plug-in load is discarded, never reused. */
TNTGoRing * tntgo_ring_create(void);

/* Consumer side: maps the ring the driver created and validates its format.
 * Returns NULL while the driver has not created one yet.
 *
 * Both backends are inspected. When a stale ring from an earlier session is
 * still mapped next to the live one (an old POSIX shm object that the sandboxed
 * driver could not unlink, for example), the newest `producerSession` wins,
 * which is the ring the driver is actually writing. */
TNTGoRing * tntgo_ring_attach(void);

/* Unmaps a handle obtained from the two calls above. */
void tntgo_ring_release(TNTGoRing * ring);

/* Removes both backing objects. Only the producer calls this. */
void tntgo_ring_remove_backing_store(void);

/* Producer: applies `gain` and appends `frames` interleaved frames, dropping
 * new frames (never overwriting unread audio) when the consumer fell behind.
 * Returns how many frames were actually written. Realtime safe: no allocation,
 * no locks, no syscalls. */
uint32_t tntgo_ring_write_frames(TNTGoRing * ring,
                                 const float * source,
                                 uint32_t frames,
                                 float gain);

/* Producer: records one IO cycle plus the mute flag for the status UI. */
void tntgo_ring_note_cycle(TNTGoRing * ring, uint32_t flags);

/* Consumer: copies up to `frames` frames into `destination`, zero-fills the
 * rest, and returns how many frames were actually available. Realtime safe. */
uint32_t tntgo_ring_read_frames(TNTGoRing * ring,
                                float * destination,
                                uint32_t frames);

/* Consumer: skips to the producer's head so audio captured before the route
 * started (or while the app was not running) is not replayed as stale sound.
 * Call once, right after attach. */
void tntgo_ring_seek_to_write_head(TNTGoRing * ring);

/* Consumer: same as tntgo_ring_read_frames, but skips the oldest frames when
 * the backlog exceeds `maxBacklogFrames`, bounding the playback latency while
 * the driver clock and the speaker clock drift. Realtime safe. */
uint32_t tntgo_ring_read_frames_with_backlog(TNTGoRing * ring,
                                             float * destination,
                                             uint32_t frames,
                                             uint32_t maxBacklogFrames);

/* Status accessors; safe from any thread. */
uint32_t tntgo_ring_transport(const TNTGoRing * ring);
uint32_t tntgo_ring_load_flags(const TNTGoRing * ring);
uint32_t tntgo_ring_load_heartbeat(const TNTGoRing * ring);
uint32_t tntgo_ring_load_overrun(const TNTGoRing * ring);
uint32_t tntgo_ring_load_underrun(const TNTGoRing * ring);
uint32_t tntgo_ring_load_drift(const TNTGoRing * ring);
uint64_t tntgo_ring_load_write_frame(const TNTGoRing * ring);
uint64_t tntgo_ring_load_read_frame(const TNTGoRing * ring);
uint64_t tntgo_ring_load_producer_session(const TNTGoRing * ring);

/* Selection rule used by tntgo_ring_attach when both backends hold a valid ring.
 * Returns non-zero when the file-backed ring is the newer session, i.e. the one
 * the driver is actually writing. Exposed so the rule can be tested without
 * having to reproduce an unlink failure across users. */
int tntgo_ring_prefer_file_ring(uint64_t sharedSession, uint64_t fileSession);

/* The stamp a new ring would get right now. It is anchored to the kernel boot
 * time, so it keeps increasing across reboots (uptime alone restarts at zero and
 * a stale file-backed ring from a previous boot would then look newest). Exposed
 * for the ring tests. */
uint64_t tntgo_ring_producer_session_stamp(void);

/* The app-side consumer (HAL output unit to the physical TNT go speaker).
 * Pulled in here so a single `import TNTGoRingC` gives Swift both halves of the
 * route, matching how Scripts/build-blackhole.sh compiles the producer. */
#include "TNTGoAudioOutput.h"
#include "TNTGoPadRing.h"
#include "TNTGoTouchPanelRegions.h"

#endif /* TNTGO_RING_C_H */
