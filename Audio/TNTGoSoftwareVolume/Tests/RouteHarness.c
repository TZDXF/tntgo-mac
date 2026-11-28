/*
 * RouteHarness.c
 *
 * Local end-to-end check of the app half of the TNT go software-volume route,
 * against real hardware: a stand-in producer fills the shared ring exactly the
 * way the HAL plug-in's WriteMix stage does, and TNTGoAudioOutputStart plays
 * that PCM through a HAL output AudioUnit bound to the physical TNT go USB
 * speaker.
 *
 * It proves the parts that do not need administrator authorization:
 *   * the ring handoff between a producer and the app's consumer;
 *   * the HAL output unit actually opens the physical TNT go speaker, accepts
 *     the 48 kHz stereo float32 format and consumes frames;
 *   * nothing in the consumer path needs microphone permission.
 *
 * Usage: RouteHarness [uid-prefix]
 * With no argument (or an empty one) the TNT go USB audio UID prefix is used.
 * Prints OK with the played-frame count and the selected device name, or FAIL
 * with the CoreAudio status.
 *
 * Copyright (c) 2026 TZDXF. Own implementation.
 */
#include <CoreAudio/AudioHardware.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "TNTGoAudioOutput.h"
#include "TNTGoRingC.h"

#define kDefaultUIDPrefix "AppleUSBAudioEngine:deltainno:Smartisan TNT go:"

typedef struct ProducerState
{
    TNTGoRing * ring;
    volatile int running;
    uint64_t phase;
    uint64_t producedFrames;
} ProducerState;

/* Emits 48 kHz stereo PCM on a wall clock, the way the HAL plug-in does from
 * its own IO clock: the amount written per wake-up is derived from elapsed
 * time, not from the sleep granularity, so a coarse timer cannot starve the
 * route. */
static void * ProducerThread(void * context)
{
    ProducerState * state = (ProducerState *)context;
    const uint32_t chunkFrames = 480;
    float * chunk = calloc((size_t)chunkFrames * TNTGO_RING_CHANNELS, sizeof(float));
    if (chunk == NULL) { return NULL; }

    struct timespec start;
    clock_gettime(CLOCK_MONOTONIC, &start);
    uint64_t emitted = 0;

    while (state->running)
    {
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        double elapsed = (double)(now.tv_sec - start.tv_sec)
            + (double)(now.tv_nsec - start.tv_nsec) / 1e9;
        uint64_t due = (uint64_t)(elapsed * (double)TNTGO_RING_SAMPLE_RATE);
        /* Never fall more than ~120 ms behind: a burst is corrected over a few
           iterations instead of producing a huge backlog. */
        uint64_t behind = due > emitted + 5760 ? due - emitted - 5760 : 0;
        emitted += behind;

        while (emitted < due)
        {
            uint32_t frames = chunkFrames;
            if (due - emitted < chunkFrames) { frames = (uint32_t)(due - emitted); }
            for (uint32_t frame = 0; frame < frames; frame++)
            {
                /* A quiet 440 Hz tone: audible if someone is listening, and
                   never clipping, so the physical speaker cannot be damaged. */
                float value = 0.05f * (float)sin(2.0 * M_PI * 440.0
                    * (double)(state->phase + frame) / (double)TNTGO_RING_SAMPLE_RATE);
                chunk[frame * TNTGO_RING_CHANNELS + 0] = value;
                chunk[frame * TNTGO_RING_CHANNELS + 1] = value;
            }
            state->phase += frames;
            emitted += frames;
            state->producedFrames += frames;
            tntgo_ring_write_frames(state->ring, chunk, frames, 1.0f);
        }
        usleep(5000);
    }
    free(chunk);
    return NULL;
}

