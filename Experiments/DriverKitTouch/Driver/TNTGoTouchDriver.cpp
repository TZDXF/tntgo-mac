#include <os/log.h>

#include <string.h>

#include <DriverKit/DriverKit.h>
#include <HIDDriverKit/HIDDriverKit.h>

#include "TNTGoTouchDriver.h"
#include "TNTGoTouchDriverUserClient.h"
#include "../../../Sources/TNTGoRingC/include/TNTGoTouchPanelRegions.h"

#ifndef TNTGO_DISPLAY_UUID
#error "TNTGO_DISPLAY_UUID must be supplied by the build script"
#endif

#define Log(fmt, ...) os_log(OS_LOG_DEFAULT, "TNTGoTouch: " fmt, ##__VA_ARGS__)

// Shared ring that carries the composite interface's pointer reports to the
// main app. The app side mirrors these constants in
// Sources/TNTGo/NativePadReportChannel.swift — keep both in lockstep.
constexpr uint32_t kPadRingMagic = 0x52504731;  // '1GPR'
constexpr uint32_t kPadRingHeaderSize = 24;
constexpr uint32_t kPadRingEntries = 2048;      // power of two
constexpr uint32_t kPadRingEntrySize = 32;
constexpr uint32_t kPadRingSizeBytes = kPadRingHeaderSize + kPadRingEntries * kPadRingEntrySize;
constexpr uint32_t kPadReportMaxPayload = 16;

struct PadReportRingHeader {
    uint32_t magic;
    uint32_t entryCapacity;
    uint32_t entrySize;
    volatile uint32_t head;  // producer: entries written, monotonic
    volatile uint32_t tail;  // consumer: entries read, monotonic
    uint32_t reserved0;
};

struct PadReportEntry {
    uint32_t reportID;
    uint32_t length;
    uint64_t timestamp;
    uint8_t data[kPadReportMaxPayload];
};

static_assert(sizeof(PadReportRingHeader) == kPadRingHeaderSize, "ring header layout");
static_assert(sizeof(PadReportEntry) == kPadRingEntrySize, "ring entry layout");

static bool contains(const TNTGoTouchPanelRect &rect, double x, double y)
{
    return x >= rect.minX && x < rect.maxX && y >= rect.minY && y < rect.maxY;
}

static bool hitsTrackpad(const TNTGoTouchPanelRegions &regions, double x, double y)
{
    const auto &ellipse = regions.trackpadHitEllipse;
    if (contains(regions.trackpad, x, y)) {
        return true;
    }
    if (ellipse.maxX <= ellipse.minX || ellipse.maxY <= ellipse.minY) {
        return false;
    }
    const double dx = (2 * x - ellipse.minX - ellipse.maxX) / (ellipse.maxX - ellipse.minX);
    const double dy = (2 * y - ellipse.minY - ellipse.maxY) / (ellipse.maxY - ellipse.minY);
    return dx * dx + dy * dy <= 1;
}

struct TNTGoTouchDriver_IVars {
    uint64_t eventCount;
    bool touchSessionStarted;
    bool suppressBottomSession;
    bool suppressPanelSession;
    bool compositeInput;
    IOLock * panelRegionsLock;
    OSObject * panelRegionsClient;
    TNTGoTouchPanelRegions panelRegions;
    uint64_t filteredPointerReports;
    // Last contact frame actually forwarded to WindowServer. If the device goes
    // away mid-contact, Stop replays this frame with every touch flag cleared so
    // the system sees the lift it would otherwise never receive.
    IOHIDDigitizerTouchData lastForwardedTouch[10];
    uint32_t lastForwardedCount;
    uint64_t lastForwardedTimestamp;
    bool forwardedContactActive;
    // Shared ring for the main app's touchpad input (composite instance only).
    IOBufferMemoryDescriptor * reportRing;
    PadReportRingHeader * reportRingHeader;
    PadReportEntry * reportRingEntries;
    uint32_t reportRingCapacity;
};

struct TNTGoTouchDriverUserClient_IVars {
    TNTGoTouchDriver * driver;
    IOMemoryDescriptor * clientMemory;
};

