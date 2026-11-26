#include "TNTAudioRouter.h"
#include <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <os/log.h>

#define kChannels 2
#define kRingCapacityFrames (48000 * 2)
#define kMaxInputFrames 8192

struct TNTAudioRouter {
    AudioUnit inputUnit;
    AudioUnit outputUnit;
    Float32 *ring;
    Float32 *inputStorage;
    _Atomic UInt64 readFrame;
    _Atomic UInt64 writeFrame;
    bool inputStarted;
    bool outputStarted;
};

static OSStatus MakeHALUnit(AudioUnit *unit) {
    AudioComponentDescription description = {
        .componentType = kAudioUnitType_Output,
        .componentSubType = kAudioUnitSubType_HALOutput,
        .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    AudioComponent component = AudioComponentFindNext(NULL, &description);
    if (component == NULL) return kAudioUnitErr_FailedInitialization;
    return AudioComponentInstanceNew(component, unit);
}

static OSStatus SetDevice(AudioUnit unit, AudioDeviceID device) {
    return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
        kAudioUnitScope_Global, 0, &device, sizeof(device));
}

static OSStatus SetClientFormat(AudioUnit unit, AudioUnitScope scope, AudioUnitElement element) {
    AudioStreamBasicDescription format = {
        .mSampleRate = 48000,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = sizeof(Float32) * kChannels,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = sizeof(Float32) * kChannels,
        .mChannelsPerFrame = kChannels,
        .mBitsPerChannel = sizeof(Float32) * 8,
    };
    return AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, scope, element, &format, sizeof(format));
}

static OSStatus InputCallback(void *context, AudioUnitRenderActionFlags *flags,
    const AudioTimeStamp *timestamp, UInt32 bus, UInt32 frameCount, AudioBufferList *data) {
    (void)flags; (void)timestamp; (void)bus;
    TNTAudioRouterRef router = context;
    if (frameCount > kMaxInputFrames) return kAudioUnitErr_TooManyFramesToProcess;
    AudioBufferList localData;
    if (data == NULL) {
        // AUHAL's input callback is a notification. The host must render the
        // input unit to obtain samples; ioData is NULL on entry.
        localData.mNumberBuffers = 1;
        localData.mBuffers[0].mNumberChannels = kChannels;
        localData.mBuffers[0].mDataByteSize = frameCount * kChannels * sizeof(Float32);
        localData.mBuffers[0].mData = router->inputStorage;
        AudioUnitRenderActionFlags renderFlags = 0;
        OSStatus status = AudioUnitRender(router->inputUnit,
            flags ? flags : &renderFlags, timestamp, bus, frameCount, &localData);
        if (status != noErr) return status;
        data = &localData;
    }
    if (data->mNumberBuffers == 0 || data->mBuffers[0].mData == NULL) return noErr;
    const Float32 *samples = data->mBuffers[0].mData;
    UInt64 read = atomic_load_explicit(&router->readFrame, memory_order_acquire);
    UInt64 write = atomic_load_explicit(&router->writeFrame, memory_order_relaxed);
    UInt64 available = write - read;
    // Only the consumer advances readFrame. If the two hardware clocks drift
    // enough to fill the ring, drop new input rather than racing that pointer.
    if (available + frameCount > kRingCapacityFrames) {
        frameCount = available < kRingCapacityFrames ? (UInt32)(kRingCapacityFrames - available) : 0;
    }
    if (frameCount == 0) return noErr;
    UInt64 offset = write % kRingCapacityFrames;
    UInt64 first = frameCount;
    if (offset + first > kRingCapacityFrames) first = kRingCapacityFrames - offset;
    memcpy(router->ring + offset * kChannels, samples, first * kChannels * sizeof(Float32));
    UInt64 second = frameCount - first;
    if (second > 0) memcpy(router->ring, samples + first * kChannels, second * kChannels * sizeof(Float32));
    atomic_store_explicit(&router->writeFrame, write + frameCount, memory_order_release);
    return noErr;
}

