/*
 * DriverInterfaceTest.c
 *
 * In-process test for the TNT go software-volume HAL plug-in. It loads the
 * built bundle through CFPlugIn (the same entry point coreaudiod uses), drives
 * the AudioServerPlugIn interface directly, and checks the observable contract:
 *
 *   * the plug-in publishes exactly one output-only device with the documented
 *     UID, no input stream and no input-scope properties;
 *   * volume and mute are settable device properties whose values round-trip;
 *   * the WriteMix stage applies that gain to the mixed PCM before it reaches
 *     the ring, and mute zeroes it;
 *   * a consumer can attach the ring the driver created and read the frames.
 *
 * This is deliberately not a unit test of helpers: it exercises the real
 * plug-in object graph, which is the part a HAL install would exercise too.
 *
 * Usage: DriverInterfaceTest <path/to/TNTGoSoftwareVolume.driver>
 *
 * Copyright (c) 2026 TZDXF. Own implementation.
 */
#include <CoreAudio/AudioHardware.h>
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "TNTGoRingC.h"

/* The interface takes AudioServerPlugInDriverRef (pointer-to-pointer), the
 * same handle the HAL host holds; the built bundle returns the interface
 * pointer, and this global holds its address for the helper functions. */
static AudioServerPlugInDriverRef gRef = NULL;

static int gFailures = 0;
static int gChecks = 0;

static void Check(int condition, const char * what)
{
    gChecks += 1;
    if (condition)
    {
        printf("  ok   %s\n", what);
    }
    else
    {
        printf("  FAIL %s\n", what);
        gFailures += 1;
    }
}

/* ------------------------------------------------------------------------ */
/* Property helpers                                                         */
/*                                                                          */
/* The AudioServerPlugIn interface declares AudioServerPlugInDriverRef        */
/* (a pointer-to-pointer) as the first argument of every method, matching the  */
/* handle the HAL host holds. `gRef` is that handle; these helpers keep the    */
/* call sites readable.                                                       */

static OSStatus GetData(AudioObjectID object,
                        AudioObjectPropertySelector selector,
                        AudioObjectPropertyScope scope,
                        UInt32 element,
                        UInt32 size,
                        void * outData)
{
    AudioObjectPropertyAddress address = { selector, scope, element };
    UInt32 used = 0;
    return (*gRef)->GetPropertyData(gRef, object, 0, &address, 0, NULL, size, &used, outData);
}

static UInt32 GetUInt32(AudioObjectID object,
                        AudioObjectPropertySelector selector,
                        Boolean * ok)
{
    UInt32 value = 0;
    *ok = GetData(object, selector, kAudioObjectPropertyScopeOutput,
                  0, sizeof(value), &value) == noErr ? 1 : 0;
    return value;
}

static Boolean HasProperty(AudioObjectID object,
                           AudioObjectPropertySelector selector,
                           AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress address = { selector, scope, 0 };
    return (*gRef)->HasProperty(gRef, object, 0, &address);
}

static Boolean IsSettable(AudioObjectID object,
                          AudioObjectPropertySelector selector,
                          AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress address = { selector, scope, 0 };
    Boolean settable = 0;
    if ((*gRef)->IsPropertySettable(gRef, object, 0, &address, &settable) != noErr)
    {
        return 0;
    }
    return settable;
}

static OSStatus SetUInt32(AudioObjectID object,
                          AudioObjectPropertySelector selector,
                          UInt32 value)
{
    AudioObjectPropertyAddress address = { selector, kAudioObjectPropertyScopeOutput, 0 };
    return (*gRef)->SetPropertyData(gRef, object, 0, &address, 0, NULL, sizeof(value), &value);
}

static OSStatus SetFloat(AudioObjectID object,
                         AudioObjectPropertySelector selector,
                         float value)
{
    AudioObjectPropertyAddress address = { selector, kAudioObjectPropertyScopeOutput, 0 };
    return (*gRef)->SetPropertyData(gRef, object, 0, &address, 0, NULL, sizeof(value), &value);
}

static float GetFloat(AudioObjectID object,
                      AudioObjectPropertySelector selector,
                      Boolean * ok)
{
    float value = -1.0f;
    *ok = GetData(object, selector, kAudioObjectPropertyScopeOutput,
                  0, sizeof(value), &value) == noErr ? 1 : 0;
    return value;
}

