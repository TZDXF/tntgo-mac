/*
 * TNTGoPadRing.c
 *
 * Acquire/release accessors for the pad report ring shared with the TNT go
 * touch dext. See TNTGoPadRing.h and the dext's PadReportRingHeader.
 *
 * Copyright (c) 2026 TZDXF. Own implementation, no third-party code.
 */
#include "TNTGoPadRing.h"

uint32_t TNTGoPadRingLoadHead(const void *base)
{
    return __atomic_load_n(
        (const uint32_t *)((const uint8_t *)base + TNTGO_PAD_RING_HEAD_OFFSET),
        __ATOMIC_ACQUIRE);
}

uint32_t TNTGoPadRingLoadTail(const void *base)
{
    return __atomic_load_n(
        (const uint32_t *)((const uint8_t *)base + TNTGO_PAD_RING_TAIL_OFFSET),
        __ATOMIC_RELAXED);
}

void TNTGoPadRingStoreTail(void *base, uint32_t value)
{
    // Release: the entries read before this store become visible to the dext
    // in the same order the consumer finished reading them.
    __atomic_store_n(
        (uint32_t *)((uint8_t *)base + TNTGO_PAD_RING_TAIL_OFFSET),
        value,
        __ATOMIC_RELEASE);
}