static OSStatus OutputCallback(void *context, AudioUnitRenderActionFlags *flags,
    const AudioTimeStamp *timestamp, UInt32 bus, UInt32 frameCount, AudioBufferList *data) {
    (void)flags; (void)timestamp; (void)bus;
    TNTAudioRouterRef router = context;
    if (data == NULL) return noErr;
    for (UInt32 index = 0; index < data->mNumberBuffers; index++) {
        AudioBuffer *buffer = &data->mBuffers[index];
        if (buffer->mData == NULL) continue;
        memset(buffer->mData, 0, buffer->mDataByteSize);
        if (index == 0 && buffer->mNumberChannels == kChannels) {
            UInt64 read = atomic_load_explicit(&router->readFrame, memory_order_relaxed);
            UInt64 write = atomic_load_explicit(&router->writeFrame, memory_order_acquire);
            UInt64 available = write - read;
            UInt64 count = frameCount < available ? frameCount : available;
            UInt64 offset = read % kRingCapacityFrames;
            UInt64 first = count;
            if (offset + first > kRingCapacityFrames) first = kRingCapacityFrames - offset;
            UInt32 byteCapacity = buffer->mDataByteSize;
            UInt64 firstBytes = first * kChannels * sizeof(Float32);
            if (firstBytes > byteCapacity) firstBytes = byteCapacity;
            memcpy(buffer->mData, router->ring + offset * kChannels, firstBytes);
            UInt64 second = count - first;
            UInt64 secondBytes = second * kChannels * sizeof(Float32);
            if (secondBytes > byteCapacity - firstBytes) secondBytes = byteCapacity - firstBytes;
            if (secondBytes > 0) memcpy((UInt8 *)buffer->mData + firstBytes, router->ring, secondBytes);
            atomic_store_explicit(&router->readFrame, read + count, memory_order_release);
        }
    }
    return noErr;
}

OSStatus TNTAudioRouterStart(AudioDeviceID inputDevice, AudioDeviceID outputDevice, TNTAudioRouterRef *outRouter) {
    if (outRouter == NULL) return kAudio_ParamError;
    *outRouter = NULL;
    TNTAudioRouterRef router = calloc(1, sizeof(*router));
    if (router == NULL) return kAudio_MemFullError;
    router->ring = calloc(kRingCapacityFrames * kChannels, sizeof(Float32));
    if (router->ring == NULL) { TNTAudioRouterStop(router); return kAudio_MemFullError; }
    router->inputStorage = calloc(kMaxInputFrames * kChannels, sizeof(Float32));
    if (router->inputStorage == NULL) { TNTAudioRouterStop(router); return kAudio_MemFullError; }
    OSStatus status = MakeHALUnit(&router->outputUnit);
    if (status != noErr) goto fail;
    status = SetDevice(router->outputUnit, outputDevice);
    if (status != noErr) goto fail;
    status = SetClientFormat(router->outputUnit, kAudioUnitScope_Input, 0);
    if (status != noErr) goto fail;
    AURenderCallbackStruct outputCallback = { OutputCallback, router };
    status = AudioUnitSetProperty(router->outputUnit, kAudioUnitProperty_SetRenderCallback,
        kAudioUnitScope_Input, 0, &outputCallback, sizeof(outputCallback));
    if (status != noErr) goto fail;

    status = MakeHALUnit(&router->inputUnit);
    if (status != noErr) goto fail;
    UInt32 enable = 1, disable = 0;
    status = AudioUnitSetProperty(router->inputUnit, kAudioOutputUnitProperty_EnableIO,
        kAudioUnitScope_Input, 1, &enable, sizeof(enable));
    if (status != noErr) goto fail;
    status = AudioUnitSetProperty(router->inputUnit, kAudioOutputUnitProperty_EnableIO,
        kAudioUnitScope_Output, 0, &disable, sizeof(disable));
    if (status != noErr) goto fail;
    status = SetDevice(router->inputUnit, inputDevice);
    if (status != noErr) goto fail;
    status = SetClientFormat(router->inputUnit, kAudioUnitScope_Output, 1);
    if (status != noErr) goto fail;
    AURenderCallbackStruct inputCallback = { InputCallback, router };
    status = AudioUnitSetProperty(router->inputUnit, kAudioOutputUnitProperty_SetInputCallback,
        kAudioUnitScope_Global, 0, &inputCallback, sizeof(inputCallback));
    if (status != noErr) goto fail;

    status = AudioUnitInitialize(router->outputUnit);
    if (status != noErr) goto fail;
    status = AudioUnitInitialize(router->inputUnit);
    if (status != noErr) goto fail;
    status = AudioOutputUnitStart(router->outputUnit);
    if (status != noErr) goto fail;
    router->outputStarted = true;
    status = AudioOutputUnitStart(router->inputUnit);
    if (status != noErr) goto fail;
    router->inputStarted = true;
    *outRouter = router;
    os_log(OS_LOG_DEFAULT, "TNT go native AudioUnit route started");
    return noErr;

fail:
    os_log(OS_LOG_DEFAULT, "TNT go native AudioUnit route error: %d", status);
    TNTAudioRouterStop(router);
    return status;
}

void TNTAudioRouterStop(TNTAudioRouterRef router) {
    if (router == NULL) return;
    if (router->inputStarted) AudioOutputUnitStop(router->inputUnit);
    if (router->outputStarted) AudioOutputUnitStop(router->outputUnit);
    if (router->inputUnit != NULL) {
        AudioUnitUninitialize(router->inputUnit);
        AudioComponentInstanceDispose(router->inputUnit);
    }
    if (router->outputUnit != NULL) {
        AudioUnitUninitialize(router->outputUnit);
        AudioComponentInstanceDispose(router->outputUnit);
    }
    free(router->ring);
    free(router->inputStorage);
    free(router);
}