/* ------------------------------------------------------------------------ */
/* IO helpers                                                               */

/* Feeds one IO cycle with a known ramp into the plug-in and returns what the
 * ring received, so gain and mute are verified on real sample data. */
static void RunIOCycle(
                       UInt32 frameCount,
                       float amplitude,
                       float * outFirstSample,
                       TNTGoRing * ring)
{
    float * mix = (float *)calloc((size_t)frameCount * TNTGO_RING_CHANNELS, sizeof(float));
    if (mix == NULL) { return; }
    for (size_t index = 0; index < (size_t)frameCount * TNTGO_RING_CHANNELS; index++)
    {
        mix[index] = amplitude;
    }

    AudioServerPlugInIOCycleInfo cycle;
    memset(&cycle, 0, sizeof(cycle));

    (*gRef)->StartIO(gRef, 2, 1);
    (*gRef)->BeginIOOperation(gRef, 2, 1, kAudioServerPlugInIOOperationWriteMix,
                              frameCount, &cycle);
    (*gRef)->DoIOOperation(gRef, 2, 3, 1, kAudioServerPlugInIOOperationWriteMix,
                           frameCount, &cycle, mix, NULL);
    (*gRef)->EndIOOperation(gRef, 2, 1, kAudioServerPlugInIOOperationWriteMix,
                            frameCount, &cycle);

    float * consumer = (float *)calloc((size_t)frameCount * TNTGO_RING_CHANNELS, sizeof(float));
    if (consumer != NULL)
    {
        uint32_t copied = tntgo_ring_read_frames(ring, consumer, frameCount);
        (void)copied;
        if (outFirstSample != NULL) { *outFirstSample = consumer[0]; }
        free(consumer);
    }
    free(mix);
}

/* ------------------------------------------------------------------------ */
/* Main                                                                     */