static AudioDeviceID FindTNTGoOutput(const char * uidPrefix, char * outName, size_t nameSize)
{
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, NULL, &size) != noErr)
    {
        return kAudioObjectUnknown;
    }
    int count = (int)(size / sizeof(AudioDeviceID));
    AudioDeviceID * devices = malloc(size);
    if (devices == NULL) { return kAudioObjectUnknown; }
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, devices);

    AudioDeviceID found = kAudioObjectUnknown;
    for (int index = 0; index < count && found == kAudioObjectUnknown; index++)
    {
        AudioDeviceID device = devices[index];
        AudioObjectPropertyAddress uidAddress = {
            kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        CFStringRef uid = NULL;
        UInt32 uidSize = sizeof(uid);
        if (AudioObjectGetPropertyData(device, &uidAddress, 0, NULL, &uidSize, &uid) != noErr
            || uid == NULL)
        {
            continue;
        }
        char text[256] = { 0 };
        CFStringGetCString(uid, text, sizeof(text), kCFStringEncodingUTF8);
        CFRelease(uid);

        if (strncmp(text, uidPrefix, strlen(uidPrefix)) != 0) { continue; }

        AudioObjectPropertyAddress streamsAddress = {
            kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput,
            kAudioObjectPropertyElementMain
        };
        UInt32 streamsSize = 0;
        if (AudioObjectGetPropertyDataSize(device, &streamsAddress, 0, NULL, &streamsSize) != noErr
            || streamsSize == 0)
        {
            continue;
        }

        AudioObjectPropertyAddress nameAddress = {
            kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        CFStringRef name = NULL;
        UInt32 nameLength = sizeof(name);
        if (AudioObjectGetPropertyData(device, &nameAddress, 0, NULL, &nameLength, &name) == noErr
            && name != NULL)
        {
            CFStringGetCString(name, outName, (CFIndex)nameSize, kCFStringEncodingUTF8);
            CFRelease(name);
        }
        else
        {
            snprintf(outName, nameSize, "%s", text);
        }
        found = device;
    }
    free(devices);
    return found;
}

int main(int argc, char ** argv)
{
    /* An empty prefix would match the first output device on the machine
       (strncmp with length 0 always succeeds), so an empty argument is treated
       as "not supplied" and the TNT go prefix is used. */
    const char * uidPrefix = kDefaultUIDPrefix;
    if (argc > 1 && argv[1] != NULL && argv[1][0] != '\0')
    {
        uidPrefix = argv[1];
    }
    char deviceName[256] = "unknown";
    printf("UID prefix: '%s'%s\n", uidPrefix,
           (argc > 1 && argv[1] != NULL && argv[1][0] == '\0') ? " (empty argument ignored)" : "");
    AudioDeviceID physical = FindTNTGoOutput(uidPrefix, deviceName, sizeof(deviceName));
    if (physical == kAudioObjectUnknown)
    {
        printf("SKIP no output device matches UID prefix '%s'; connect the TNT go and retry\n",
               uidPrefix);
        return 77;
    }
    printf("Physical output: %s (id %u)\n", deviceName, (unsigned)physical);
    if (strncmp(deviceName, "Smartisan TNT go", 16) != 0)
    {
        /* The whole point of this harness is the TNT go speaker; anything else
           (HDMI panel, built-in speaker) would make "OK" meaningless. */
        printf("SKIP selected device '%s' is not the TNT go speaker\n", deviceName);
        return 77;
    }

    /* The producer stands in for the HAL plug-in: it owns the ring. */
    TNTGoRing * ring = tntgo_ring_create();
    if (ring == NULL)
    {
        printf("FAIL could not create the ring\n");
        return 1;
    }
    printf("Transport: %u (1 = POSIX shm, 2 = file fallback)\n", tntgo_ring_transport(ring));

    ProducerState producer = { .ring = ring, .running = 1, .phase = 0 };
    pthread_t thread;
    if (pthread_create(&thread, NULL, ProducerThread, &producer) != 0)
    {
        printf("FAIL could not start the producer thread\n");
        return 1;
    }

    /* Give the producer a head start so the app side sees real PCM. */
    usleep(100000);

    TNTGoAudioOutputRef output = NULL;
    OSStatus status = TNTGoAudioOutputStart(physical, ring, &output);
    if (status != noErr)
    {
        producer.running = 0;
        pthread_join(thread, NULL);
        printf("FAIL TNTGoAudioOutputStart error 0x%x (%d)\n",
               (unsigned)status, (int)status);
        return 1;
    }
    printf("Output unit playing to the physical speaker...\n");
    struct timespec start;
    clock_gettime(CLOCK_MONOTONIC, &start);
    sleep(2);
    struct timespec end;
    clock_gettime(CLOCK_MONOTONIC, &end);
    double elapsed = (double)(end.tv_sec - start.tv_sec)
        + (double)(end.tv_nsec - start.tv_nsec) / 1e9;

    uint64_t played = TNTGoAudioOutputFramesPlayed(output);
    TNTGoAudioOutputStop(output);
    producer.running = 0;
    pthread_join(thread, NULL);

    printf("Frames played to hardware: %llu in %.3f s (= %.0f frames/s)\n",
           (unsigned long long)played, elapsed, (double)played / elapsed);
    printf("Producer frames written: %llu, ring frames: %llu\n",
           (unsigned long long)producer.producedFrames,
           (unsigned long long)tntgo_ring_load_write_frame(ring));
    printf("Underruns: %u, overruns: %u, drift skips: %u\n",
           tntgo_ring_load_underrun(ring), tntgo_ring_load_overrun(ring),
           tntgo_ring_load_drift(ring));

    tntgo_ring_release(ring);
    tntgo_ring_remove_backing_store();

    /* The route must actually keep up with the hardware: at 48 kHz, one second
       of playback should deliver roughly 48000 frames. Allow generous slack for
       device start-up and scheduling. */
    if ((double)played / elapsed < (double)TNTGO_RING_SAMPLE_RATE * 0.9)
    {
        printf("FAIL the physical speaker consumed too few frames\n");
        return 1;
    }
    printf("OK app-side route verified against the physical TNT go speaker\n");
    return 0;
}
