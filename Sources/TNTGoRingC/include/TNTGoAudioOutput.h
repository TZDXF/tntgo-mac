/*
 * TNTGoAudioOutput.h
 *
 * The consumer half of the TNT go software-volume route: a HAL output
 * AudioUnit bound to the physical TNT go USB speaker whose render callback
 * pulls PCM from the virtual device's ring.
 *
 * The callback runs on the CoreAudio render thread, so it must stay realtime
 * safe: it only touches the ring through the lock-free helpers in
 * TNTGoRingC.h.
 *
 * Copyright (c) 2026 TZDXF. Own implementation, no third-party code.
 */
#ifndef TNTGO_AUDIO_OUTPUT_H
#define TNTGO_AUDIO_OUTPUT_H

#include <CoreAudio/CoreAudio.h>

#include "TNTGoRingC.h"

typedef struct TNTGoAudioOutput * TNTGoAudioOutputRef;

/* Starts playback to `physicalOutputDevice`, consuming frames from `ring`.
 * `ring` must stay mapped for the lifetime of the reference. Returns noErr on
 * success; on failure no reference is produced and any partial setup is torn
 * down. Call from a non-realtime thread. */
OSStatus TNTGoAudioOutputStart(AudioDeviceID physicalOutputDevice,
                               TNTGoRing * ring,
                               TNTGoAudioOutputRef * outRef);

/* Stops playback and releases everything. Safe to call with NULL. */
void TNTGoAudioOutputStop(TNTGoAudioOutputRef ref);

/* Frames written to the hardware since start, so the status UI can prove the
 * route is actually moving audio. */
uint64_t TNTGoAudioOutputFramesPlayed(TNTGoAudioOutputRef ref);

#endif /* TNTGO_AUDIO_OUTPUT_H */