int main(int argc, char ** argv)
{
    if (argc < 2)
    {
        fprintf(stderr, "usage: %s <TNTGoSoftwareVolume.driver>\n", argv[0]);
        return 2;
    }
    CFStringRef path = CFStringCreateWithCString(NULL, argv[1], kCFStringEncodingUTF8);
    CFURLRef url = CFURLCreateWithFileSystemPath(NULL, path, kCFURLPOSIXPathStyle, true);
    if (url == NULL)
    {
        fprintf(stderr, "bad bundle path\n");
        return 2;
    }

    /* Load the plug-in exactly the way the HAL host does. */
    CFBundleRef bundle = CFBundleCreate(NULL, url);
    if (bundle == NULL)
    {
        fprintf(stderr, "CFBundleCreate failed\n");
        return 2;
    }
    if (!CFBundleLoadExecutable(bundle))
    {
        fprintf(stderr, "CFBundleLoadExecutable failed\n");
        return 2;
    }
    void * symbol = CFBundleGetFunctionPointerForName(bundle, CFSTR("TNTGoSoftwareVolume_Create"));
    if (symbol == NULL)
    {
        fprintf(stderr, "factory symbol missing\n");
        return 2;
    }

    typedef void * (* Factory)(CFAllocatorRef, CFUUIDRef);
    Factory factory = (Factory)symbol;
    CFUUIDRef type = CFUUIDCreateFromString(NULL, CFSTR("7E2DFEFB-9E8C-4F6B-94F4-0A87B25D5102"));
    AudioServerPlugInDriverInterface * interface =
        (AudioServerPlugInDriverInterface *)factory(NULL, type);
    AudioServerPlugInDriverRef driver = &interface;
    gRef = driver;
    Check(driver != NULL, "factory returns a driver interface");
    if (driver == NULL) { return 1; }

    AudioServerPlugInHostInterface host;
    memset(&host, 0, sizeof(host));
    Check((*driver)->Initialize(driver, &host) == noErr, "Initialize succeeds");
    void * queried = NULL;
    CFUUIDRef driverInterfaceUUID = kAudioServerPlugInDriverInterfaceUUID;
    /* QueryInterface takes a REFIID (the 16 raw bytes, not a CFUUIDRef), which
       is what the HAL host passes when it loads a plug-in. */
    CFUUIDBytes interfaceBytes = CFUUIDGetUUIDBytes(driverInterfaceUUID);
    Check((*driver)->QueryInterface(driver, interfaceBytes, &queried) == S_OK,
          "QueryInterface accepts the driver interface UUID");
    if (queried != NULL) { (*driver)->Release(queried); }

    /* ---- Plug-in identity ---- */
    Boolean ok = 0;
    CFStringRef bundleID = NULL;
    Check(GetData(kAudioObjectPlugInObject, kAudioPlugInPropertyBundleID,
                  kAudioObjectPropertyScopeGlobal, 0, sizeof(bundleID), &bundleID) == noErr,
          "plug-in bundle ID is readable");
    ok = bundleID != NULL
        && CFStringCompare(bundleID, CFSTR("dev.tntgo.mac.softwarevolume"), 0) == kCFCompareEqualTo;
    Check(ok, "bundle ID is dev.tntgo.mac.softwarevolume");
    if (bundleID != NULL) { CFRelease(bundleID); }

    AudioObjectID device = kAudioObjectUnknown;
    Check(GetData(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList,
                  kAudioObjectPropertyScopeGlobal, 0, sizeof(device), &device) == noErr,
          "device list is readable");
    Check(device != kAudioObjectUnknown, "device list contains one device");

    /* ---- Device identity ---- */
    CFStringRef deviceUID = NULL;
    Check(GetData(device, kAudioDevicePropertyDeviceUID,
                  kAudioObjectPropertyScopeGlobal, 0, sizeof(deviceUID), &deviceUID) == noErr,
          "device UID is readable");
    Check(deviceUID != NULL
          && CFStringCompare(deviceUID, CFSTR("dev.tntgo.mac.softwarevolume"), 0) == kCFCompareEqualTo,
          "device UID is stable and documented");
    if (deviceUID != NULL) { CFRelease(deviceUID); }

    UInt32 transport = 0;
    Check(GetData(device, kAudioDevicePropertyTransportType,
                  kAudioObjectPropertyScopeGlobal, 0, sizeof(transport), &transport) == noErr,
          "transport type is readable");
    Check(transport == kAudioDeviceTransportTypeVirtual, "transport type is virtual");

    Check(HasProperty(device, kAudioDevicePropertyDeviceCanBeDefaultDevice,
                      kAudioObjectPropertyScopeGlobal),
          "device can be the default output");
    Check(GetUInt32(device, kAudioDevicePropertyDeviceCanBeDefaultDevice, &ok) == 1 && ok,
          "device reports it may become the default output");

    /* ---- Output-only shape ---- */
    AudioStreamID stream = kAudioObjectUnknown;
    Check(GetData(device, kAudioDevicePropertyStreams,
                  kAudioObjectPropertyScopeOutput, 0, sizeof(stream), &stream) == noErr,
          "output stream is readable");
    Check(stream != kAudioObjectUnknown, "device publishes an output stream");
    /* Every device is asked for its input streams; the answer must be an empty
       list so `HardwareObjectList` never finds a virtual microphone. */
    Check(HasProperty(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput),
          "the input stream list property is answerable");
    {
        AudioObjectPropertyAddress address = {
            kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput,
            kAudioObjectPropertyElementMain
        };
        UInt32 size = 1;
        Check((*gRef)->GetPropertyDataSize(gRef, device, 0, &address, 0, NULL, &size) == noErr
              && size == 0,
              "the input stream list is empty (no virtual input is created)");
    }
    Check(!HasProperty(device, kAudioDevicePropertyVolumeScalar,
                       kAudioObjectPropertyScopeInput),
          "no input-scope volume property exists");

    UInt32 direction = 1;
    Check(GetData(stream, kAudioStreamPropertyDirection,
                  kAudioObjectPropertyScopeGlobal, 0, sizeof(direction), &direction) == noErr
          && direction == 0,
          "the only stream is an output stream");

    AudioStreamBasicDescription format;
    memset(&format, 0, sizeof(format));
    Check(GetData(stream, kAudioStreamPropertyPhysicalFormat,
                  kAudioObjectPropertyScopeGlobal, 0, sizeof(format), &format) == noErr,
          "stream format is readable");
    Check(format.mSampleRate == 48000.0, "stream runs at 48 kHz");
    Check(format.mChannelsPerFrame == 2, "stream is stereo");
    Check(format.mFormatFlags & kAudioFormatFlagIsFloat, "stream is float32");

    /* ---- Object graph: streams and controls ---- */
    {
        AudioObjectPropertyAddress address = {
            kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        UInt32 size = 0;
        Check((*gRef)->GetPropertyDataSize(gRef, device, 0, &address, 0, NULL, &size) == noErr
              && size == 3 * sizeof(AudioObjectID),
              "the device owns a stream and two controls");
        AudioObjectID objects[3] = { 0, 0, 0 };
        UInt32 used = 0;
        Check((*gRef)->GetPropertyData(gRef, device, 0, &address, 0, NULL, size, &used, objects) == noErr
              && objects[0] == stream,
              "owned objects list the output stream first");
    }
    {
        AudioObjectPropertyAddress address = {
            kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopeInput,
            kAudioObjectPropertyElementMain
        };
        UInt32 size = 1;
        Check((*gRef)->GetPropertyDataSize(gRef, device, 0, &address, 0, NULL, &size) == noErr
              && size == 0,
              "the device owns no input objects");
    }
    {
        AudioObjectPropertyAddress address = {
            kAudioObjectPropertyOwnedObjects, kAudioObjectPropertyScopePlayThrough,
            kAudioObjectPropertyElementMain
        };
        UInt32 size = 1;
        Check((*gRef)->GetPropertyDataSize(gRef, device, 0, &address, 0, NULL, &size) == noErr
              && size == 0,
              "the device owns no play-through objects");
    }
    /* ---- Streams and ControlList in all four scopes ---- */
    /* Real devices answer `Streams` in Global (the union of the other scopes),
       Input (empty) and Output, and reject it in PlayThrough; `ControlList` is
       device-wide and answered in every scope. Both were measured on
       BuiltInSpeakerDevice and on the TNT go endpoints with this same probe. */
    {
        const AudioObjectPropertyScope scopes[4] = {
            kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyScopeInput,
            kAudioObjectPropertyScopeOutput,
            kAudioObjectPropertyScopePlayThrough,
        };
        const char * names[4] = { "Global", "Input", "Output", "PlayThrough" };
        const UInt32 expectedStreams[4] = {
            (UInt32)sizeof(AudioStreamID), 0, (UInt32)sizeof(AudioStreamID), 0
        };
        const Boolean streamsHasProperty[4] = { 1, 1, 1, 0 };
        const Boolean controlListHasProperty[4] = { 1, 1, 1, 1 };
        const UInt32 expectedControls = 2 * (UInt32)sizeof(AudioObjectID);

        for (int index = 0; index < 4; index++)
        {
            AudioObjectPropertyAddress streamsAddress = {
                kAudioDevicePropertyStreams, scopes[index], kAudioObjectPropertyElementMain
            };
            AudioObjectPropertyAddress controlsAddress = {
                kAudioObjectPropertyControlList, scopes[index], kAudioObjectPropertyElementMain
            };

            char what[160];
            snprintf(what, sizeof(what), "Streams has a property in the %s scope", names[index]);
            Check(HasProperty(device, kAudioDevicePropertyStreams, scopes[index])
                  == streamsHasProperty[index], what);

            UInt32 streamsSize = 0;
            OSStatus streamsStatus = (*gRef)->GetPropertyDataSize(
                gRef, device, 0, &streamsAddress, 0, NULL, &streamsSize);
            snprintf(what, sizeof(what), "Streams(%s) reports %u bytes", names[index],
                     (unsigned)expectedStreams[index]);
            if (streamsHasProperty[index])
            {
                Check(streamsStatus == noErr && streamsSize == expectedStreams[index], what);
            }
            else
            {
                snprintf(what, sizeof(what), "Streams(%s) is an unknown property, not an empty list",
                         names[index]);
                Check(streamsStatus == kAudioHardwareUnknownPropertyError, what);
            }

            snprintf(what, sizeof(what), "ControlList has a property in the %s scope", names[index]);
            Check(HasProperty(device, kAudioObjectPropertyControlList, scopes[index])
                  == controlListHasProperty[index], what);

            UInt32 controlsSize = 0;
            snprintf(what, sizeof(what), "ControlList(%s) reports the volume and mute controls",
                     names[index]);
            Check((*gRef)->GetPropertyDataSize(gRef, device, 0, &controlsAddress, 0, NULL,
                                              &controlsSize) == noErr
                  && controlsSize == expectedControls, what);
        }

        /* The Global stream list must contain the output stream, not be empty. */
        AudioObjectPropertyAddress globalStreams = {
            kAudioDevicePropertyStreams, kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        AudioStreamID globalList[1] = { kAudioObjectUnknown };
        UInt32 used = 0;
        Check((*gRef)->GetPropertyData(gRef, device, 0, &globalStreams, 0, NULL,
                                       sizeof(globalList), &used, globalList) == noErr
              && globalList[0] == stream,
              "Streams(Global) returns the output stream (Global is the union of the scopes)");

        AudioObjectPropertyAddress inputStreams = {
            kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput,
            kAudioObjectPropertyElementMain
        };
        UInt32 inputSize = 1;
        Check((*gRef)->GetPropertyDataSize(gRef, device, 0, &inputStreams, 0, NULL, &inputSize) == noErr
              && inputSize == 0,
              "Streams(Input) is an empty list, so no virtual microphone is discoverable");
    }
    {
        /* An unknown object ID must not answer even for standard properties,
           otherwise a stale client ID looks like a live object. */
        Check(!HasProperty((AudioObjectID)99, kAudioObjectPropertyName,
                           kAudioObjectPropertyScopeGlobal),
              "an unknown object ID has no properties, not even Name");
    }
    {
        /* HasProperty and GetPropertyData must agree about elements. */
        AudioObjectPropertyAddress address = {
            kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, 3
        };
        Check(HasProperty(device, kAudioDevicePropertyVolumeScalar,
                          kAudioObjectPropertyScopeOutput),
              "the main element volume still exists");
        AudioObjectPropertyAddress elementAddress = {
            kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, 3
        };
        Check((*gRef)->HasProperty(gRef, device, 0, &elementAddress) == 0,
              "volume element 3 does not exist");
        Float32 value = 0;
        UInt32 used = 0;
        Check((*gRef)->GetPropertyData(gRef, device, 0, &elementAddress, 0, NULL,
                                       sizeof(value), &used, &value)
              == kAudioHardwareUnknownPropertyError,
              "volume element 3 cannot be read either");
        address.mElement = 1;
        Check((*gRef)->HasProperty(gRef, device, 0, &address) != 0,
              "volume element 1 still exists");
    }
    {
        AudioObjectPropertyAddress address = {
            kAudioObjectPropertyControlList, kAudioObjectPropertyScopeGlobal,
            kAudioObjectPropertyElementMain
        };
        UInt32 size = 0;
        Check((*gRef)->GetPropertyDataSize(gRef, device, 0, &address, 0, NULL, &size) == noErr
              && size == 2 * sizeof(AudioObjectID),
              "the control list reports volume and mute");
        AudioObjectID controls[2] = { 0, 0 };
        UInt32 used = 0;
        Check((*gRef)->GetPropertyData(gRef, device, 0, &address, 0, NULL, size, &used, controls) == noErr,
              "the control list is readable");
        Boolean muteSettable = IsSettable(controls[1], kAudioBooleanControlPropertyValue,
                                          kAudioObjectPropertyScopeOutput);
        Check(muteSettable, "the mute control object is settable through the control graph");
        UInt32 value = 1;
        AudioObjectPropertyAddress muteAddress = {
            kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeOutput,
            kAudioObjectPropertyElementMain
        };
        Check((*gRef)->SetPropertyData(gRef, controls[1], 0, &muteAddress, 0, NULL,
                                       sizeof(value), &value) == noErr,
              "mute written through the control object is accepted");
        UInt32 readBack = GetUInt32(device, kAudioDevicePropertyMute, &ok);
        Check(ok && readBack == 1, "a control-object write reaches the device property");
        value = 0;
        (*gRef)->SetPropertyData(gRef, controls[1], 0, &muteAddress, 0, NULL, sizeof(value), &value);
    }

    /* ---- Volume and mute ---- */
    Check(HasProperty(device, kAudioDevicePropertyVolumeScalar,
                      kAudioObjectPropertyScopeOutput),
          "device exposes software volume");
    Check(IsSettable(device, kAudioDevicePropertyVolumeScalar,
                     kAudioObjectPropertyScopeOutput),
          "software volume is settable");
    Check(HasProperty(device, kAudioDevicePropertyMute,
                      kAudioObjectPropertyScopeOutput),
          "device exposes mute");
    Check(IsSettable(device, kAudioDevicePropertyMute,
                     kAudioObjectPropertyScopeOutput),
          "mute is settable");

    Check(SetFloat(device, kAudioDevicePropertyVolumeScalar, 0.5f) == noErr,
          "setting volume 0.5 succeeds");
    float volume = GetFloat(device, kAudioDevicePropertyVolumeScalar, &ok);
    Check(ok && fabsf(volume - 0.5f) < 0.001f, "volume reads back 0.5");

    Check(SetFloat(device, kAudioDevicePropertyVolumeScalar, 1.7f) == noErr,
          "an out-of-range volume is accepted");
    volume = GetFloat(device, kAudioDevicePropertyVolumeScalar, &ok);
    Check(ok && fabsf(volume - 1.0f) < 0.001f, "out-of-range volume clamps to 1.0");

    float decibels = GetFloat(device, kAudioDevicePropertyVolumeDecibels, &ok);
    Check(ok && fabsf(decibels) < 0.001f, "0 dB corresponds to a scalar of 1.0");

    /* ---- Gain is applied to the sample data ---- */
    TNTGoRing * ring = tntgo_ring_attach();
    Check(ring != NULL, "consumer can attach the ring the driver created");
    if (ring == NULL) { return 1; }

    Check(SetFloat(device, kAudioDevicePropertyVolumeScalar, 1.0f) == noErr,
          "restore unity gain");

    float sample = 0.0f;
    RunIOCycle(64, 0.5f, &sample, ring);
    Check(fabsf(sample - 0.5f) < 0.0001f, "unity gain passes samples unchanged");

    Check(SetFloat(device, kAudioDevicePropertyVolumeScalar, 0.5f) == noErr,
          "set gain to 0.5");
    RunIOCycle(64, 0.5f, &sample, ring);
    Check(fabsf(sample - 0.25f) < 0.0001f, "the driver scales the mix by the software volume");

    Check(SetUInt32(device, kAudioDevicePropertyMute, 1) == noErr,
          "mute can be enabled");
    UInt32 muted = GetUInt32(device, kAudioDevicePropertyMute, &ok);
    Check(ok && muted == 1, "mute reads back enabled");
    RunIOCycle(64, 0.5f, &sample, ring);
    Check(fabsf(sample) < 0.0001f, "mute zeroes the mixed output");
    Check(tntgo_ring_load_flags(ring) & TNTGO_RING_FLAG_MUTED,
          "mute state is published to the consumer");

    Check(SetUInt32(device, kAudioDevicePropertyMute, 0) == noErr,
          "mute can be disabled");

    /* ---- IO bookkeeping ---- */
    UInt32 period = GetUInt32(device, kAudioDevicePropertyZeroTimeStampPeriod, &ok);
    Check(ok && period >= 10923, "zero time stamp period meets the HAL minimum");
    Float64 sampleTime = 1.0;
    UInt64 hostTime = 1;
    UInt64 seed = 0;
    Check((*gRef)->GetZeroTimeStamp(gRef, device, 1, &sampleTime, &hostTime, &seed) == noErr,
          "GetZeroTimeStamp answers while IO runs");
    Check(seed != 0, "clock seed is non-zero so clients can resynchronise");
    Check(fabs(fmod(sampleTime, (double)period)) < 0.5,
          "reported sample time lands on a period boundary");
    Check(tntgo_ring_load_heartbeat(ring) > 0, "the ring shows IO cycles");
    Check(tntgo_ring_load_write_frame(ring) > 0, "the driver wrote frames");
    Check(tntgo_ring_transport(ring) != TNTGO_RING_TRANSPORT_NONE,
          "the driver selected a transport");

    /* RunIOCycle started IO once per cycle; the device counts clients, so it
       must still report running until the last StopIO. */
    UInt32 running = GetUInt32(device, kAudioDevicePropertyDeviceIsRunning, &ok);
    Check(ok && running == 1, "device reports it is running while IO clients exist");
    for (int index = 0; index < 3; index++)
    {
        (*gRef)->StopIO(gRef, device, 1);
    }
    running = GetUInt32(device, kAudioDevicePropertyDeviceIsRunning, &ok);
    Check(ok && running == 0, "device reports it stopped after the last StopIO");

    tntgo_ring_release(ring);
    CFRelease(type);
    CFRelease(url);
    CFRelease(path);

    printf("\n%d checks, %d failures\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
