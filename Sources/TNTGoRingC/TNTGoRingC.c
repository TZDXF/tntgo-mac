/*
 * TNTGoRingC.c
 *
 * Transport and atomics for the TNT go virtual audio ring. Compiled into both
 * the HAL plug-in bundle and the app, so the two halves can never disagree on
 * the layout, the transport order or the frame arithmetic.
 *
 * Copyright (c) 2026 TZDXF. Own implementation, no third-party code.
 */
#include "TNTGoRingC.h"

#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <syslog.h>
#include <unistd.h>

#include "TNTGoRingLayout.h"

static size_t RingSize(void)
{
    return sizeof(struct TNTGoRing);
}

static void LogFailure(const char * operation, int error)
{
    syslog(LOG_ERR, "TNTGoRing %s failed: errno=%d", operation, error);
}

/* Tests run in the same user session as the installed HAL driver. They must
 * never open, replace, or unlink the live ring: an unlinked POSIX shm object
 * remains mapped by the driver but can no longer be attached by the app, leaving
 * software volume stuck at "the virtual device has not created a channel". The
 * test target sets these overrides to a private shm name and temporary file. */
static const char * RingBackendOverride(const char * envName, const char * fallback)
{
    const char * value = getenv(envName);
    return value != NULL && value[0] != '\0' ? value : fallback;
}

static const char * SharedMemoryName(void)
{
    return RingBackendOverride("TNTGO_RING_SHM_NAME", TNTGO_RING_SHM_NAME);
}

static const char * FallbackFilePath(void)
{
    return RingBackendOverride("TNTGO_RING_FALLBACK_PATH", TNTGO_RING_FALLBACK_PATH);
}

/* Session stamp for a freshly created ring.
 *
 * `mach_absolute_time()` is uptime, which restarts at zero on every boot. The
 * file-backed fallback lives on disk and therefore survives a reboot, so a ring
 * left behind by a previous boot would carry a huge uptime stamp and could beat
 * the live ring of the current boot. Anchoring the stamp to the kernel boot
 * time (wall clock, monotonic across reboots) makes "newer session" mean the
 * same thing within a boot and across boots. */
static uint64_t ProducerSessionStamp(void)
{
    struct timeval bootTime;
    int mib[2] = { CTL_KERN, KERN_BOOTTIME };
    size_t bootSize = sizeof(bootTime);
    if (sysctl(mib, 2, &bootTime, &bootSize, NULL, 0) == 0 && bootTime.tv_sec > 0)
    {
        struct mach_timebase_info timebase;
        mach_timebase_info(&timebase);
        uint64_t uptimeNanoseconds = (uint64_t)mach_absolute_time()
            * (uint64_t)timebase.numer / (uint64_t)timebase.denom;
        uint64_t microsecondsSinceBoot = uptimeNanoseconds / 1000;
        /* One million microseconds per boot second keeps the ordering intact
           while leaving the low digits free for the uptime part. */
        return (uint64_t)bootTime.tv_sec * 1000000ULL + microsecondsSinceBoot;
    }
    /* No boot time available (unusual): fall back to uptime, which at least
       orders sessions within this boot correctly. */
    return mach_absolute_time();
}

static void InitializeRing(struct TNTGoRing * ring, uint32_t transport)
{
    memset(ring, 0, RingSize());
    ring->magic = TNTGO_RING_MAGIC;
    ring->version = TNTGO_RING_VERSION;
    ring->producerSession = ProducerSessionStamp();
    ring->channels = TNTGO_RING_CHANNELS;
    ring->sampleRate = TNTGO_RING_SAMPLE_RATE;
    ring->capacityFrames = TNTGO_RING_CAPACITY_FRAMES;
    ring->headerBytes = (uint32_t)offsetof(struct TNTGoRing, data);
    ring->transport = transport;
}

static int RingIsValid(const struct TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return ring->magic == TNTGO_RING_MAGIC
        && ring->version == TNTGO_RING_VERSION
        && ring->channels == TNTGO_RING_CHANNELS
        && ring->sampleRate == TNTGO_RING_SAMPLE_RATE
        && ring->capacityFrames == TNTGO_RING_CAPACITY_FRAMES
        && ring->headerBytes == offsetof(struct TNTGoRing, data);
}

/* ------------------------------------------------------------------------ */
#pragma mark - Backends

