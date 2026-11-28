/*
 * TNTGoSoftwareVolume.c
 *
 * A from-scratch macOS AudioServerPlugIn (HAL driver) providing the TNT go
 * software-volume virtual output device.
 *
 * Shape of the device
 * -------------------
 * * One OUTPUT stream only. No input stream is declared, so macOS never
 *   presents a virtual microphone, the app needs no microphone permission, and
 *   the physical TNT go USB microphone stays the system input.
 * * The IO cycle implements only WriteMix: the fully mixed output PCM is
 *   multiplied by the software gain (zeroed when muted) and pushed into the
 *   shared ring. The TNT go app plays those frames to the physical TNT go USB
 *   speaker through a HAL output AudioUnit.
 * * Volume and mute are real AudioDevice properties of this device, so the
 *   system volume UI, the media keys and the app all address the same state.
 *   The gain is applied to sample data in this driver, not delegated to the
 *   USB speaker's firmware (whose mute command was observed not to stop
 *   playback).
 *
 * Provenance
 * ----------
 * The implementation follows the public contract in
 * CoreAudio/AudioServerPlugIn.h plus the AudioObject property model in
 * CoreAudio/AudioHardware.h; it contains no code from BlackHole, Loopback or
 * any other third-party driver. See THIRD_PARTY_NOTICES.md.
 *
 * Copyright (c) 2026 TZDXF. All rights reserved. Own implementation.
 */
#include <CoreAudio/AudioHardware.h>
#include <CoreAudio/AudioServerPlugIn.h>

#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <math.h>
#include <os/log.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

#include "TNTGoRingC.h"

/* ------------------------------------------------------------------------ */
#pragma mark - Constants

/* Factory UUID; must match the CFPlugInFactories key in Info.plist. */
#define kFactoryUUIDString  "7E2DFEFB-9E8C-4F6B-94F4-0A87B25D5102"
/* AudioObjectIDs owned by this plug-in. kAudioObjectPlugInObject is 1. */
enum
{
    kObjectID_PlugIn        = kAudioObjectPlugInObject,
    kObjectID_Device        = 2,
    kObjectID_OutputStream  = 3,
    kObjectID_VolumeControl = 4,
    kObjectID_MuteControl   = 5
};

/* The HAL canonical format: 48 kHz stereo float32. The ring uses the same
 * format, so the path never resamples or converts. */
#define kSampleRate             48000.0
#define kChannelCount           2
/* The HAL requires at least 10923 frames between reported zero time stamps;
 * 16384 is a power of two above that minimum. */
#define kZeroTimeStampPeriod    16384

/* Volume taper: scalar -> dB is 40*log10(scalar), the taper macOS itself uses
 * for its software volume sliders. */
#define kVolumeMinDecibels      (-96.0f)

/* Streams first, then controls: what kAudioObjectPropertyOwnedObjects reports
 * for the device. */
enum { kDeviceOwnedObjectCount = 3 };
#define kVolumeMaxDecibels      (0.0f)

static CFStringRef const kDriverName         = CFSTR("TNT go 软件音量");
static CFStringRef const kDriverManufacturer = CFSTR("TNT go for macOS");
static CFStringRef const kDeviceUID          = CFSTR("dev.tntgo.mac.softwarevolume");
static CFStringRef const kDeviceModelUID     = CFSTR("dev.tntgo.mac.softwarevolume.model");
static CFStringRef const kBundleID           = CFSTR("dev.tntgo.mac.softwarevolume");
static CFStringRef const kVolumeStoreKey     = CFSTR("softwareVolume");
static CFStringRef const kMuteStoreKey       = CFSTR("softwareMute");

static os_log_t gLog;

/* Forward declarations: the COM methods reference each other. */
static HRESULT TNTGo_QueryInterface(void * inDriver, REFIID inUUID, LPVOID * outInterface);
static ULONG   TNTGo_AddRef(void * inDriver);
static ULONG   TNTGo_Release(void * inDriver);

/* ------------------------------------------------------------------------ */
#pragma mark - Driver state

static AudioServerPlugInDriverInterface * gDriverInterface = NULL;
static _Atomic UInt32 gDriverRefCount;
static AudioServerPlugInHostRef gHost = NULL;

/* Software volume/mute, read on the realtime IO thread. */
static _Atomic float gVolumeScalar = 1.0f;
static _Atomic uint32_t gMuted = 0;

/* IO bookkeeping. The ring handle is created in Initialize and only replaced
 * while IO is stopped. */
static TNTGoRing * volatile gRing = NULL;
static atomic_uint gRunningClientCount;
static atomic_bool gRunning;

/* Clock anchors, re-established at every StartIO. */
static uint64_t gAnchorHostTime = 0;
static Float64  gAnchorSampleTime = 0.0;
static double   gHostTicksPerSecond = 1.0;
static UInt64   gTimeStampSeed = 1;

/* ------------------------------------------------------------------------ */
#pragma mark - Notifications

static void NotifyPropertyChanged(
    AudioObjectID objectID,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyScope scope)
{
    if (gHost == NULL || gHost->PropertiesChanged == NULL) { return; }
    AudioObjectPropertyAddress address = { selector, scope, kAudioObjectPropertyElementMain };
    gHost->PropertiesChanged(gHost, objectID, 1, &address);
}

/* ------------------------------------------------------------------------ */
#pragma mark - Persistent settings

static void StoreFloat(CFStringRef key, float value)
{
    if (gHost == NULL || gHost->WriteToStorage == NULL) { return; }
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberFloat32Type, &value);
    if (number == NULL) { return; }
    gHost->WriteToStorage(gHost, key, number);
    CFRelease(number);
}

static Boolean LoadFloat(CFStringRef key, float * outValue)
{
    if (gHost == NULL || gHost->CopyFromStorage == NULL || outValue == NULL) { return false; }
    CFPropertyListRef stored = NULL;
    if (gHost->CopyFromStorage(gHost, key, &stored) != noErr || stored == NULL) { return false; }
    Boolean valid = false;
    if (CFGetTypeID(stored) == CFNumberGetTypeID())
    {
        valid = CFNumberGetValue((CFNumberRef)stored, kCFNumberFloat32Type, outValue);
    }
    CFRelease(stored);
    return valid;
}

/* ------------------------------------------------------------------------ */
#pragma mark - Volume math

static float ClampScalar(float scalar)
{
    if (scalar < 0.0f) { return 0.0f; }
    if (scalar > 1.0f) { return 1.0f; }
    return scalar;
}

