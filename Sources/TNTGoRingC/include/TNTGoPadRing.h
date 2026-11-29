/*
 * TNTGoPadRing.h
 *
 * Atomic accessors for the pad report ring shared with the TNT go touch dext
 * (dev.tntgo.mac.touchdriver). The dext produces composite-interface pointer
 * reports (touchpad report 2, relative mouse report 10); the main app drains
 * them through NativePadReportChannel. The ring layout is defined in
 * Experiments/DriverKitTouch/Driver/TNTGoTouchDriver.cpp — keep both in
 * lockstep. Swift cannot express the acquire/release orderings these cross-
 * task hand-offs need, so they live in C.
 *
 * Copyright (c) 2026 TZDXF. Own implementation, no third-party code.
 */
#ifndef TNTGO_PAD_RING_H
#define TNTGO_PAD_RING_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Header offsets inside the mapped ring (PadReportRingHeader).
#define TNTGO_PAD_RING_HEAD_OFFSET 12
#define TNTGO_PAD_RING_TAIL_OFFSET 16

uint32_t TNTGoPadRingLoadHead(const void *base);
uint32_t TNTGoPadRingLoadTail(const void *base);
void TNTGoPadRingStoreTail(void *base, uint32_t value);

#ifdef __cplusplus
}
#endif

#endif /* TNTGO_PAD_RING_H */
