#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

typedef void *(*AllocFunction)(void);
typedef kern_return_t (*StartFunction)(void *, const CFDictionaryRef, uint32_t);
typedef kern_return_t (*StopFunction)(void *);
typedef kern_return_t (*SendVDMFunction)(void *, uint64_t, uint32_t, const void *, uint64_t, uint32_t);
typedef kern_return_t (*ReceiveVDMFunction)(
    void *, uint64_t, void *, uint64_t, uint32_t, uint32_t *, uint8_t *, uint64_t *
);

static const char *libraryPath =
    "/System/Library/Extensions/AppleHPM.kext/Contents/PlugIns/"
    "AppleHPMLib.plugin/Contents/MacOS/AppleHPMLib";

static void receive_response(ReceiveVDMFunction receive, void *interface, uint32_t rid) {
    uint8_t response[64] = {0};
    uint64_t actualLength = 0;
    uint32_t sop = 0;
    uint8_t responseType = 0;
    usleep(300000);
    kern_return_t result = receive(
        interface, rid, response, sizeof(response), 0, &sop, &responseType, &actualLength
    );
    printf("AppleHPMLib receiveVDM: 0x%08x length=%llu SOP=%u type=%u\n",
           result, (unsigned long long)actualLength, sop, responseType);
    if (result == KERN_SUCCESS && actualLength <= sizeof(response)) {
        printf("response:");
        for (uint64_t index = 0; index < actualLength; index++) {
            printf(" %02x", response[index]);
        }
        printf("\n");
    }
}

int main(int argc, char **argv) {
    io_iterator_t iterator = IO_OBJECT_NULL;
    io_service_t service = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("AppleHPMARMSPMI"), &iterator
        ) != KERN_SUCCESS) {
        return 1;
    }
    while (true) {
        io_service_t candidate = IOIteratorNext(iterator);
        if (candidate == IO_OBJECT_NULL) { break; }
        CFTypeRef value = IORegistryEntryCreateCFProperty(
            candidate, CFSTR("RID"), kCFAllocatorDefault, 0
        );
        int rid = -1;
        if (value != NULL) {
            if (CFGetTypeID(value) == CFNumberGetTypeID()) {
                CFNumberGetValue(value, kCFNumberIntType, &rid);
            }
            CFRelease(value);
        }
        if (rid == 1) {
            service = candidate;
            break;
        }
        IOObjectRelease(candidate);
    }
    IOObjectRelease(iterator);
    if (service == IO_OBJECT_NULL) {
        fprintf(stderr, "HPM RID 1 not found\n");
        return 1;
    }

    void *library = dlopen(libraryPath, RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        fprintf(stderr, "dlopen: %s\n", dlerror());
        IOObjectRelease(service);
        return 1;
    }
    AllocFunction alloc = (AllocFunction)dlsym(library, "_ZN15AppleHPMLibPriv5allocEv");
    StartFunction start = (StartFunction)dlsym(
        library, "_ZN15AppleHPMLibPriv11startStaticEPvPK14__CFDictionaryj"
    );
    StopFunction stop = (StopFunction)dlsym(library, "_ZN15AppleHPMLibPriv10stopStaticEPv");
    SendVDMFunction send = (SendVDMFunction)dlsym(
        library, "_ZN15AppleHPMLibPriv7sendVDMEPvy15AppleHPMSOPTypeyyj"
    );
    ReceiveVDMFunction receive = (ReceiveVDMFunction)dlsym(
        library, "_ZN15AppleHPMLibPriv10receiveVDMEPvyyyjP15AppleHPMSOPTypePhPy"
    );
    if (alloc == NULL || start == NULL || stop == NULL || send == NULL || receive == NULL) {
        fprintf(stderr, "missing symbols: alloc=%p start=%p stop=%p send=%p; error=%s\n",
                alloc, start, stop, send, dlerror());
        dlclose(library);
        IOObjectRelease(service);
        return 1;
    }

    void *interface = alloc();
    kern_return_t result = start(interface, NULL, service);
    printf("AppleHPMLib start: 0x%08x\n", result);
    if (result == KERN_SUCCESS) {
        void *priv = *(void **)((uint8_t *)interface + 8);
        uint32_t rid = *(uint32_t *)((uint8_t *)priv + 0x4c);
        printf("AppleHPMLib RID: %u\n", rid);

        const char *command = argc > 1 ? argv[1] : "discover";
        if (strcmp(command, "cycle") == 0) {
            // DP mode 1: leave and re-enter the active DisplayPort Alt Mode.
            uint32_t exitHeader = 0xff018804;
            uint32_t enterHeader = 0xff018803;
            result = send(interface, rid, 0, &exitHeader, sizeof(exitHeader), 0);
            printf("AppleHPMLib sendVDM(Exit Mode): 0x%08x\n", result);
            if (result == KERN_SUCCESS) {
                receive_response(receive, interface, rid);
                sleep(2);
                result = send(interface, rid, 0, &enterHeader, sizeof(enterHeader), 0);
                printf("AppleHPMLib sendVDM(Enter Mode): 0x%08x\n", result);
                if (result == KERN_SUCCESS) { receive_response(receive, interface, rid); }
            }
        } else {
            uint32_t header;
            if (strcmp(command, "discover") == 0) {
                header = 0xff018002; // DP SVID, Discover Modes.
            } else if (strcmp(command, "exit") == 0) {
                header = 0xff018804; // DP mode 1, Exit Mode.
            } else if (strcmp(command, "enter") == 0) {
                header = 0xff018803; // DP mode 1, Enter Mode.
            } else {
                fprintf(stderr, "Usage: apple-hpm-vdm [discover|exit|enter|cycle]\n");
                stop(interface);
                dlclose(library);
                IOObjectRelease(service);
                return 64;
            }
            result = send(interface, rid, 0, &header, sizeof(header), 0);
            printf("AppleHPMLib sendVDM(%s): 0x%08x\n", command, result);
            if (result == KERN_SUCCESS) { receive_response(receive, interface, rid); }
        }
        kern_return_t stopResult = stop(interface);
        printf("AppleHPMLib stop: 0x%08x\n", stopResult);
    }

    dlclose(library);
    IOObjectRelease(service);
    return result == KERN_SUCCESS ? 0 : 1;
}