bool TNTGoTouchDriverUserClient::init()
{
    if (!super::init()) {
        return false;
    }
    ivars = IONewZero(TNTGoTouchDriverUserClient_IVars, 1);
    if (ivars == nullptr) {
        super::free();
        return false;
    }
    return true;
}

void TNTGoTouchDriverUserClient::free()
{
    if (ivars->driver != nullptr) {
        ivars->driver->ClearTouchPanelRegions(this);
    }
    OSSafeReleaseNULL(ivars->clientMemory);
    OSSafeReleaseNULL(ivars->driver);
    IOSafeDeleteNULL(ivars, TNTGoTouchDriverUserClient_IVars, 1);
    super::free();
}

kern_return_t TNTGoTouchDriverUserClient::Start_Impl(IOService * provider)
{
    kern_return_t result = Start(provider, SUPERDISPATCH);
    if (result != kIOReturnSuccess) {
        Log("Pad user client Start failed: 0x%08x", result);
        return result;
    }
    ivars->driver = OSRequiredCast(TNTGoTouchDriver, provider);
    ivars->driver->retain();
    return kIOReturnSuccess;
}

kern_return_t TNTGoTouchDriverUserClient::Stop_Impl(IOService * provider)
{
    if (ivars->driver != nullptr) {
        ivars->driver->ClearTouchPanelRegions(this);
    }
    OSSafeReleaseNULL(ivars->driver);
    return Stop(provider, SUPERDISPATCH);
}

kern_return_t TNTGoTouchDriverUserClient::CopyClientMemoryForType_Impl(
    uint64_t type,
    uint64_t * options,
    IOMemoryDescriptor ** memory)
{
    if (type != 0 || ivars == nullptr || ivars->driver == nullptr) {
        return kIOReturnUnsupported;
    }
    if (ivars->clientMemory == nullptr) {
        kern_return_t result = ivars->driver->CopyPadReportRing(&ivars->clientMemory);
        if (result != kIOReturnSuccess || ivars->clientMemory == nullptr) {
            return result;
        }
    }
    if (options != nullptr) {
        *options = kIOUserClientMemoryReadOnly;
    }
    ivars->clientMemory->retain();
    *memory = ivars->clientMemory;
    return kIOReturnSuccess;
}

kern_return_t TNTGoTouchDriverUserClient::ExternalMethod(
    uint64_t selector,
    IOUserClientMethodArguments *arguments,
    const IOUserClientMethodDispatch *dispatch,
    OSObject *target,
    void *reference)
{
    if (selector != TNTGoSetTouchPanelRegions) {
        return super::ExternalMethod(selector, arguments, dispatch, target, reference);
    }
    if (arguments == nullptr || ivars->driver == nullptr) {
        return kIOReturnBadArgument;
    }
    return ivars->driver->SetTouchPanelRegions(this, arguments->structureInput);
}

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
    ivars->panelRegionsLock = IOLockAlloc();
    if (ivars->panelRegionsLock == nullptr) {
        IOSafeDeleteNULL(ivars, TNTGoTouchDriver_IVars, 1);
        super::free();
        return false;
    }
    return true;
}

