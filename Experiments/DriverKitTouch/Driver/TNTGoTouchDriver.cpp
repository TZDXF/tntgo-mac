#include <os/log.h>

#include <string.h>

#include <DriverKit/DriverKit.h>
#include <HIDDriverKit/HIDDriverKit.h>

#include "TNTGoTouchDriver.h"

#ifndef TNTGO_DISPLAY_UUID
#error "TNTGO_DISPLAY_UUID must be supplied by the build script"
#endif

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "TNTGoTouch: " fmt, ##__VA_ARGS__)

struct TNTGoTouchDriver_IVars {
    uint64_t eventCount;
    bool touchSessionStarted;
    bool suppressBottomSession;
    bool compositeInput;
    uint64_t filteredPointerReports;
    // Last contact frame actually forwarded to WindowServer. If the device goes
    // away mid-contact, Stop replays this frame with every touch flag cleared so
    // the system sees the lift it would otherwise never receive.
    IOHIDDigitizerTouchData lastForwardedTouch[10];
    uint32_t lastForwardedCount;
    uint64_t lastForwardedTimestamp;
    bool forwardedContactActive;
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
    OSDictionary *providerProperties = nullptr;
    if (provider->CopyProperties(&providerProperties) == kIOReturnSuccess && providerProperties != nullptr) {
        OSNumber *usagePage = OSDynamicCast(OSNumber, providerProperties->getObject("PrimaryUsagePage"));
        OSNumber *usage = OSDynamicCast(OSNumber, providerProperties->getObject("PrimaryUsage"));
        ivars->compositeInput = usagePage != nullptr && usage != nullptr
            && usagePage->unsigned32BitValue() == 1 && usage->unsigned32BitValue() == 6;
    }
    OSSafeReleaseNULL(providerProperties);
    Log("Start provider for TNT go %{public}s", ivars->compositeInput ? "composite input" : "touchscreen");
    kern_return_t result = Start(provider, SUPERDISPATCH);
    if (result != kIOReturnSuccess) {
        Log("Parent Start failed: 0x%08x", result);
        return result;
    }

    if (ivars->compositeInput) {
        result = RegisterService();
        if (result != kIOReturnSuccess) {
            Log("RegisterService for composite input failed: 0x%08x", result);
            Stop(provider);
            return result;
        }
        Log("Composite input pointer reports will be handled by the main app");
        return kIOReturnSuccess;
    }

    // Keep the touch service owned by this driver so Apple does not propagate
    // its digitizer button state to unrelated mice.
    //
    // Associating the service with the TNT go panel through displayUUID is what
    // makes WindowServer deliver real .direct touches to apps. The association
    // also makes AppKit retain help tags at stale pointer locations on macOS
    // 27.2.1. The default filter-only build omits displayUUID from both these
    // properties and the generated IOKit personality; the main app then supplies
    // compatibility touch. TNTGO_DIRECT_TOUCH=1 explicitly opts into the
    // experimental associated mode.
    OSDictionary *properties = OSDictionary::withCapacity(2);
#ifdef TNTGO_HOVER_FILTER_ONLY
    OSString *marker = OSString::withCString("DriverKitTouch hover-safe input filter");
#else
    OSString *uuid = OSString::withCString(TNTGO_DISPLAY_UUID);
    OSString *marker = OSString::withCString("DriverKitTouch direct touch");
#endif
    if (properties == nullptr || marker == nullptr
#ifndef TNTGO_HOVER_FILTER_ONLY
        || uuid == nullptr
#endif
    ) {
        Log("Failed to allocate service properties");
        OSSafeReleaseNULL(properties);
#ifndef TNTGO_HOVER_FILTER_ONLY
        OSSafeReleaseNULL(uuid);
#endif
        OSSafeReleaseNULL(marker);
        Stop(provider);
        return kIOReturnNoMemory;
    }

#ifndef TNTGO_HOVER_FILTER_ONLY
    properties->setObject("displayUUID", uuid);
    // displayUUID makes WindowServer treat the panel as a built-in ink
    // touchscreen, which suppresses hover tracking for real mice while the
    // built-in trackpad keeps working. Mark the panel as an external,
    // non-ink digitizer so mouse hover keeps being dispatched to apps.
    properties->setObject("DisplayIntegrated", kOSBooleanFalse);
    properties->setObject("SupportsInk", kOSBooleanFalse);
#endif
    properties->setObject("TNTGoTouchValidation", marker);
    result = SetProperties(properties);
    properties->release();
#ifndef TNTGO_HOVER_FILTER_ONLY
    uuid->release();
#endif
    marker->release();
    if (result != kIOReturnSuccess) {
        Log("SetProperties for touch service failed: 0x%08x", result);
        Stop(provider);
        return result;
    }

    result = RegisterService();
    if (result != kIOReturnSuccess) {
        Log("RegisterService failed: 0x%08x", result);
        Stop(provider);
        return result;
    }

#ifdef TNTGO_HOVER_FILTER_ONLY
    Log("Registered touch filter without displayUUID");
#else
    Log("Registered direct touch with displayUUID=%{public}s", TNTGO_DISPLAY_UUID);
#endif
    return kIOReturnSuccess;
}

