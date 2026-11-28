/*
 * TNTGoAudioOutput.c
 *
 * Binds a HAL output AudioUnit to the physical TNT go USB speaker and feeds it
 * from the virtual device's ring. This is the app-side half of the software
 * volume route: the HAL plug-in applies gain/mute, this file moves the
 * resulting PCM to the real hardware.
 *
 * Copyright (c) 2026 TZDXF. Own implementation, no third-party code.
 */
#include "TNTGoAudioOutput.h"

#include <AudioToolbox/AudioToolbox.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define kChannels     TNTGO_RING_CHANNELS

struct TNTGoAudioOutput
{
    AudioUnit           outputUnit;
    TNTGoRing *   ring;
    bool                started;
    atomic_ullong       framesPlayed;
};

/* Render callback: pull whatever the plug-in produced and hand it to the
 * hardware. The ring zero-fills a short read, so a starved route still plays
 * valid silence rather than garbage. */
static OSStatus RenderCallback(
    void * inRefCon,
    AudioUnitRenderActionFlags * ioActionFlags,
    const AudioTimeStamp * inTimeStamp,
    UInt32 inBusNumber,
    UInt32 inNumberFrames,
    AudioBufferList * ioData)
{
    (void)ioActionFlags; (void)inTimeStamp; (void)inBusNumber;
    TNTGoAudioOutputRef output = (TNTGoAudioOutputRef)inRefCon;
    if (output == NULL || ioData == NULL || inNumberFrames == 0)
    {
        return noErr;
    }

    for (UInt32 index = 0; index < ioData->mNumberBuffers; index++)
    {
        AudioBuffer * buffer = &ioData->mBuffers[index];
        if (index == 0 && buffer->mNumberChannels == kChannels)
        {
            uint32_t copied = tntgo_ring_read_frames(
                output->ring, (float *)buffer->mData, inNumberFrames);
            /* Remaining frames were already zero-filled by the ring helper.
               The counter tracks PCM actually delivered to the hardware, so a
               starved route shows fewer frames than the callback's frame count
               rather than masking the problem. */
            atomic_fetch_add_explicit(&output->framesPlayed, copied,
                                      memory_order_relaxed);
        }
        else if (buffer->mData != NULL)
        {
            memset(buffer->mData, 0, buffer->mDataByteSize);
        }
    }
    return noErr;
}

static OSStatus MakeHALOutputUnit(AudioUnit * outUnit)
{
    AudioComponentDescription description = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_HALOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (component == NULL) { return kAudioUnitErr_FailedInitialization; }
    return AudioComponentInstanceNew(component, outUnit);
}

static void TearDown(TNTGoAudioOutputRef output)
{
    if (output == NULL) { return; }
    if (output->outputUnit != NULL)
    {
        if (output->started)
        {
            AudioOutputUnitStop(output->outputUnit);
            output->started = false;
        }
        AudioUnitUninitialize(output->outputUnit);
        AudioComponentInstanceDispose(output->outputUnit);
        output->outputUnit = NULL;
    }
    free(output);
}

OSStatus TNTGoAudioOutputStart(AudioDeviceID physicalOutputDevice,
                               TNTGoRing * ring,
                               TNTGoAudioOutputRef * outRef)
{
    if (outRef == NULL) { return kAudio_ParamError; }
    *outRef = NULL;
    if (physicalOutputDevice == kAudioObjectUnknown || ring == NULL)
    {
        return kAudio_ParamError;
    }

    TNTGoAudioOutputRef output = calloc(1, sizeof(struct TNTGoAudioOutput));
    if (output == NULL) { return kAudio_MemFullError; }
    output->ring = ring;
    atomic_init(&output->framesPlayed, 0);

    OSStatus status = MakeHALOutputUnit(&output->outputUnit);
    if (status != noErr) { goto fail; }

    /* Output-only: disable the input side so this unit never captures. */
    UInt32 enable = 1;
    UInt32 disable = 0;
    status = AudioUnitSetProperty(output->outputUnit,
                                  kAudioOutputUnitProperty_EnableIO,
                                  kAudioUnitScope_Output, 0,
                                  &enable, sizeof(enable));
    if (status != noErr) { goto fail; }
    status = AudioUnitSetProperty(output->outputUnit,
                                  kAudioOutputUnitProperty_EnableIO,
                                  kAudioUnitScope_Input, 1,
                                  &disable, sizeof(disable));
    if (status != noErr) { goto fail; }

    status = AudioUnitSetProperty(output->outputUnit,
                                  kAudioOutputUnitProperty_CurrentDevice,
                                  kAudioUnitScope_Global, 0,
                                  &physicalOutputDevice, sizeof(physicalOutputDevice));
    if (status != noErr) { goto fail; }

    AudioStreamBasicDescription format = {
        .mSampleRate = TNTGO_RING_SAMPLE_RATE,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat
            | kAudioFormatFlagIsPacked
            | kAudioFormatFlagsNativeEndian,
        .mBytesPerPacket = sizeof(float) * kChannels,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = sizeof(float) * kChannels,
        .mChannelsPerFrame = kChannels,
        .mBitsPerChannel = sizeof(float) * 8,
    };
    status = AudioUnitSetProperty(output->outputUnit,
                                  kAudioUnitProperty_StreamFormat,
                                  kAudioUnitScope_Input, 0,
                                  &format, sizeof(format));
    if (status != noErr) { goto fail; }

    AURenderCallbackStruct callback = { RenderCallback, output };
    status = AudioUnitSetProperty(output->outputUnit,
                                  kAudioUnitProperty_SetRenderCallback,
                                  kAudioUnitScope_Input, 0,
                                  &callback, sizeof(callback));
    if (status != noErr) { goto fail; }

    status = AudioUnitInitialize(output->outputUnit);
    if (status != noErr) { goto fail; }
    status = AudioOutputUnitStart(output->outputUnit);
    if (status != noErr) { goto fail; }
    output->started = true;

    *outRef = output;
    return noErr;

fail:
    TearDown(output);
    return status;
}

void TNTGoAudioOutputStop(TNTGoAudioOutputRef ref)
{
    TearDown(ref);
}

uint64_t TNTGoAudioOutputFramesPlayed(TNTGoAudioOutputRef ref)
{
    if (ref == NULL) { return 0; }
    return atomic_load_explicit(&ref->framesPlayed, memory_order_relaxed);
}