void TNTGoTouchDriver::free()
{
    IOLockFree(ivars->panelRegionsLock);
    OSSafeReleaseNULL(ivars->reportRing);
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
        // The app cannot open this interface while this driver holds it, so the
        // filtered pointer reports must reach it through the shared ring below.
        result = IOBufferMemoryDescriptor::Create(
            kIOMemoryDirectionInOut, kPadRingSizeBytes, 0, &ivars->reportRing);
        if (result != kIOReturnSuccess) {
            Log("Pad report ring allocation failed: 0x%08x", result);
        } else {
            IOAddressSegment range = {};
            result = ivars->reportRing->GetAddressRange(&range);
            if (result == kIOReturnSuccess && range.length >= kPadRingSizeBytes) {
                memset(reinterpret_cast<void *>(range.address), 0, kPadRingSizeBytes);
                auto * header = reinterpret_cast<PadReportRingHeader *>(range.address);
                header->magic = kPadRingMagic;
                header->entryCapacity = kPadRingEntries;
                header->entrySize = kPadRingEntrySize;
                header->head = 0;
                header->tail = 0;
                ivars->reportRingHeader = header;
                ivars->reportRingEntries =
                    reinterpret_cast<PadReportEntry *>(range.address + kPadRingHeaderSize);
                ivars->reportRingCapacity = kPadRingEntries;
                Log("Pad report ring ready: %u entries", kPadRingEntries);
            } else {
                Log("Pad report ring address range failed: 0x%08x", result);
                OSSafeReleaseNULL(ivars->reportRing);
                result = kIOReturnError;
            }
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
    // 27.2.1. The optional filter-only build omits displayUUID from both these
    // properties and the generated IOKit personality; the main app then supplies
    // compatibility touch. Normal builds associate the panel for native touch.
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
    if (ivars != nullptr && ivars->reportRing != nullptr) {
        OSSafeReleaseNULL(ivars->reportRing);
        ivars->reportRingHeader = nullptr;
        ivars->reportRingEntries = nullptr;
        ivars->reportRingCapacity = 0;
    }

    if (ivars != nullptr) {
        ReleaseForwardedTouches(ivars->lastForwardedTimestamp + 1);
    }

    return Stop(provider, SUPERDISPATCH);
}

void TNTGoTouchDriver::ReleaseForwardedTouches(uint64_t timestamp)
{
    if (!ivars->forwardedContactActive || ivars->lastForwardedCount == 0) {
        return;
    }
    IOHIDDigitizerTouchData release[10];
    memcpy(release, ivars->lastForwardedTouch, sizeof(release));
    for (uint32_t index = 0; index < ivars->lastForwardedCount; index++) {
        release[index].touch = 0;
    }
    dispatchDigitizerTouchEvent(timestamp, release, ivars->lastForwardedCount);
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
        // The app cannot open this interface while this driver holds it, so the
        // filtered raw reports are its touchpad input: forward them verbatim.
        if (ivars->reportRingHeader != nullptr && report != nullptr && reportLength <= kPadReportMaxPayload) {
            auto * header = ivars->reportRingHeader;
            uint32_t head = __atomic_load_n(&header->head, __ATOMIC_RELAXED);
            uint32_t tail = __atomic_load_n(&header->tail, __ATOMIC_ACQUIRE);
            if (head - tail >= ivars->reportRingCapacity) {
                if (count < 16 || count % 120 == 0) {
                    Log("Pad report ring full, dropped report=%u", reportID);
                }
            } else {
                PadReportEntry * entry = &ivars->reportRingEntries[head % ivars->reportRingCapacity];
                entry->reportID = reportID;
                entry->length = reportLength;
                entry->timestamp = timestamp;
                memcpy(entry->data, report, reportLength);
                __atomic_store_n(&header->head, head + 1, __ATOMIC_RELEASE);
            }
        }
        return;
    }

    if (ivars != nullptr && type == kIOHIDReportTypeInput
        && reportID == touchReportID && reportLength >= touchReportLength - 1 && report != nullptr) {
        // HIDDriverKit clients may include or omit the leading report ID byte.
        const uint32_t reportOffset = reportLength >= touchReportLength && report[0] == touchReportID ? 1 : 0;
        TNTGoTouchPanelRegions regions = {};
        IOLockLock(ivars->panelRegionsLock);
        regions = ivars->panelRegions;
        IOLockUnlock(ivars->panelRegionsLock);

        uint32_t active = 0;
        uint32_t firstY = 0;
        bool trackpadHit = false;
        bool keyboardHit = false;
        for (uint32_t slot = 0; slot < 10; slot++) {
            const uint32_t offset = reportOffset + slot * 5;
            if ((report[offset] & 0x10) == 0 || (report[offset] & 0x0F) == 0) {
                continue;
            }
            const uint32_t rawY = static_cast<uint32_t>(report[offset + 3] | (report[offset + 4] << 8));
            if (active == 0) {
                firstY = rawY;
            }
            active++;

            const uint32_t rawX = static_cast<uint32_t>(report[offset + 1] | (report[offset + 2] << 8));
            const double x = rawX < 2159 ? rawX / 2159.0 : 1;
            const double y = rawY < 1439 ? rawY / 1439.0 : 1;
            double u = x;
            double v = y;
            switch (regions.rotation) {
                case 90: u = y; v = 1 - x; break;
                case 180: u = 1 - x; v = 1 - y; break;
                case 270: u = 1 - y; v = x; break;
            }
            const bool onKeyboard = contains(regions.keyboard, u, v);
            keyboardHit |= onKeyboard;
            trackpadHit |= (!onKeyboard || !regions.keyboardOnTop) && hitsTrackpad(regions, u, v);
        }

        if (active == 0) {
            const bool suppressed = ivars->suppressBottomSession || ivars->suppressPanelSession;
            ivars->touchSessionStarted = false;
            ivars->suppressBottomSession = false;
            ivars->suppressPanelSession = false;
            if (suppressed) {
                return;
            }
        } else {
            // The app applies the same order to its copy of the report. A
            // two-finger chord may take over a direct touch already in flight.
            if (!ivars->suppressPanelSession && ((!ivars->touchSessionStarted && (trackpadHit || keyboardHit))
                || (active > 1 && trackpadHit))) {
                ReleaseForwardedTouches(timestamp);
                ivars->suppressPanelSession = true;
            }
            if (!ivars->touchSessionStarted) {
                ivars->touchSessionStarted = true;
                ivars->suppressBottomSession = active == 1
                    && static_cast<double>(firstY) / 1439.0 >= bottomEdgeStart;
                if (ivars->suppressBottomSession) {
                    Log("Reserve bottom touch session for main-app edge handling");
                }
            }
            if (ivars->suppressBottomSession || ivars->suppressPanelSession) {
                // The app receives the USB report separately. Withholding it here
                // keeps that gesture out of WindowServer's direct-touch stream.
                return;
            }
        }
    }

    super::handleReport(timestamp, report, reportLength, type, reportID);
}

