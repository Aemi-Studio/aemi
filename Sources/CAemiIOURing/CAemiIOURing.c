//
//  CAemiIOURing.c
//  CAemiIOURing
//
//  See CAemiIOURing.h.
//

// `syscall(2)` and `MAP_POPULATE` are declared only with a feature-test macro under strict `-std=c11`.
#define _GNU_SOURCE

#include "CAemiIOURing.h"

#if defined(__linux__)

#include <errno.h>
#include <stdatomic.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef __NR_io_uring_setup
#define __NR_io_uring_setup 425
#define __NR_io_uring_enter 426
#endif

/// UAPI `struct io_uring_params` and its offset blocks (the layout is fixed ABI; see the header comment).
struct uring_sq_offsets {
    uint32_t head, tail, ring_mask, ring_entries, flags, dropped, array, resv1;
    uint64_t user_addr;
};
struct uring_cq_offsets {
    uint32_t head, tail, ring_mask, ring_entries, overflow, cqes, flags, resv1;
    uint64_t user_addr;
};
struct uring_params {
    uint32_t sq_entries, cq_entries, flags, sq_thread_cpu, sq_thread_idle, features, wq_fd, resv[3];
    struct uring_sq_offsets sq_off;
    struct uring_cq_offsets cq_off;
};

#define URING_OFF_SQ_RING 0ULL
#define URING_OFF_CQ_RING 0x8000000ULL
#define URING_OFF_SQES 0x10000000ULL
#define URING_FEAT_SINGLE_MMAP 1U
#define URING_FEAT_NODROP 2U
#define URING_SETUP_CQSIZE 8U
#define URING_ENTER_GETEVENTS 1U

_Static_assert(sizeof(struct aemi_uring_sqe) == 64, "io_uring_sqe is 64 bytes");
_Static_assert(sizeof(struct aemi_uring_cqe) == 16, "io_uring_cqe is 16 bytes");
_Static_assert(sizeof(struct uring_params) == 120, "io_uring_params is 120 bytes");

#define LOAD_ACQUIRE(pointer) atomic_load_explicit((_Atomic uint32_t *)(pointer), memory_order_acquire)
#define STORE_RELEASE(pointer, value) atomic_store_explicit((_Atomic uint32_t *)(pointer), (value), memory_order_release)

static void unmap_all(aemi_uring *ring) {
    if (ring->sqe_map != NULL && ring->sqe_map != MAP_FAILED) {
        munmap(ring->sqe_map, ring->sqe_map_size);
    }
    if (ring->ring_map != NULL && ring->ring_map != MAP_FAILED) {
        munmap(ring->ring_map, ring->ring_map_size);
    }
    ring->sqe_map = NULL;
    ring->ring_map = NULL;
}

int aemi_uring_open(aemi_uring *ring, uint32_t entries) {
    memset(ring, 0, sizeof *ring);
    ring->fd = -1;
    struct uring_params params;
    memset(&params, 0, sizeof params);
    // A completion queue 8x the submission queue (IORING_SETUP_CQSIZE, io_uring_setup(2)): a poll that re-arms itself can complete many
    // times between two reaps, and the kernel holds what does not fit (IORING_FEAT_NODROP) only until the next enter.
    params.flags = URING_SETUP_CQSIZE;
    params.cq_entries = entries > (UINT32_MAX / 8U) ? UINT32_MAX : entries * 8U;
    long fd = syscall(__NR_io_uring_setup, entries, &params);
    if (fd < 0 && errno == EINVAL) {  // a kernel that rejects the flag or the size: take its default sizing
        memset(&params, 0, sizeof params);
        fd = syscall(__NR_io_uring_setup, entries, &params);
    }
    if (fd < 0) {
        return -errno;
    }
    ring->fd = (int)fd;
    ring->features = params.features;
    ring->sq_entries = params.sq_entries;
    ring->cq_entries = params.cq_entries;

    uint64_t sq_size = params.sq_off.array + (uint64_t)params.sq_entries * sizeof(uint32_t);
    uint64_t cq_size = params.cq_off.cqes + (uint64_t)params.cq_entries * sizeof(struct aemi_uring_cqe);
    // Kernels before 5.4 map the completion ring separately and before 5.5 can drop completions; this shim targets 5.13+ and refuses
    // rather than half-supporting them.
    if ((params.features & URING_FEAT_SINGLE_MMAP) == 0 || (params.features & URING_FEAT_NODROP) == 0) {
        aemi_uring_close(ring);
        return -ENOSYS;
    }
    if (cq_size > sq_size) {
        sq_size = cq_size;
    }
    ring->ring_map_size = sq_size;
    ring->ring_map = mmap(NULL, sq_size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_POPULATE, ring->fd, (off_t)URING_OFF_SQ_RING);
    if (ring->ring_map == MAP_FAILED) {
        int error = errno;
        ring->ring_map = NULL;
        aemi_uring_close(ring);
        return -error;
    }
    uint8_t *sq_base = (uint8_t *)ring->ring_map;
    uint8_t *cq_base = sq_base;
    ring->sqe_map_size = (uint64_t)params.sq_entries * sizeof(struct aemi_uring_sqe);
    ring->sqe_map = mmap(NULL, ring->sqe_map_size, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_POPULATE, ring->fd, (off_t)URING_OFF_SQES);
    if (ring->sqe_map == MAP_FAILED) {
        int error = errno;
        ring->sqe_map = NULL;
        aemi_uring_close(ring);
        return -error;
    }
    ring->sqes = (struct aemi_uring_sqe *)ring->sqe_map;
    ring->sq_head = (uint32_t *)(sq_base + params.sq_off.head);
    ring->sq_tail = (uint32_t *)(sq_base + params.sq_off.tail);
    ring->sq_mask = *(uint32_t *)(sq_base + params.sq_off.ring_mask);
    ring->sq_array = (uint32_t *)(sq_base + params.sq_off.array);
    ring->cq_head = (uint32_t *)(cq_base + params.cq_off.head);
    ring->cq_tail = (uint32_t *)(cq_base + params.cq_off.tail);
    ring->cq_mask = *(uint32_t *)(cq_base + params.cq_off.ring_mask);
    ring->cqes = (struct aemi_uring_cqe *)(cq_base + params.cq_off.cqes);
    for (uint32_t index = 0; index < params.sq_entries; index++) {
        ring->sq_array[index] = index;  // identity indirection: slot i is always sqes[i]
    }
    ring->sq_tail_local = *ring->sq_tail;
    return 0;
}