static float ScalarToDecibels(float scalar)
{
    if (scalar <= 0.0f) { return kVolumeMinDecibels; }
    float decibels = 40.0f * log10f(scalar);
    if (decibels < kVolumeMinDecibels) { return kVolumeMinDecibels; }
    if (decibels > kVolumeMaxDecibels) { return kVolumeMaxDecibels; }
    return decibels;
}

static float DecibelsToScalar(float decibels)
{
    if (decibels <= kVolumeMinDecibels) { return 0.0f; }
    if (decibels >= kVolumeMaxDecibels) { return 1.0f; }
    return ClampScalar(powf(10.0f, decibels / 40.0f));
}

/* ------------------------------------------------------------------------ */
#pragma mark - COM lifecycle

static HRESULT TNTGo_QueryInterface(
    void * inDriver,
    REFIID inUUID,
    LPVOID * outInterface)
{
    (void)inDriver;
    if (outInterface == NULL) { return EINVAL; }
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) { return EINVAL; }

    HRESULT result = ENOENT;
    if (CFEqual(requested, IUnknownUUID)
        || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID))
    {
        TNTGo_AddRef(NULL);
        *outInterface = gDriverInterface;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG TNTGo_AddRef(void * inDriver)
{
    (void)inDriver;
    return atomic_fetch_add(&gDriverRefCount, 1u) + 1u;
}

static ULONG TNTGo_Release(void * inDriver)
{
    (void)inDriver;
    return atomic_fetch_sub(&gDriverRefCount, 1u) - 1u;
}

static OSStatus TNTGo_Initialize(
    AudioServerPlugInDriverRef inDriver,
    AudioServerPlugInHostRef inHost)
{
    (void)inDriver;
    gHost = inHost;

    float storedVolume = 1.0f;
    if (LoadFloat(kVolumeStoreKey, &storedVolume))
    {
        atomic_store(&gVolumeScalar, ClampScalar(storedVolume));
    }
    float storedMute = 0.0f;
    if (LoadFloat(kMuteStoreKey, &storedMute))
    {
        atomic_store(&gMuted, storedMute != 0.0f ? 1u : 0u);
    }

    /* Create the transport now: Initialize runs off the realtime thread, and
     * an existing ring lets the app show route status before any IO starts. */
    gRing = tntgo_ring_create();
    if (gRing == NULL)
    {
        os_log_error(gLog, "TNT go software volume: no shared transport available");
    }
    return noErr;
}

static OSStatus TNTGo_CreateDevice(
    AudioServerPlugInDriverRef inDriver,
    CFDictionaryRef inDescription,
    const AudioServerPlugInClientInfo * inClientInfo,
    AudioObjectID * outDeviceObjectID)
{
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    /* The device is part of the plug-in itself and is never created on demand. */
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus TNTGo_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID)
{
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus TNTGo_AddDeviceClient(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    const AudioServerPlugInClientInfo * inClientInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return noErr;
}

static OSStatus TNTGo_RemoveDeviceClient(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    const AudioServerPlugInClientInfo * inClientInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return noErr;
}

static OSStatus TNTGo_PerformDeviceConfigurationChange(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt64 inChangeAction,
    void * inChangeInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus TNTGo_AbortDeviceConfigurationChange(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt64 inChangeAction,
    void * inChangeInfo)
{
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareUnsupportedOperationError;
}

/* ------------------------------------------------------------------------ */
#pragma mark - Property shape helpers

static Boolean IsStandardObjectProperty(const AudioObjectPropertyAddress * address)
{
    switch (address->mSelector)
    {
        case kAudioObjectPropertyBaseClass:
        case kAudioObjectPropertyClass:
        case kAudioObjectPropertyOwner:
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyModelName:
        case kAudioObjectPropertyManufacturer:
        case kAudioObjectPropertyOwnedObjects:
        case kAudioObjectPropertyElementCategoryName:
        case kAudioObjectPropertyElementNumberName:
            return true;
        default:
            return false;
    }
}

static Boolean IsDeviceProperty(const AudioObjectPropertyAddress * address)
{
    switch (address->mSelector)
    {
        case kAudioDevicePropertyDeviceUID:
        case kAudioDevicePropertyModelUID:
        case kAudioDevicePropertyTransportType:
        case kAudioDevicePropertyRelatedDevices:
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceIsRunning:
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertyStreams:
        case kAudioObjectPropertyControlList:
        case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyNominalSampleRate:
        case kAudioDevicePropertyAvailableNominalSampleRates:
        case kAudioDevicePropertyIsHidden:
        case kAudioDevicePropertyPreferredChannelsForStereo:
        case kAudioDevicePropertyPreferredChannelLayout:
        case kAudioDevicePropertyZeroTimeStampPeriod:
        case kAudioDevicePropertyClockAlgorithm:
        case kAudioDevicePropertyClockIsStable:
        case kAudioDevicePropertyVolumeScalar:
        case kAudioDevicePropertyVolumeDecibels:
        case kAudioDevicePropertyVolumeRangeDecibels:
        case kAudioDevicePropertyVolumeScalarToDecibels:
        case kAudioDevicePropertyVolumeDecibelsToScalar:
        case kAudioDevicePropertyMute:
            return true;
        default:
            return false;
    }
}

static Boolean IsStreamProperty(const AudioObjectPropertyAddress * address)
{
    switch (address->mSelector)
    {
        case kAudioStreamPropertyIsActive:
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyTerminalType:
        case kAudioStreamPropertyStartingChannel:
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyPhysicalFormat:
        case kAudioStreamPropertyAvailablePhysicalFormats:
            return true;
        default:
            return false;
    }
}

/* Only the main element and the two stereo channel elements exist; asking for
 * element 3+ is a client mistake, and HasProperty says so too. */
static Boolean IsVolumeElementSettable(UInt32 element)
{
    return element == kAudioObjectPropertyElementMain || element <= kChannelCount;
}

static Boolean IsKnownObjectID(AudioObjectID objectID)
{
    switch (objectID)
    {
        case kObjectID_PlugIn:
        case kObjectID_Device:
        case kObjectID_OutputStream:
        case kObjectID_VolumeControl:
        case kObjectID_MuteControl:
            return true;
        default:
            return false;
    }
}

/* ------------------------------------------------------------------------ */
#pragma mark - HasProperty

static Boolean TNTGo_HasProperty(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress * inAddress)
{
    (void)inDriver; (void)inClientProcessID;
    if (inAddress == NULL) { return false; }
    /* An unknown object ID has no properties at all, not even Name: otherwise a
       client probing a stale ID would see a phantom object. */
    if (!IsKnownObjectID(inObjectID)) { return false; }

    if (IsStandardObjectProperty(inAddress)) { return true; }

    switch (inObjectID)
    {
        case kObjectID_PlugIn:
            switch (inAddress->mSelector)
            {
                case kAudioPlugInPropertyBundleID:
                case kAudioPlugInPropertyDeviceList:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                    return true;
                default:
                    return false;
            }

        case kObjectID_Device:
            if (inAddress->mScope == kAudioObjectPropertyScopePlayThrough)
            {
                /* Real devices reject `Streams` in the play-through scope (a
                   virtual device has no play-through side either), while
                   `ControlList` is device-wide and every real device answers it
                   in all four scopes. */
                return inAddress->mSelector == kAudioObjectPropertyControlList;
            }
            if (inAddress->mScope == kAudioObjectPropertyScopeInput)
            {
                /* No input streams exist. `Streams` and the device-wide
                   `ControlList` still have to answer (with an empty stream list
                   and the real controls respectively); every other input-scope
                   property does not exist, so a virtual input device can never
                   be discovered here. */
                return inAddress->mSelector == kAudioDevicePropertyStreams
                    || inAddress->mSelector == kAudioObjectPropertyControlList;
            }
            if (inAddress->mSelector == kAudioDevicePropertyVolumeScalar
                || inAddress->mSelector == kAudioDevicePropertyVolumeDecibels
                || inAddress->mSelector == kAudioDevicePropertyVolumeScalarToDecibels
                || inAddress->mSelector == kAudioDevicePropertyVolumeDecibelsToScalar
                || inAddress->mSelector == kAudioDevicePropertyMute)
            {
                /* Volume/mute only exist on the elements that exist. Keeping
                   HasProperty and GetPropertyData in agreement matters: a client
                   that trusts HasProperty must not be able to read a property
                   that GetPropertyData then rejects. */
                return IsVolumeElementSettable(inAddress->mElement);
            }
            return IsDeviceProperty(inAddress);

        case kObjectID_OutputStream:
            return IsStreamProperty(inAddress);

        case kObjectID_VolumeControl:
            switch (inAddress->mSelector)
            {
                case kAudioLevelControlPropertyScalarValue:
                case kAudioLevelControlPropertyDecibelValue:
                case kAudioLevelControlPropertyDecibelRange:
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                    return true;
                default:
                    return false;
            }

        case kObjectID_MuteControl:
            switch (inAddress->mSelector)
            {
                case kAudioBooleanControlPropertyValue:
                case kAudioControlPropertyScope:
                case kAudioControlPropertyElement:
                    return true;
                default:
                    return false;
            }

        default:
            return false;
    }
}

/* ------------------------------------------------------------------------ */
#pragma mark - IsPropertySettable

static OSStatus TNTGo_IsPropertySettable(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress * inAddress,
    Boolean * outIsSettable)
{
    (void)inDriver; (void)inClientProcessID;
    if (inAddress == NULL || outIsSettable == NULL) { return kAudio_ParamError; }
    if (!TNTGo_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress))
    {
        return kAudioHardwareUnknownPropertyError;
    }

    Boolean settable = false;
    switch (inObjectID)
    {
        case kObjectID_Device:
            switch (inAddress->mSelector)
            {
                case kAudioDevicePropertyVolumeScalar:
                case kAudioDevicePropertyVolumeDecibels:
                case kAudioDevicePropertyMute:
                case kAudioDevicePropertyPreferredChannelsForStereo:
                case kAudioDevicePropertyPreferredChannelLayout:
                    settable = inAddress->mScope != kAudioObjectPropertyScopeInput
                        && (inAddress->mSelector != kAudioDevicePropertyVolumeScalar
                            || IsVolumeElementSettable(inAddress->mElement));
                    break;
                default:
                    break;
            }
            break;

        case kObjectID_VolumeControl:
            settable = inAddress->mSelector == kAudioLevelControlPropertyScalarValue
                || inAddress->mSelector == kAudioLevelControlPropertyDecibelValue;
            break;

        case kObjectID_MuteControl:
            settable = inAddress->mSelector == kAudioBooleanControlPropertyValue;
            break;

        default:
            break;
    }
    *outIsSettable = settable ? 1 : 0;
    return noErr;
}

/* ------------------------------------------------------------------------ */
#pragma mark - GetPropertyDataSize

static OSStatus TNTGo_GetPropertyDataSize(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inQualifierDataSize,
    const void * inQualifierData,
    UInt32 * outDataSize)
{
    (void)inDriver; (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inAddress == NULL || outDataSize == NULL) { return kAudio_ParamError; }
    if (!TNTGo_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress))
    {
        return kAudioHardwareUnknownPropertyError;
    }

    if (IsStandardObjectProperty(inAddress))
    {
        switch (inAddress->mSelector)
        {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyOwner:
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyOwnedObjects:
                if (inObjectID == kObjectID_PlugIn)
                {
                    *outDataSize = sizeof(AudioObjectID);
                }
                else if (inObjectID == kObjectID_Device)
                {
                    *outDataSize = inAddress->mScope == kAudioObjectPropertyScopeGlobal
                        || inAddress->mScope == kAudioObjectPropertyScopeOutput
                        ? kDeviceOwnedObjectCount * (UInt32)sizeof(AudioObjectID)
                        : 0;
                }
                else
                {
                    *outDataSize = 0;
                }
                return noErr;
            default:
                *outDataSize = sizeof(CFStringRef);
                return noErr;
        }
    }

    switch (inObjectID)
    {
        case kObjectID_PlugIn:
            if (inAddress->mSelector == kAudioPlugInPropertyBundleID)
            {
                *outDataSize = sizeof(CFStringRef);
            }
            else
            {
                *outDataSize = sizeof(AudioObjectID);
            }
            return noErr;

        case kObjectID_Device:
            switch (inAddress->mSelector)
            {
                case kAudioDevicePropertyDeviceUID:
                case kAudioDevicePropertyModelUID:
                    *outDataSize = sizeof(CFStringRef);
                    return noErr;
                case kAudioDevicePropertyTransportType:
                case kAudioDevicePropertyClockDomain:
                case kAudioDevicePropertyDeviceIsAlive:
                case kAudioDevicePropertyDeviceIsRunning:
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                case kAudioDevicePropertyLatency:
                case kAudioDevicePropertySafetyOffset:
                case kAudioDevicePropertyIsHidden:
                case kAudioDevicePropertyZeroTimeStampPeriod:
                case kAudioDevicePropertyClockAlgorithm:
                case kAudioDevicePropertyClockIsStable:
                case kAudioDevicePropertyMute:
                    *outDataSize = sizeof(UInt32);
                    return noErr;
                case kAudioDevicePropertyStreams:
                    /* Global is the union of the other scopes, so it reports the
                       same single output stream; Input has no streams at all. */
                    *outDataSize = inAddress->mScope == kAudioObjectPropertyScopeInput
                        ? 0
                        : sizeof(AudioStreamID);
                    return noErr;
                case kAudioObjectPropertyControlList:
                    /* Device-wide list: real devices report it in every scope. */
                    *outDataSize = 2 * (UInt32)sizeof(AudioObjectID);
                    return noErr;
                case kAudioDevicePropertyRelatedDevices:
                    *outDataSize = 0;
                    return noErr;
                case kAudioDevicePropertyNominalSampleRate:
                    *outDataSize = sizeof(Float64);
                    return noErr;
                case kAudioDevicePropertyAvailableNominalSampleRates:
                case kAudioDevicePropertyVolumeRangeDecibels:
                    *outDataSize = sizeof(AudioValueRange);
                    return noErr;
                case kAudioDevicePropertyVolumeScalar:
                case kAudioDevicePropertyVolumeDecibels:
                case kAudioDevicePropertyVolumeScalarToDecibels:
                case kAudioDevicePropertyVolumeDecibelsToScalar:
                    *outDataSize = sizeof(Float32);
                    return noErr;
                case kAudioDevicePropertyPreferredChannelsForStereo:
                    *outDataSize = kChannelCount * sizeof(UInt32);
                    return noErr;
                case kAudioDevicePropertyPreferredChannelLayout:
                    *outDataSize = sizeof(AudioChannelLayout);
                    return noErr;
                default:
                    break;
            }
            break;

        case kObjectID_OutputStream:
            switch (inAddress->mSelector)
            {
                case kAudioStreamPropertyIsActive:
                case kAudioStreamPropertyDirection:
                case kAudioStreamPropertyTerminalType:
                case kAudioStreamPropertyStartingChannel:
                    *outDataSize = sizeof(UInt32);
                    return noErr;
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                    *outDataSize = sizeof(AudioStreamBasicDescription);
                    return noErr;
                default:
                    *outDataSize = sizeof(AudioStreamRangedDescription);
                    return noErr;
            }

        case kObjectID_VolumeControl:
            switch (inAddress->mSelector)
            {
                case kAudioLevelControlPropertyScalarValue:
                case kAudioLevelControlPropertyDecibelValue:
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                case kAudioLevelControlPropertyConvertDecibelsToScalar:
                    *outDataSize = sizeof(Float32);
                    return noErr;
                case kAudioLevelControlPropertyDecibelRange:
                    *outDataSize = sizeof(AudioValueRange);
                    return noErr;
                default:
                    *outDataSize = sizeof(UInt32);
                    return noErr;
            }

        case kObjectID_MuteControl:
            *outDataSize = sizeof(UInt32);
            return noErr;

        default:
            break;
    }
    return kAudioHardwareUnknownPropertyError;
}

/* ------------------------------------------------------------------------ */
#pragma mark - GetPropertyData: object identity

static AudioClassID ObjectClass(AudioObjectID objectID)
{
    switch (objectID)
    {
        case kObjectID_PlugIn:        return kAudioPlugInClassID;
        case kObjectID_Device:        return kAudioDeviceClassID;
        case kObjectID_OutputStream:  return kAudioStreamClassID;
        case kObjectID_VolumeControl: return kAudioVolumeControlClassID;
        case kObjectID_MuteControl:   return kAudioMuteControlClassID;
        default:                      return 0;
    }
}

static AudioClassID ObjectBaseClass(AudioObjectID objectID)
{
    switch (objectID)
    {
        case kObjectID_PlugIn:
        case kObjectID_Device:
        case kObjectID_OutputStream:
        case kObjectID_VolumeControl:
        case kObjectID_MuteControl:
            return kAudioObjectClassID;
        default:
            return 0;
    }
}

static AudioObjectID ObjectOwner(AudioObjectID objectID)
{
    switch (objectID)
    {
        case kObjectID_PlugIn:        return kAudioObjectSystemObject;
        case kObjectID_Device:        return kObjectID_PlugIn;
        case kObjectID_OutputStream:
        case kObjectID_VolumeControl:
        case kObjectID_MuteControl:   return kObjectID_Device;
        default:                      return kAudioObjectUnknown;
    }
}

static CFStringRef ObjectName(AudioObjectID objectID)
{
    switch (objectID)
    {
        case kObjectID_PlugIn:
        case kObjectID_Device:        return kDriverName;
        case kObjectID_OutputStream:  return CFSTR("TNT go 软件音量输出");
        case kObjectID_VolumeControl: return CFSTR("TNT go 软件音量音量");
        case kObjectID_MuteControl:   return CFSTR("TNT go 软件音量静音");
        default:                      return CFSTR("");
    }
}

static CFStringRef ObjectModelName(AudioObjectID objectID)
{
    switch (objectID)
    {
        case kObjectID_PlugIn:
        case kObjectID_Device:  return kDeviceModelUID;
        case kObjectID_OutputStream: return CFSTR("Output");
        default:                return CFSTR("");
    }
}

static CFStringRef ObjectManufacturer(AudioObjectID objectID)
{
    switch (objectID)
    {
        case kObjectID_PlugIn:
        case kObjectID_Device:  return kDriverManufacturer;
        default:                return CFSTR("");
    }
}

static void FillStreamFormat(AudioStreamBasicDescription * format)
{
    memset(format, 0, sizeof(*format));
    format->mSampleRate = kSampleRate;
    format->mFormatID = kAudioFormatLinearPCM;
    format->mFormatFlags = kAudioFormatFlagIsFloat
        | kAudioFormatFlagIsPacked
        | kAudioFormatFlagsNativeEndian;
    format->mBytesPerPacket = sizeof(float) * kChannelCount;
    format->mFramesPerPacket = 1;
    format->mBytesPerFrame = sizeof(float) * kChannelCount;
    format->mChannelsPerFrame = kChannelCount;
    format->mBitsPerChannel = sizeof(float) * 8;
}

/* ------------------------------------------------------------------------ */
#pragma mark - GetPropertyData

/* Writes `size` bytes if the caller's buffer is large enough; otherwise reports
 * the required size. `retain` marks a CFTypeRef the caller receives owned. */
static OSStatus EmitData(
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData,
    UInt32 size,
    const void * value)
{
    if (inDataSize < size)
    {
        *outDataSize = size;
        return kAudioHardwareBadPropertySizeError;
    }
    if (outData != NULL)
    {
        memcpy(outData, value, size);
    }
    *outDataSize = size;
    return noErr;
}

static OSStatus EmitString(
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData,
    CFStringRef value)
{
    UInt32 size = sizeof(CFStringRef);
    if (inDataSize < size)
    {
        *outDataSize = size;
        return kAudioHardwareBadPropertySizeError;
    }
    if (outData != NULL)
    {
        CFRetain(value);
        memcpy(outData, &value, size);
    }
    *outDataSize = size;
    return noErr;
}

static OSStatus GetStandardObjectProperty(
    AudioObjectID inObjectID,
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    switch (inAddress->mSelector)
    {
        case kAudioObjectPropertyBaseClass:
        {
            AudioClassID value = ObjectBaseClass(inObjectID);
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioObjectPropertyClass:
        {
            AudioClassID value = ObjectClass(inObjectID);
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioObjectPropertyOwner:
        {
            AudioObjectID value = ObjectOwner(inObjectID);
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioObjectPropertyName:
            return EmitString(inDataSize, outDataSize, outData, ObjectName(inObjectID));
        case kAudioObjectPropertyModelName:
            return EmitString(inDataSize, outDataSize, outData, ObjectModelName(inObjectID));
        case kAudioObjectPropertyManufacturer:
            return EmitString(inDataSize, outDataSize, outData, ObjectManufacturer(inObjectID));
        case kAudioObjectPropertyOwnedObjects:
        {
            AudioObjectID values[kDeviceOwnedObjectCount] = { kAudioObjectUnknown };
            UInt32 count = 0;
            if (inObjectID == kObjectID_PlugIn)
            {
                values[0] = kObjectID_Device;
                count = 1;
            }
            else if (inObjectID == kObjectID_Device)
            {
                if (inAddress->mScope != kAudioObjectPropertyScopeGlobal
                    && inAddress->mScope != kAudioObjectPropertyScopeOutput)
                {
                    /* No input or play-through objects exist, so clients
                       enumerating those scopes find nothing to use as a
                       microphone. */
                    *outDataSize = 0;
                    return noErr;
                }
                /* Streams first, then controls, which is the order the HAL
                   itself uses when it walks a device. */
                values[0] = kObjectID_OutputStream;
                values[1] = kObjectID_VolumeControl;
                values[2] = kObjectID_MuteControl;
                count = kDeviceOwnedObjectCount;
            }
            UInt32 size = count * (UInt32)sizeof(AudioObjectID);
            if (inDataSize < size)
            {
                *outDataSize = size;
                return kAudioHardwareBadPropertySizeError;
            }
            if (outData != NULL && size > 0) { memcpy(outData, values, size); }
            *outDataSize = size;
            return noErr;
        }
        default:
            return EmitString(inDataSize, outDataSize, outData, CFSTR(""));
    }
}

static OSStatus GetPlugInPropertyData(
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inQualifierDataSize,
    const void * inQualifierData,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    switch (inAddress->mSelector)
    {
        case kAudioPlugInPropertyBundleID:
            return EmitString(inDataSize, outDataSize, outData, kBundleID);
        case kAudioPlugInPropertyDeviceList:
        {
            AudioObjectID device = kObjectID_Device;
            return EmitData(inDataSize, outDataSize, outData, sizeof(device), &device);
        }
        case kAudioPlugInPropertyTranslateUIDToDevice:
        {
            AudioObjectID device = kAudioObjectUnknown;
            if (inQualifierData != NULL && inQualifierDataSize == sizeof(CFStringRef))
            {
                CFStringRef requested = *(const CFStringRef *)inQualifierData;
                if (requested != NULL && CFStringCompare(requested, kDeviceUID, 0) == kCFCompareEqualTo)
                {
                    device = kObjectID_Device;
                }
            }
            return EmitData(inDataSize, outDataSize, outData, sizeof(device), &device);
        }
        default:
            return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus GetDevicePropertyData(
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inQualifierDataSize,
    const void * inQualifierData,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    switch (inAddress->mSelector)
    {
        case kAudioDevicePropertyDeviceUID:
            return EmitString(inDataSize, outDataSize, outData, kDeviceUID);
        case kAudioDevicePropertyModelUID:
            return EmitString(inDataSize, outDataSize, outData, kDeviceModelUID);

        case kAudioDevicePropertyTransportType:
        {
            UInt32 value = kAudioDeviceTransportTypeVirtual;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyClockAlgorithm:
        {
            UInt32 value = kAudioDeviceClockAlgorithmRaw;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyZeroTimeStampPeriod:
        {
            UInt32 value = kZeroTimeStampPeriod;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyClockIsStable:
        {
            UInt32 value = 1;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertySafetyOffset:
        {
            UInt32 value = 48;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyLatency:
        {
            UInt32 value = 0;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        {
            UInt32 value = 1;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyDeviceIsRunning:
        {
            UInt32 value = atomic_load(&gRunning) ? 1 : 0;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyIsHidden:
        {
            UInt32 value = 0;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyStreams:
        {
            if (inAddress->mScope == kAudioObjectPropertyScopeInput)
            {
                *outDataSize = 0;
                return noErr;
            }
            AudioStreamID stream = kObjectID_OutputStream;
            return EmitData(inDataSize, outDataSize, outData, sizeof(stream), &stream);
        }
        case kAudioObjectPropertyControlList:
        {
            AudioObjectID controls[2] = { kObjectID_VolumeControl, kObjectID_MuteControl };
            return EmitData(inDataSize, outDataSize, outData, sizeof(controls), controls);
        }
        case kAudioDevicePropertyRelatedDevices:
        {
            /* No related devices: the physical speaker is a separate, real
               device that the app targets explicitly. */
            *outDataSize = 0;
            return noErr;
        }
        case kAudioDevicePropertyNominalSampleRate:
        {
            Float64 value = kSampleRate;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyAvailableNominalSampleRates:
        {
            AudioValueRange range = { kSampleRate, kSampleRate };
            return EmitData(inDataSize, outDataSize, outData, sizeof(range), &range);
        }
        case kAudioDevicePropertyVolumeRangeDecibels:
        {
            AudioValueRange range = { kVolumeMinDecibels, kVolumeMaxDecibels };
            return EmitData(inDataSize, outDataSize, outData, sizeof(range), &range);
        }
        case kAudioDevicePropertyVolumeScalar:
        case kAudioDevicePropertyVolumeDecibels:
        case kAudioDevicePropertyVolumeScalarToDecibels:
        case kAudioDevicePropertyVolumeDecibelsToScalar:
        {
            if (!IsVolumeElementSettable(inAddress->mElement))
            {
                return kAudioHardwareUnknownPropertyError;
            }
            float scalar = atomic_load(&gVolumeScalar);
            float value = 0.0f;
            switch (inAddress->mSelector)
            {
                case kAudioDevicePropertyVolumeScalar:
                    value = scalar;
                    break;
                case kAudioDevicePropertyVolumeDecibels:
                    value = ScalarToDecibels(scalar);
                    break;
                case kAudioDevicePropertyVolumeScalarToDecibels:
                    value = inQualifierData != NULL
                        ? ScalarToDecibels(*(const Float32 *)inQualifierData)
                        : ScalarToDecibels(scalar);
                    (void)inQualifierDataSize;
                    break;
                default:
                    value = inQualifierData != NULL
                        ? DecibelsToScalar(*(const Float32 *)inQualifierData)
                        : ScalarToDecibels(scalar);
                    (void)inQualifierDataSize;
                    break;
            }
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyMute:
        {
            UInt32 value = atomic_load(&gMuted);
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioDevicePropertyPreferredChannelsForStereo:
        {
            UInt32 channels[2] = { 1, 2 };
            return EmitData(inDataSize, outDataSize, outData, sizeof(channels), channels);
        }
        case kAudioDevicePropertyPreferredChannelLayout:
        {
            AudioChannelLayout layout;
            size_t size = sizeof(layout);
            memset(&layout, 0, size);
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo;
            return EmitData(inDataSize, outDataSize, outData, (UInt32)size, &layout);
        }
        default:
            return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus GetStreamPropertyData(
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    switch (inAddress->mSelector)
    {
        case kAudioStreamPropertyIsActive:
        {
            UInt32 value = 1;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioStreamPropertyDirection:
        {
            /* 0 == output. This stream never carries input. */
            UInt32 value = 0;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioStreamPropertyTerminalType:
        {
            UInt32 value = kAudioStreamTerminalTypeSpeaker;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioStreamPropertyStartingChannel:
        {
            UInt32 value = 1;
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
        {
            AudioStreamBasicDescription format;
            FillStreamFormat(&format);
            return EmitData(inDataSize, outDataSize, outData, sizeof(format), &format);
        }
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats:
        {
            AudioStreamRangedDescription description;
            memset(&description, 0, sizeof(description));
            FillStreamFormat(&description.mFormat);
            description.mSampleRateRange.mMinimum = kSampleRate;
            description.mSampleRateRange.mMaximum = kSampleRate;
            return EmitData(inDataSize, outDataSize, outData, sizeof(description), &description);
        }
        default:
            return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus GetControlScopeOrElement(
    AudioObjectPropertySelector selector,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    UInt32 value = selector == kAudioControlPropertyScope
        ? kAudioObjectPropertyScopeOutput
        : kAudioObjectPropertyElementMain;
    return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
}

static OSStatus GetVolumeControlPropertyData(
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inQualifierDataSize,
    const void * inQualifierData,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    switch (inAddress->mSelector)
    {
        case kAudioLevelControlPropertyScalarValue:
        case kAudioLevelControlPropertyDecibelValue:
        case kAudioLevelControlPropertyConvertScalarToDecibels:
        case kAudioLevelControlPropertyConvertDecibelsToScalar:
        {
            (void)inQualifierDataSize;
            float scalar = atomic_load(&gVolumeScalar);
            float value = 0.0f;
            switch (inAddress->mSelector)
            {
                case kAudioLevelControlPropertyScalarValue:
                    value = scalar;
                    break;
                case kAudioLevelControlPropertyDecibelValue:
                    value = ScalarToDecibels(scalar);
                    break;
                case kAudioLevelControlPropertyConvertScalarToDecibels:
                    value = inQualifierData != NULL
                        ? ScalarToDecibels(*(const Float32 *)inQualifierData)
                        : ScalarToDecibels(scalar);
                    break;
                default:
                    value = inQualifierData != NULL
                        ? DecibelsToScalar(*(const Float32 *)inQualifierData)
                        : DecibelsToScalar(ScalarToDecibels(scalar));
                    break;
            }
            return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
        }
        case kAudioLevelControlPropertyDecibelRange:
        {
            AudioValueRange range = { kVolumeMinDecibels, kVolumeMaxDecibels };
            return EmitData(inDataSize, outDataSize, outData, sizeof(range), &range);
        }
        default:
            return GetControlScopeOrElement(inAddress->mSelector, inDataSize, outDataSize, outData);
    }
}

static OSStatus GetMuteControlPropertyData(
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    if (inAddress->mSelector == kAudioBooleanControlPropertyValue)
    {
        UInt32 value = atomic_load(&gMuted);
        return EmitData(inDataSize, outDataSize, outData, sizeof(value), &value);
    }
    return GetControlScopeOrElement(inAddress->mSelector, inDataSize, outDataSize, outData);
}

static OSStatus TNTGo_GetPropertyData(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inQualifierDataSize,
    const void * inQualifierData,
    UInt32 inDataSize,
    UInt32 * outDataSize,
    void * outData)
{
    (void)inDriver; (void)inClientProcessID;
    if (inAddress == NULL || outDataSize == NULL) { return kAudio_ParamError; }
    if (!TNTGo_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress))
    {
        return kAudioHardwareUnknownPropertyError;
    }

    if (IsStandardObjectProperty(inAddress))
    {
        return GetStandardObjectProperty(inObjectID, inAddress, inDataSize, outDataSize, outData);
    }

    switch (inObjectID)
    {
        case kObjectID_PlugIn:
            return GetPlugInPropertyData(inAddress, inQualifierDataSize, inQualifierData,
                                         inDataSize, outDataSize, outData);
        case kObjectID_Device:
            return GetDevicePropertyData(inAddress, inQualifierDataSize, inQualifierData,
                                         inDataSize, outDataSize, outData);
        case kObjectID_OutputStream:
            return GetStreamPropertyData(inAddress, inDataSize, outDataSize, outData);
        case kObjectID_VolumeControl:
            return GetVolumeControlPropertyData(inAddress, inQualifierDataSize, inQualifierData,
                                                inDataSize, outDataSize, outData);
        case kObjectID_MuteControl:
            return GetMuteControlPropertyData(inAddress, inDataSize, outDataSize, outData);
        default:
            return kAudioHardwareUnknownPropertyError;
    }
}

/* ------------------------------------------------------------------------ */
#pragma mark - SetPropertyData

static OSStatus SetVolumeScalar(float scalar)
{
    float clamped = ClampScalar(scalar);
    atomic_store(&gVolumeScalar, clamped);
    StoreFloat(kVolumeStoreKey, clamped);
    NotifyPropertyChanged(kObjectID_Device,
                          kAudioDevicePropertyVolumeScalar,
                          kAudioObjectPropertyScopeOutput);
    NotifyPropertyChanged(kObjectID_Device,
                          kAudioDevicePropertyVolumeDecibels,
                          kAudioObjectPropertyScopeOutput);
    NotifyPropertyChanged(kObjectID_VolumeControl,
                          kAudioLevelControlPropertyScalarValue,
                          kAudioObjectPropertyScopeOutput);
    NotifyPropertyChanged(kObjectID_VolumeControl,
                          kAudioLevelControlPropertyDecibelValue,
                          kAudioObjectPropertyScopeOutput);
    return noErr;
}

static OSStatus SetMute(UInt32 muted)
{
    uint32_t value = muted != 0 ? 1u : 0u;
    atomic_store(&gMuted, value);
    StoreFloat(kMuteStoreKey, value != 0 ? 1.0f : 0.0f);
    NotifyPropertyChanged(kObjectID_Device,
                          kAudioDevicePropertyMute,
                          kAudioObjectPropertyScopeOutput);
    NotifyPropertyChanged(kObjectID_MuteControl,
                          kAudioBooleanControlPropertyValue,
                          kAudioObjectPropertyScopeOutput);
    return noErr;
}

static OSStatus TNTGo_SetPropertyData(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress * inAddress,
    UInt32 inQualifierDataSize,
    const void * inQualifierData,
    UInt32 inDataSize,
    const void * inData)
{
    (void)inDriver; (void)inQualifierDataSize; (void)inQualifierData;
    if (inAddress == NULL || inData == NULL) { return kAudio_ParamError; }
    if (!TNTGo_HasProperty(inDriver, inObjectID, inClientProcessID, inAddress))
    {
        return kAudioHardwareUnknownPropertyError;
    }

    switch (inObjectID)
    {
        case kObjectID_Device:
            switch (inAddress->mSelector)
            {
                case kAudioDevicePropertyVolumeScalar:
                    if (inDataSize != sizeof(Float32)) { return kAudioHardwareBadPropertySizeError; }
                    if (!IsVolumeElementSettable(inAddress->mElement))
                    {
                        return kAudioHardwareUnknownPropertyError;
                    }
                    return SetVolumeScalar(*(const Float32 *)inData);
                case kAudioDevicePropertyVolumeDecibels:
                    if (inDataSize != sizeof(Float32)) { return kAudioHardwareBadPropertySizeError; }
                    return SetVolumeScalar(DecibelsToScalar(*(const Float32 *)inData));
                case kAudioDevicePropertyMute:
                    if (inDataSize != sizeof(UInt32)) { return kAudioHardwareBadPropertySizeError; }
                    return SetMute(*(const UInt32 *)inData);
                /* The system may persist its own layout choices; the device
                   has a single fixed stereo layout, so accept and ignore. */
                case kAudioDevicePropertyPreferredChannelsForStereo:
                case kAudioDevicePropertyPreferredChannelLayout:
                    return noErr;
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_VolumeControl:
            switch (inAddress->mSelector)
            {
                case kAudioLevelControlPropertyScalarValue:
                    if (inDataSize != sizeof(Float32)) { return kAudioHardwareBadPropertySizeError; }
                    return SetVolumeScalar(*(const Float32 *)inData);
                case kAudioLevelControlPropertyDecibelValue:
                    if (inDataSize != sizeof(Float32)) { return kAudioHardwareBadPropertySizeError; }
                    return SetVolumeScalar(DecibelsToScalar(*(const Float32 *)inData));
                default:
                    return kAudioHardwareUnknownPropertyError;
            }

        case kObjectID_MuteControl:
            if (inDataSize != sizeof(UInt32)) { return kAudioHardwareBadPropertySizeError; }
            return SetMute(*(const UInt32 *)inData);

        default:
            return kAudioHardwareUnknownPropertyError;
    }
}

/* ------------------------------------------------------------------------ */
#pragma mark - IO methods

static OSStatus TNTGo_StartIO(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID)
{
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) { return kAudioHardwareBadObjectError; }

    uint32_t previous = atomic_fetch_add(&gRunningClientCount, 1);
    if (previous == 0)
    {
        if (gRing == NULL)
        {
            gRing = tntgo_ring_create();
            if (gRing == NULL)
            {
                /* Roll the client count back: leaving it incremented would make
                   DeviceIsRunning report true forever and the next StartIO
                   would never retry creating the ring. */
                atomic_fetch_sub(&gRunningClientCount, 1);
                return kAudioHardwareUnspecifiedError;
            }
        }
        struct mach_timebase_info timebase;
        mach_timebase_info(&timebase);
        gHostTicksPerSecond = 1.0e9 * (double)timebase.denom / (double)timebase.numer;
        gAnchorHostTime = mach_absolute_time();
        gAnchorSampleTime = 0.0;
        gTimeStampSeed += 1;
        atomic_store(&gRunning, true);
        NotifyPropertyChanged(kObjectID_Device,
                              kAudioDevicePropertyDeviceIsRunning,
                              kAudioObjectPropertyScopeGlobal);
    }
    return noErr;
}

static OSStatus TNTGo_StopIO(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID)
{
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) { return kAudioHardwareBadObjectError; }

    uint32_t previous = atomic_fetch_sub(&gRunningClientCount, 1);
    if (previous <= 1)
    {
        atomic_store(&gRunningClientCount, 0);
        atomic_store(&gRunning, false);
        gAnchorHostTime = 0;
        gAnchorSampleTime = 0.0;
        NotifyPropertyChanged(kObjectID_Device,
                              kAudioDevicePropertyDeviceIsRunning,
                              kAudioObjectPropertyScopeGlobal);
    }
    return noErr;
}

static OSStatus TNTGo_GetZeroTimeStamp(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    Float64 * outSampleTime,
    UInt64 * outHostTime,
    UInt64 * outSeed)
{
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) { return kAudioHardwareBadObjectError; }
    if (outSampleTime == NULL || outHostTime == NULL || outSeed == NULL)
    {
        return kAudio_ParamError;
    }

    if (gAnchorHostTime == 0)
    {
        *outSampleTime = 0.0;
        *outHostTime = 0;
        *outSeed = gTimeStampSeed;
        return noErr;
    }

    UInt64 hostTime = mach_absolute_time();
    double elapsedTicks = (double)(hostTime - gAnchorHostTime);
    double hostTicksPerFrame = gHostTicksPerSecond / kSampleRate;
    double elapsedFrames = elapsedTicks / hostTicksPerFrame;

    /* Report on a period boundary; the host interpolates between zero time
       stamps, and the period it reads back must match what is reported here. */
    Float64 sampleTime = gAnchorSampleTime + elapsedFrames;
    sampleTime -= fmod(sampleTime, (double)kZeroTimeStampPeriod);

    *outSampleTime = sampleTime;
    *outHostTime = gAnchorHostTime
        + (UInt64)(sampleTime * hostTicksPerFrame);
    *outSeed = gTimeStampSeed;
    return noErr;
}

static OSStatus TNTGo_WillDoIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    Boolean * outWillDo,
    Boolean * outWillDoInPlace)
{
    (void)inDriver; (void)inClientID;
    if (inDeviceObjectID != kObjectID_Device) { return kAudioHardwareBadObjectError; }
    if (outWillDo == NULL || outWillDoInPlace == NULL) { return kAudio_ParamError; }

    /* Only the final mixed output stage: the device has no input stream, and
     * its gain is applied in the destination buffer. */
    Boolean willDo = inOperationID == kAudioServerPlugInIOOperationWriteMix;
    *outWillDo = willDo;
    *outWillDoInPlace = true;
    return noErr;
}

static OSStatus TNTGo_BeginIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo * inIOCycleInfo)
{
    (void)inDriver; (void)inClientID; (void)inOperationID;
    (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDeviceObjectID != kObjectID_Device) { return kAudioHardwareBadObjectError; }
    return noErr;
}

static OSStatus TNTGo_DoIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    AudioObjectID inStreamObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo * inIOCycleInfo,
    void * ioMainBuffer,
    void * ioSecondaryBuffer)
{
    (void)inDriver; (void)inClientID; (void)inIOCycleInfo; (void)ioSecondaryBuffer;
    if (inDeviceObjectID != kObjectID_Device) { return kAudioHardwareBadObjectError; }
    if (inStreamObjectID != kObjectID_OutputStream) { return kAudioHardwareBadObjectError; }
    if (inOperationID != kAudioServerPlugInIOOperationWriteMix) { return noErr; }

    TNTGoRing * ring = gRing;
    if (ring == NULL || ioMainBuffer == NULL || inIOBufferFrameSize == 0) { return noErr; }

    uint32_t muted = atomic_load_explicit(&gMuted, memory_order_relaxed);
    float gain = muted != 0
        ? 0.0f
        : atomic_load_explicit(&gVolumeScalar, memory_order_relaxed);

    tntgo_ring_write_frames(ring, (const float *)ioMainBuffer, inIOBufferFrameSize, gain);
    tntgo_ring_note_cycle(ring, muted != 0 ? TNTGO_RING_FLAG_MUTED : 0u);
    return noErr;
}

static OSStatus TNTGo_EndIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo * inIOCycleInfo)
{
    (void)inDriver; (void)inClientID; (void)inOperationID;
    (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    if (inDeviceObjectID != kObjectID_Device) { return kAudioHardwareBadObjectError; }
    return noErr;
}

/* ------------------------------------------------------------------------ */
#pragma mark - Interface table

static AudioServerPlugInDriverInterface gInterface =
{
    NULL, /* _reserved */
    TNTGo_QueryInterface,
    TNTGo_AddRef,
    TNTGo_Release,
    TNTGo_Initialize,
    TNTGo_CreateDevice,
    TNTGo_DestroyDevice,
    TNTGo_AddDeviceClient,
    TNTGo_RemoveDeviceClient,
    TNTGo_PerformDeviceConfigurationChange,
    TNTGo_AbortDeviceConfigurationChange,
    TNTGo_HasProperty,
    TNTGo_IsPropertySettable,
    TNTGo_GetPropertyDataSize,
    TNTGo_GetPropertyData,
    TNTGo_SetPropertyData,
    TNTGo_StartIO,
    TNTGo_StopIO,
    TNTGo_GetZeroTimeStamp,
    TNTGo_WillDoIOOperation,
    TNTGo_BeginIOOperation,
    TNTGo_DoIOOperation,
    TNTGo_EndIOOperation
};

/* ------------------------------------------------------------------------ */
#pragma mark - Factory

/* CFPlugIn factory entry point referenced from Info.plist. */
void * TNTGoSoftwareVolume_Create(
    CFAllocatorRef inAllocator,
    CFUUIDRef inRequestedTypeUUID)
{
    (void)inAllocator;
    if (inRequestedTypeUUID == NULL) { return NULL; }

    static CFUUIDRef factoryUUID = NULL;
    if (factoryUUID == NULL)
    {
        factoryUUID = CFUUIDCreateFromString(NULL, CFSTR(kFactoryUUIDString));
    }
    if (factoryUUID == NULL || !CFEqual(inRequestedTypeUUID, factoryUUID)) { return NULL; }

    if (gLog == NULL)
    {
        gLog = os_log_create("dev.tntgo.mac.softwarevolume", "driver");
        atomic_init(&gDriverRefCount, 0);
        atomic_init(&gRunningClientCount, 0);
        atomic_init(&gRunning, false);
    }
    if (gDriverInterface == NULL) { gDriverInterface = &gInterface; }
    TNTGo_AddRef(NULL);
    return gDriverInterface;
}
