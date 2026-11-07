// SPDX-License-Identifier: GPL-3.0-or-later
// Spike'a özel küçük atomik sarmalayıcılar (C11). Gerçek zamanlı ses iş parçacığında güvenli.
#ifndef SPIKE_ATOMICS_H
#define SPIKE_ATOMICS_H
#include <stdatomic.h>
#include <stdint.h>

typedef struct { _Atomic(uint64_t) value; } spike_atomic_u64;

static inline void spike_u64_init(spike_atomic_u64 *a, uint64_t v) { atomic_init(&a->value, v); }
static inline uint64_t spike_u64_load(spike_atomic_u64 *a) { return atomic_load_explicit(&a->value, memory_order_acquire); }
static inline void spike_u64_store(spike_atomic_u64 *a, uint64_t v) { atomic_store_explicit(&a->value, v, memory_order_release); }
static inline uint64_t spike_u64_add(spike_atomic_u64 *a, uint64_t d) { return atomic_fetch_add_explicit(&a->value, d, memory_order_acq_rel); }
#endif