static struct TNTGoRing * MapSharedMemory(int create)
{
    int fd = shm_open(SharedMemoryName(), create ? (O_CREAT | O_RDWR) : O_RDWR, 0666);
    if (fd < 0) { if (create) { LogFailure("shm_open(create)", errno); } return NULL; }

    if (create)
    {
        /* The driver host and the app run as different users, so the object
         * has to be world readable/writable for the app to map it. */
        fchmod(fd, 0666);
        if (ftruncate(fd, (off_t)RingSize()) != 0)
        {
            LogFailure("shm_ftruncate", errno);
            close(fd);
            return NULL;
        }
    }
    else
    {
        struct stat status;
        /* Same guard as the file backend: a zero-length object (a third party
         * can shm_open the same name, or the mapper can race the producer's
         * ftruncate) would SIGBUS on the first header read after mmap. */
        if (fstat(fd, &status) != 0 || (size_t)status.st_size < RingSize())
        {
            close(fd);
            return NULL;
        }
    }

    void * memory = mmap(NULL, RingSize(), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (memory == MAP_FAILED) { LogFailure("shm_mmap", errno); return NULL; }
    return (struct TNTGoRing *)memory;
}

static struct TNTGoRing * MapFile(int create)
{
    int fd = open(FallbackFilePath(), create ? (O_CREAT | O_RDWR) : O_RDWR, 0666);
    if (fd < 0) { if (create) { LogFailure("file_open(create)", errno); } return NULL; }

    if (create)
    {
        fchmod(fd, 0666);
        if (ftruncate(fd, (off_t)RingSize()) != 0)
        {
            LogFailure("file_ftruncate", errno);
            close(fd);
            return NULL;
        }
    }
    else
    {
        struct stat status;
        if (fstat(fd, &status) != 0 || (size_t)status.st_size < RingSize())
        {
            close(fd);
            return NULL;
        }
    }