kern_return_t TNTGoTouchDriver::SetTouchPanelRegions(OSObject *client, OSData *regions)
{
    if (ivars->compositeInput) {
        return kIOReturnUnsupported;
    }
    if (regions == nullptr || regions->getLength() != sizeof(TNTGoTouchPanelRegions)) {
        return kIOReturnBadArgument;
    }
    IOLockLock(ivars->panelRegionsLock);
    memcpy(&ivars->panelRegions, regions->getBytesNoCopy(), sizeof(ivars->panelRegions));
    ivars->panelRegionsClient = client;
    IOLockUnlock(ivars->panelRegionsLock);
    return kIOReturnSuccess;
}

void TNTGoTouchDriver::ClearTouchPanelRegions(OSObject *client)
{
    IOLockLock(ivars->panelRegionsLock);
    if (ivars->panelRegionsClient == client) {
        ivars->panelRegions = {};
        ivars->panelRegionsClient = nullptr;
    }
    IOLockUnlock(ivars->panelRegionsLock);
}

kern_return_t TNTGoTouchDriver::CopyPadReportRing(IOMemoryDescriptor ** memory)
{
    if (ivars == nullptr || ivars->reportRing == nullptr || memory == nullptr) {
        return kIOReturnNotReady;
    }
    ivars->reportRing->retain();
    *memory = ivars->reportRing;
    return kIOReturnSuccess;
}

kern_return_t TNTGoTouchDriver::NewUserClient_Impl(uint32_t type, IOUserClient ** userClient)
{
    if (type != 0) {
        return kIOReturnUnsupported;
    }
    if (ivars == nullptr || (ivars->compositeInput && ivars->reportRing == nullptr)) {
        return kIOReturnNotReady;
    }
    TNTGoTouchDriverUserClient * client = OSTypeAlloc(TNTGoTouchDriverUserClient);
    if (client == nullptr) {
        return kIOReturnNoMemory;
    }
    if (!client->init()) {
        client->release();
        return kIOReturnNoMemory;
    }
    *userClient = client;
    return kIOReturnSuccess;
}
