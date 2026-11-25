#include <os/log.h>

#include <DriverKit/DriverKit.h>
#include <HIDDriverKit/HIDDriverKit.h>

#include "TNTGoTouchDriver.h"

#ifndef TNTGO_DISPLAY_UUID
#error "TNTGO_DISPLAY_UUID must be supplied by the build script"
#endif

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "TNTGoTouch: " fmt, ##__VA_ARGS__)

struct TNTGoTouchDriver_IVars {
    uint64_t eventCount;
};

bool TNTGoTouchDriver::init()
{
    if (!super::init()) {
        return false;
    }

    ivars = IONewZero(TNTGoTouchDriver_IVars, 1);
    if (ivars == nullptr) {
        super::free();
        return false;
    }
    return true;
}

void TNTGoTouchDriver::free()
{
    IOSafeDeleteNULL(ivars, TNTGoTouchDriver_IVars, 1);
    super::free();
}

kern_return_t TNTGoTouchDriver::Start_Impl(IOService *provider)
{
    Log("Start provider for TNT go touchscreen");
    kern_return_t result = Start(provider, SUPERDISPATCH);
    if (result != kIOReturnSuccess) {
        Log("Parent Start failed: 0x%08x", result);
        return result;
    }

    OSDictionary *properties = OSDictionary::withCapacity(2);
    OSString *uuid = OSString::withCString(TNTGO_DISPLAY_UUID);
    OSString *marker = OSString::withCString("DriverKitTouch experiment 1");
    if (properties == nullptr || uuid == nullptr || marker == nullptr) {
        Log("Failed to allocate service properties");
        OSSafeReleaseNULL(properties);
        OSSafeReleaseNULL(uuid);
        OSSafeReleaseNULL(marker);
        Stop(provider);
        return kIOReturnNoMemory;
    }

    properties->setObject("displayUUID", uuid);
    properties->setObject("TNTGoTouchValidation", marker);
    result = SetProperties(properties);
    properties->release();
    uuid->release();
    marker->release();
    if (result != kIOReturnSuccess) {
        Log("SetProperties(displayUUID) failed: 0x%08x", result);
        Stop(provider);
        return result;
    }

    result = RegisterService();
    if (result != kIOReturnSuccess) {
        Log("RegisterService failed: 0x%08x", result);
        Stop(provider);
        return result;
    }

    Log("Registered with displayUUID=%{public}s", TNTGO_DISPLAY_UUID);
    return kIOReturnSuccess;
}

kern_return_t TNTGoTouchDriver::Stop_Impl(IOService *provider)
{
    Log("Stop after %{public}llu digitizer events", ivars == nullptr ? 0 : ivars->eventCount);
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t TNTGoTouchDriver::dispatchDigitizerTouchEvent(
    uint64_t timeStamp,
    IOHIDDigitizerTouchData *touchData,
    uint32_t touchDataCount)
{
    uint64_t count = ivars == nullptr ? 0 : ivars->eventCount++;
    if (count < 8 || count % 120 == 0) {
        uint32_t active = 0;
        uint32_t firstID = 0;
        if (touchData != nullptr) {
            for (uint32_t index = 0; index < touchDataCount; index++) {
                if (touchData[index].touch) {
                    if (active == 0) {
                        firstID = touchData[index].identifier;
                    }
                    active++;
                }
            }
        }
        Log("Digitizer event=%{public}llu contacts=%u active=%u firstID=%u timestamp=%{public}llu",
            count, touchDataCount, active, firstID, timeStamp);
    }

    return super::dispatchDigitizerTouchEvent(timeStamp, touchData, touchDataCount);
}