    void * memory = mmap(NULL, RingSize(), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (memory == MAP_FAILED) { LogFailure("file_mmap", errno); return NULL; }
    return (struct TNTGoRing *)memory;
}

/* ------------------------------------------------------------------------ */
#pragma mark - Producer API

static int ForceFileBackend(void)
{
    const char * value = getenv("TNTGO_RING_FORCE_FILE");
    return value != NULL && value[0] != '\0' && value[0] != '0';
}

TNTGoRing * tntgo_ring_create(void)
{
    /* Clearing both backends first means a ring left over from an earlier
     * plug-in load can never be mistaken for live audio. If the unlink is
     * refused by the caller's sandbox the stale object survives, which is why
     * every ring carries a session stamp and attach prefers the newest one. */
    tntgo_ring_remove_backing_store();

    struct TNTGoRing * ring = NULL;
    if (!ForceFileBackend())
    {
        ring = MapSharedMemory(1);
        if (ring != NULL)
        {
            InitializeRing(ring, TNTGO_RING_TRANSPORT_SHM);
            return ring;
        }
    }

    ring = MapFile(1);
    if (ring != NULL)
    {
        InitializeRing(ring, TNTGO_RING_TRANSPORT_FILE);
        return ring;
    }
    return NULL;
}

uint32_t tntgo_ring_write_frames(TNTGoRing * ring,
                                 const float * source,
                                 uint32_t frames,
                                 float gain)
{
    if (ring == NULL || source == NULL || frames == 0) { return 0; }

    /* The mapping lives in world-writable shared memory (the driver host and
     * the app run as different users, so 0666 cannot be avoided). Treat the
     * header as untrusted on every call and drive the arithmetic from the
     * compile-time capacity: a tampered capacityFrames must never turn the
     * wrap mask into an out-of-bounds index that SIGBUSes the audio host. */
    if (!RingIsValid(ring)) { return 0; }
    const uint32_t capacity = TNTGO_RING_CAPACITY_FRAMES;
    uint64_t write = __atomic_load_n(&ring->writeFrame, __ATOMIC_ACQUIRE);
    uint64_t read = __atomic_load_n(&ring->readFrame, __ATOMIC_ACQUIRE);
    uint64_t used = write - read;
    if (used > capacity) { used = capacity; }

    uint64_t freeFrames = capacity - used;
    uint32_t toWrite = frames;
    if ((uint64_t)toWrite > freeFrames)
    {
        uint32_t dropped = toWrite - (uint32_t)freeFrames;
        __atomic_add_fetch(&ring->overrunFrames, dropped, __ATOMIC_RELAXED);
        toWrite = (uint32_t)freeFrames;
    }
    if (toWrite == 0) { return 0; }

    uint32_t offset = (uint32_t)(write & (uint64_t)(capacity - 1));
    uint32_t first = toWrite;
    if (offset + first > capacity) { first = capacity - offset; }

    float * destination = ring->data + (size_t)offset * TNTGO_RING_CHANNELS;
    size_t firstSamples = (size_t)first * TNTGO_RING_CHANNELS;
    if (gain == 1.0f)
    {
        memcpy(destination, source, firstSamples * sizeof(float));
    }
    else
    {
        for (size_t index = 0; index < firstSamples; index++)
        {
            destination[index] = source[index] * gain;
        }
    }

    uint32_t second = toWrite - first;
    if (second > 0)
    {
        const float * tail = source + firstSamples;
        size_t secondSamples = (size_t)second * TNTGO_RING_CHANNELS;
        if (gain == 1.0f)
        {
            memcpy(ring->data, tail, secondSamples * sizeof(float));
        }
        else
        {
            for (size_t index = 0; index < secondSamples; index++)
            {
                ring->data[index] = tail[index] * gain;
            }
        }
    }

    __atomic_store_n(&ring->writeFrame, write + toWrite, __ATOMIC_RELEASE);
    return toWrite;
}

void tntgo_ring_note_cycle(TNTGoRing * ring, uint32_t flags)
{
    if (ring == NULL) { return; }
    __atomic_add_fetch(&ring->heartbeat, 1u, __ATOMIC_RELAXED);
    __atomic_store_n(&ring->flags, flags, __ATOMIC_RELEASE);
}

/* ------------------------------------------------------------------------ */
#pragma mark - Consumer API

TNTGoRing * tntgo_ring_attach(void)
{
    struct TNTGoRing * shared = MapSharedMemory(0);
    if (shared != NULL && !RingIsValid(shared))
    {
        syslog(LOG_ERR, "TNTGoRing invalid shared header: magic=%08x version=%u channels=%u rate=%u capacity=%u bytes=%u",
               shared->magic, shared->version, shared->channels, shared->sampleRate,
               shared->capacityFrames, shared->headerBytes);
        munmap(shared, RingSize());
        shared = NULL;
    }

    struct TNTGoRing * file = MapFile(0);
    if (file != NULL && !RingIsValid(file))
    {
        munmap(file, RingSize());
        file = NULL;
    }

    /* Both valid means one of them is a leftover the producer could not remove
     * (a shm object the sandboxed driver may not unlink). The one created later
     * is the ring in use: the driver stamps every create with mach time. */
    if (shared != NULL && file != NULL)
    {
        uint64_t sharedSession = __atomic_load_n(&shared->producerSession, __ATOMIC_ACQUIRE);
        uint64_t fileSession = __atomic_load_n(&file->producerSession, __ATOMIC_ACQUIRE);
        if (tntgo_ring_prefer_file_ring(sharedSession, fileSession))
        {
            munmap(shared, RingSize());
            return file;
        }
        munmap(file, RingSize());
        return shared;
    }
    if (shared != NULL) { return shared; }
    if (file != NULL) { return file; }
    return NULL;
}

void tntgo_ring_release(TNTGoRing * ring)
{
    if (ring == NULL) { return; }
    munmap(ring, RingSize());
}

void tntgo_ring_seek_to_write_head(TNTGoRing * ring)
{
    if (ring == NULL) { return; }
    uint64_t write = __atomic_load_n(&ring->writeFrame, __ATOMIC_ACQUIRE);
    __atomic_store_n(&ring->readFrame, write, __ATOMIC_RELEASE);
}

uint32_t tntgo_ring_read_frames(TNTGoRing * ring,
                                float * destination,
                                uint32_t frames)
{
    return tntgo_ring_read_frames_with_backlog(ring, destination, frames,
                                               TNTGO_RING_TARGET_BACKLOG_FRAMES);
}

uint32_t tntgo_ring_read_frames_with_backlog(TNTGoRing * ring,
                                             float * destination,
                                             uint32_t frames,
                                             uint32_t maxBacklogFrames)
{
    if (destination == NULL || frames == 0) { return 0; }

    const size_t frameSamples = TNTGO_RING_CHANNELS;
    const size_t frameBytes = frameSamples * sizeof(float);
    if (ring == NULL || !RingIsValid(ring))
    {
        /* Invalid header: output silence instead of trusting a mapping any
         * local user can rewrite (same hardening as the write path). */
        memset(destination, 0, (size_t)frames * frameBytes);
        return 0;
    }

    const uint32_t capacity = TNTGO_RING_CAPACITY_FRAMES;
    uint64_t read = __atomic_load_n(&ring->readFrame, __ATOMIC_ACQUIRE);
    uint64_t write = __atomic_load_n(&ring->writeFrame, __ATOMIC_ACQUIRE);
    uint64_t available = write - read;
    if (available > capacity) { available = capacity; }

    /* Drift correction: the driver writes on the system clock, the speaker
       consumes on its own crystal. If the backlog grows past the target, skip
       the oldest frames so the route never accumulates seconds of latency;
       if the driver is late, the read below zero-fills. Skipped frames are
       counted, not silently lost. */
    if (maxBacklogFrames > 0 && available > (uint64_t)frames + maxBacklogFrames)
    {
        uint64_t skip = available - frames - maxBacklogFrames;
        if (skip > 0)
        {
            read += skip;
            available -= skip;
            __atomic_add_fetch(&ring->driftFrames, (uint32_t)skip, __ATOMIC_RELAXED);
            __atomic_store_n(&ring->readFrame, read, __ATOMIC_RELEASE);
        }
    }

    uint32_t toRead = frames;
    if ((uint64_t)toRead > available) { toRead = (uint32_t)available; }

    uint32_t offset = (uint32_t)(read & (uint64_t)(capacity - 1));
    uint32_t first = toRead;
    if (offset + first > capacity) { first = capacity - offset; }

    const float * source = ring->data + (size_t)offset * frameSamples;
    size_t firstSamples = (size_t)first * frameSamples;
    if (firstSamples > 0)
    {
        memcpy(destination, source, firstSamples * sizeof(float));
    }
    uint32_t second = toRead - first;
    if (second > 0)
    {
        memcpy(destination + firstSamples, ring->data,
               (size_t)second * frameSamples * sizeof(float));
    }

    if (toRead < frames)
    {
        uint32_t missing = frames - toRead;
        memset(destination + (size_t)toRead * frameSamples, 0,
               (size_t)missing * frameBytes);
        __atomic_add_fetch(&ring->underrunFrames, missing, __ATOMIC_RELAXED);
    }

    if (toRead > 0)
    {
        __atomic_store_n(&ring->readFrame, read + toRead, __ATOMIC_RELEASE);
    }
    return toRead;
}

/* ------------------------------------------------------------------------ */
#pragma mark - Maintenance and status

void tntgo_ring_remove_backing_store(void)
{
    shm_unlink(SharedMemoryName());
    unlink(FallbackFilePath());
}

uint32_t tntgo_ring_transport(const TNTGoRing * ring)
{
    if (ring == NULL) { return TNTGO_RING_TRANSPORT_NONE; }
    return __atomic_load_n(&ring->transport, __ATOMIC_RELAXED);
}

uint32_t tntgo_ring_load_flags(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->flags, __ATOMIC_ACQUIRE);
}

uint32_t tntgo_ring_load_heartbeat(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->heartbeat, __ATOMIC_RELAXED);
}

uint32_t tntgo_ring_load_overrun(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->overrunFrames, __ATOMIC_RELAXED);
}

uint32_t tntgo_ring_load_underrun(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->underrunFrames, __ATOMIC_RELAXED);
}

uint32_t tntgo_ring_load_drift(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->driftFrames, __ATOMIC_RELAXED);
}

uint64_t tntgo_ring_load_write_frame(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->writeFrame, __ATOMIC_ACQUIRE);
}

uint64_t tntgo_ring_load_read_frame(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->readFrame, __ATOMIC_ACQUIRE);
}

int tntgo_ring_prefer_file_ring(uint64_t sharedSession, uint64_t fileSession)
{
    return fileSession >= sharedSession;
}

uint64_t tntgo_ring_producer_session_stamp(void)
{
    return ProducerSessionStamp();
}

uint64_t tntgo_ring_load_producer_session(const TNTGoRing * ring)
{
    if (ring == NULL) { return 0; }
    return __atomic_load_n(&ring->producerSession, __ATOMIC_ACQUIRE);
}