kern_return_t TNTGoTouchDriver::Stop_Impl(IOService *provider)
{
    Log("Stop after %{public}llu digitizer events and %{public}llu filtered pointer reports",
        ivars == nullptr ? 0 : ivars->eventCount,
        ivars == nullptr ? 0 : ivars->filteredPointerReports);

    // Unplugging the display while a finger is still down strands the contact in
    // WindowServer: no further report ever arrives, so the system keeps the touch
    // session open. If that contact was moving a window, the interrupted window
    // drag never finishes either, and from then on every app-initiated window
    // drag is refused while native title-bar drags, clicks and resizing keep
    // working. Pair the session with an explicit all-fingers-up frame before the
    // driver goes away. Contacts are released at their last known position so the
    // interrupted drag is not completed against a bogus origin.
    if (ivars != nullptr && ivars->forwardedContactActive && ivars->lastForwardedCount > 0) {
        IOHIDDigitizerTouchData release[10];
        memcpy(release, ivars->lastForwardedTouch, sizeof(release));
        for (uint32_t index = 0; index < ivars->lastForwardedCount; index++) {
            release[index].touch = 0;
        }
        Log("Release %{public}u forwarded contacts still down at disconnect", ivars->lastForwardedCount);
        dispatchDigitizerTouchEvent(ivars->lastForwardedTimestamp + 1, release, ivars->lastForwardedCount);
        ivars->forwardedContactActive = false;
    }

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

    if (ivars != nullptr) {
        ivars->forwardedContactActive = false;
        ivars->lastForwardedCount = 0;
        if (touchData != nullptr && touchDataCount <= 10) {
            memcpy(ivars->lastForwardedTouch, touchData, touchDataCount * sizeof(IOHIDDigitizerTouchData));
            ivars->lastForwardedCount = touchDataCount;
            ivars->lastForwardedTimestamp = timeStamp;
            for (uint32_t index = 0; index < touchDataCount; index++) {
                if (touchData[index].touch) {
                    ivars->forwardedContactActive = true;
                    break;
                }
            }
        }
    }

    return super::dispatchDigitizerTouchEvent(timeStamp, touchData, touchDataCount);
}

void TNTGoTouchDriver::handleReport(
    uint64_t timestamp,
    uint8_t *report,
    uint32_t reportLength,
    IOHIDReportType type,
    uint32_t reportID)
{
    constexpr uint32_t touchReportID = 43;
    constexpr uint32_t touchReportLength = 54;
    constexpr uint32_t touchpadReportID = 2;
    constexpr uint32_t relativeMouseReportID = 10;
    constexpr double bottomEdgeStart = 0.94;

    // This USB interface combines a keyboard, a digitizer touchpad and a
    // relative mouse. AppleUserHIDEventService can leave its global pointer
    // button state in a drag when this device is connected, which also breaks
    // hover for unrelated mice. The main app consumes both raw reports and
    // posts their input with explicit button transitions. Keep only those two
    // pointer collections away from WindowServer; keyboard reports are untouched.
    if (ivars != nullptr && ivars->compositeInput && type == kIOHIDReportTypeInput
        && (reportID == touchpadReportID || reportID == relativeMouseReportID)) {
        uint64_t count = ivars->filteredPointerReports++;
        if (count < 4 || count % 120 == 0) {
            Log("Filter composite pointer report=%u length=%u", reportID, reportLength);
        }
        return;
    }

    if (ivars != nullptr && type == kIOHIDReportTypeInput
        && reportID == touchReportID && reportLength >= touchReportLength - 1 && report != nullptr) {
        // HIDDriverKit clients may include or omit the leading report ID byte.
        const uint32_t reportOffset = reportLength >= touchReportLength && report[0] == touchReportID ? 1 : 0;
        uint32_t active = 0;
        uint16_t firstY = 0;
        for (uint32_t slot = 0; slot < 10; slot++) {
            const uint32_t offset = reportOffset + slot * 5;
            if ((report[offset] & 0x10) == 0) {
                continue;
            }
            if (active == 0) {
                firstY = static_cast<uint16_t>(
                    static_cast<uint16_t>(report[offset + 3])
                    | (static_cast<uint16_t>(report[offset + 4]) << 8));
            }
            active++;
        }

        if (active == 0) {
            const bool suppressed = ivars->suppressBottomSession;
            ivars->touchSessionStarted = false;
            ivars->suppressBottomSession = false;
            if (suppressed) {
                return;
            }
        } else {
            if (!ivars->touchSessionStarted) {
                ivars->touchSessionStarted = true;
                ivars->suppressBottomSession = active == 1
                    && static_cast<double>(firstY) / 1439.0 >= bottomEdgeStart;
                if (ivars->suppressBottomSession) {
                    Log("Reserve bottom touch session for main-app edge handling");
                }
            }
            if (ivars->suppressBottomSession) {
                // IOHIDInterface::processReport has already updated the elements,
                // but withholding handleReport prevents any digitizer event from
                // reaching WindowServer. The main app receives the same USB report
                // and supplies either a Dock reveal or an unmoved tap.
                return;
            }
        }
    }

    super::handleReport(timestamp, report, reportLength, type, reportID);
}
