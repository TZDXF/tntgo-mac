#!/usr/bin/env python3
import plistlib
import subprocess

data = subprocess.check_output(["ioreg", "-r", "-c", "IOUserHIDEventService", "-a"])
for service in plistlib.loads(data):
    if service.get("VendorID") != 0x31CE or service.get("ProductID") != 0x5101:
        continue
    if service.get("PrimaryUsagePage") != 0x0D or service.get("PrimaryUsage") != 0x04:
        continue
    keys = [
        "IORegistryEntryID", "IOUserClass", "IOUserServerName", "Product",
        "VendorID", "ProductID", "PrimaryUsagePage", "PrimaryUsage",
        "SupportedHIDEventMask", "DisplayIntegrated", "displayUUID",
        "TNTGoTouchValidation", "IOServiceDEXTEntitlements",
    ]
    for key in keys:
        print(f"{key}={service.get(key, '<absent>')}")