void aemi_uring_close(aemi_uring *ring) {
    unmap_all(ring);
    if (ring->fd >= 0) {
        close(ring->fd);
        ring->fd = -1;
    }
}

/// The next free slot, zeroed, or NULL when the queue is full.
static struct aemi_uring_sqe *next_slot(aemi_uring *ring) {
    uint32_t head = LOAD_ACQUIRE(ring->sq_head);
    if (ring->sq_tail_local - head >= ring->sq_entries) {
        return NULL;
    }
    struct aemi_uring_sqe *sqe = &ring->sqes[ring->sq_tail_local & ring->sq_mask];
    memset(sqe, 0, sizeof *sqe);
    return sqe;
}

static void publish(aemi_uring *ring) {
    ring->sq_tail_local++;
    STORE_RELEASE(ring->sq_tail, ring->sq_tail_local);
    ring->pending++;
}

int aemi_uring_prep_poll(aemi_uring *ring, int fd, uint32_t events, uint64_t user_data) {
    struct aemi_uring_sqe *sqe = next_slot(ring);
    if (sqe == NULL) {
        return -EBUSY;
    }
    sqe->opcode = AEMI_URING_OP_POLL_ADD;
    sqe->fd = fd;
    sqe->op_flags = events;
    sqe->user_data = user_data;
    publish(ring);
    return 0;
}

int aemi_uring_prep_cancel(aemi_uring *ring, uint64_t target, uint64_t user_data) {
    struct aemi_uring_sqe *sqe = next_slot(ring);
    if (sqe == NULL) {
        return -EBUSY;
    }
    sqe->opcode = AEMI_URING_OP_ASYNC_CANCEL;
    sqe->fd = -1;
    sqe->addr = target;
    sqe->user_data = user_data;
    publish(ring);
    return 0;
}

int aemi_uring_prep_nop(aemi_uring *ring, uint64_t user_data) {
    struct aemi_uring_sqe *sqe = next_slot(ring);
    if (sqe == NULL) {
        return -EBUSY;
    }
    sqe->opcode = AEMI_URING_OP_NOP;
    sqe->fd = -1;
    sqe->user_data = user_data;
    publish(ring);
    return 0;
}

uint32_t aemi_uring_take_pending(aemi_uring *ring) {
    uint32_t count = ring->pending;
    ring->pending = 0;
    return count;
}

int aemi_uring_flush_overflow(aemi_uring *ring) {
    long result = syscall(__NR_io_uring_enter, ring->fd, 0U, 0U, URING_ENTER_GETEVENTS, NULL, 0);
    return result < 0 ? -errno : 0;
}

int aemi_uring_enter(aemi_uring *ring, uint32_t to_submit, uint32_t min_complete) {
    long result = syscall(__NR_io_uring_enter, ring->fd, to_submit, min_complete, min_complete > 0 ? URING_ENTER_GETEVENTS : 0, NULL, 0);
    return result < 0 ? -errno : (int)result;
}

uint32_t aemi_uring_cq_ready(const aemi_uring *ring) {
    return LOAD_ACQUIRE(ring->cq_tail) - *ring->cq_head;
}

struct aemi_uring_cqe aemi_uring_cqe_at(const aemi_uring *ring, uint32_t index) {
    return ring->cqes[(*ring->cq_head + index) & ring->cq_mask];
}

void aemi_uring_cq_advance(aemi_uring *ring, uint32_t count) {
    STORE_RELEASE(ring->cq_head, *ring->cq_head + count);
}

#else

// Not Linux: the ring is Linux-only. This keeps the translation unit non-empty under strict C settings.
enum { AEMI_URING_UNAVAILABLE_ON_THIS_PLATFORM = 0 };

#endif
