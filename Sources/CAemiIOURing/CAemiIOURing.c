//
//  CAemiIOURing.c
//  CAemiIOURing
//
//  See CAemiIOURing.h.
//

#define _GNU_SOURCE

#include "CAemiIOURing.h"

#if defined(__linux__)

#include <errno.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef __NR_io_uring_setup
#define __NR_io_uring_setup 425
#define __NR_io_uring_enter 426
#define __NR_io_uring_register 427
#endif

#ifndef __NR_io_uring_register
#define __NR_io_uring_register 427
#endif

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

struct uring_buf_reg {
    uint64_t ring_addr;
    uint32_t ring_entries;
    uint16_t bgid;
    uint16_t flags;
    uint64_t resv[3];
};

struct uring_restriction {
    uint16_t opcode;
    union {
        uint8_t register_op;
        uint8_t sqe_op;
        uint8_t sqe_flags;
    };
    uint8_t resv;
    uint32_t resv2[3];
};

#define URING_OFF_SQ_RING 0ULL
#define URING_OFF_CQ_RING 0x8000000ULL
#define URING_OFF_SQES 0x10000000ULL
#define URING_FEAT_SINGLE_MMAP 1U
#define URING_FEAT_NODROP 2U
#define URING_SETUP_CQSIZE (1U << 3)
#define URING_SETUP_R_DISABLED (1U << 6)
#define URING_SETUP_SINGLE_ISSUER (1U << 12)
#define URING_SETUP_DEFER_TASKRUN (1U << 13)
#define URING_SQ_CQ_OVERFLOW (1U << 1)
#define URING_ENTER_GETEVENTS 1U

#define URING_REGISTER_ENABLE_RINGS 12U
#define URING_REGISTER_RESTRICTIONS 11U
#define URING_REGISTER_PBUF_RING 22U
#define URING_UNREGISTER_PBUF_RING 23U
#define URING_RESTRICTION_REGISTER_OP 0U
#define URING_RESTRICTION_SQE_OP 1U
#define URING_RESTRICTION_SQE_FLAGS_ALLOWED 2U

_Static_assert(sizeof(struct aemi_uring_sqe) == 64, "io_uring_sqe is 64 bytes");
_Static_assert(sizeof(struct aemi_uring_cqe) == 16, "io_uring_cqe is 16 bytes");
_Static_assert(sizeof(struct aemi_uring_buf) == 16, "io_uring_buf is 16 bytes");
_Static_assert(sizeof(struct uring_params) == 120, "io_uring_params is 120 bytes");
_Static_assert(sizeof(struct uring_buf_reg) == 40, "io_uring_buf_reg is 40 bytes");
_Static_assert(sizeof(struct uring_restriction) == 16, "io_uring_restriction is 16 bytes");

#define LOAD_ACQUIRE(pointer) atomic_load_explicit((_Atomic uint32_t *)(pointer), memory_order_acquire)
#define STORE_RELEASE(pointer, value) atomic_store_explicit((_Atomic uint32_t *)(pointer), (value), memory_order_release)
#define STORE_RELEASE_U16(pointer, value) atomic_store_explicit((_Atomic uint16_t *)(pointer), (value), memory_order_release)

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

static int apply_restrictions_and_enable(int fd) {
    struct uring_restriction rules[10];
    memset(rules, 0, sizeof rules);
    rules[0].opcode = URING_RESTRICTION_SQE_OP;            rules[0].sqe_op = AEMI_URING_OP_NOP;
    rules[1].opcode = URING_RESTRICTION_SQE_OP;            rules[1].sqe_op = AEMI_URING_OP_POLL_ADD;
    rules[2].opcode = URING_RESTRICTION_SQE_OP;            rules[2].sqe_op = AEMI_URING_OP_POLL_REMOVE;
    rules[3].opcode = URING_RESTRICTION_SQE_OP;            rules[3].sqe_op = AEMI_URING_OP_ACCEPT;
    rules[4].opcode = URING_RESTRICTION_SQE_OP;            rules[4].sqe_op = AEMI_URING_OP_ASYNC_CANCEL;
    rules[5].opcode = URING_RESTRICTION_SQE_OP;            rules[5].sqe_op = AEMI_URING_OP_SEND;
    rules[6].opcode = URING_RESTRICTION_SQE_OP;            rules[6].sqe_op = AEMI_URING_OP_RECV;
    rules[7].opcode = URING_RESTRICTION_SQE_FLAGS_ALLOWED; rules[7].sqe_flags = (uint8_t)AEMI_IOSQE_BUFFER_SELECT;
    rules[8].opcode = URING_RESTRICTION_REGISTER_OP;       rules[8].register_op = URING_REGISTER_PBUF_RING;
    rules[9].opcode = URING_RESTRICTION_REGISTER_OP;       rules[9].register_op = URING_UNREGISTER_PBUF_RING;
    long r = syscall(__NR_io_uring_register, fd, URING_REGISTER_RESTRICTIONS, rules, 10U);
    if (r < 0) {
        return -errno;
    }
    r = syscall(__NR_io_uring_register, fd, URING_REGISTER_ENABLE_RINGS, NULL, 0U);
    return r < 0 ? -errno : 0;
}

int aemi_uring_open(aemi_uring *ring, uint32_t entries) {
    return aemi_uring_open_with_options(ring, entries, AEMI_URING_OPT_DEFAULT);
}

int aemi_uring_open_with_options(aemi_uring *ring, uint32_t entries, uint32_t options) {
    memset(ring, 0, sizeof *ring);
    ring->fd = -1;

    uint32_t desired_flags = URING_SETUP_CQSIZE;
    if ((options & AEMI_URING_OPT_DEFER_TASKRUN) != 0) {
        desired_flags |= URING_SETUP_SINGLE_ISSUER | URING_SETUP_DEFER_TASKRUN;
    } else if ((options & AEMI_URING_OPT_SINGLE_ISSUER) != 0) {
        desired_flags |= URING_SETUP_SINGLE_ISSUER;
    }
    if ((options & AEMI_URING_OPT_RESTRICT_OPS) != 0) {
        desired_flags |= URING_SETUP_R_DISABLED;
    }

    struct uring_params params;
    memset(&params, 0, sizeof params);
    params.flags = desired_flags;
    params.cq_entries = entries > (UINT32_MAX / 8U) ? UINT32_MAX : entries * 8U;
    long fd = syscall(__NR_io_uring_setup, entries, &params);
    if (fd < 0 && errno == EINVAL) {
        // Fallback: drop newer 6.0/6.1 flags (DEFER_TASKRUN / SINGLE_ISSUER) while keeping R_DISABLED if asked.
        memset(&params, 0, sizeof params);
        params.flags = URING_SETUP_CQSIZE | ((options & AEMI_URING_OPT_RESTRICT_OPS) != 0 ? URING_SETUP_R_DISABLED : 0U);
        params.cq_entries = entries > (UINT32_MAX / 8U) ? UINT32_MAX : entries * 8U;
        fd = syscall(__NR_io_uring_setup, entries, &params);
    }
    if (fd < 0 && errno == EINVAL && (options & AEMI_URING_OPT_RESTRICT_OPS) == 0) {
        memset(&params, 0, sizeof params);
        fd = syscall(__NR_io_uring_setup, entries, &params);
    }
    if (fd < 0) {
        return -errno;
    }
    ring->fd = (int)fd;
    ring->features = params.features;
    ring->setup_flags = params.flags;
    ring->sq_entries = params.sq_entries;
    ring->cq_entries = params.cq_entries;

    uint64_t sq_size = params.sq_off.array + (uint64_t)params.sq_entries * sizeof(uint32_t);
    uint64_t cq_size = params.cq_off.cqes + (uint64_t)params.cq_entries * sizeof(struct aemi_uring_cqe);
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
    ring->sq_flags = (uint32_t *)(sq_base + params.sq_off.flags);
    ring->sq_mask = *(uint32_t *)(sq_base + params.sq_off.ring_mask);
    ring->sq_array = (uint32_t *)(sq_base + params.sq_off.array);
    ring->cq_head = (uint32_t *)(cq_base + params.cq_off.head);
    ring->cq_tail = (uint32_t *)(cq_base + params.cq_off.tail);
    ring->cq_mask = *(uint32_t *)(cq_base + params.cq_off.ring_mask);
    ring->cqes = (struct aemi_uring_cqe *)(cq_base + params.cq_off.cqes);
    for (uint32_t index = 0; index < params.sq_entries; index++) {
        ring->sq_array[index] = index;
    }
    ring->sq_tail_local = *ring->sq_tail;

    if ((options & AEMI_URING_OPT_RESTRICT_OPS) != 0) {
        int rc = apply_restrictions_and_enable(ring->fd);
        if (rc != 0) {
            aemi_uring_close(ring);
            return rc;
        }
    }
    return 0;
}

void aemi_uring_close(aemi_uring *ring) {
    unmap_all(ring);
    if (ring->fd >= 0) {
        close(ring->fd);
        ring->fd = -1;
    }
}

int aemi_uring_pbuf_register(
    aemi_uring *ring,
    aemi_uring_pbuf_ring *pbuf,
    uint32_t entries,
    uint32_t buf_size,
    uint16_t bgid
) {
    memset(pbuf, 0, sizeof *pbuf);
    if (entries == 0 || entries > 32768U || (entries & (entries - 1U)) != 0 || buf_size == 0) {
        return -EINVAL;
    }
    long page = sysconf(_SC_PAGESIZE);
    size_t page_size = page > 0 ? (size_t)page : 4096U;
    uint64_t ring_bytes = (uint64_t)entries * sizeof(struct aemi_uring_buf);
    if (ring_bytes < page_size) {
        ring_bytes = page_size;
    }
    void *br_mem = mmap(NULL, ring_bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (br_mem == MAP_FAILED) {
        return -errno;
    }
    uint64_t backing_size = (uint64_t)entries * (uint64_t)buf_size;
    void *backing = mmap(NULL, backing_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (backing == MAP_FAILED) {
        int err = errno;
        munmap(br_mem, ring_bytes);
        return -err;
    }
    uint8_t *in_kernel = (uint8_t *)calloc(entries, 1);
    if (in_kernel == NULL) {
        munmap(backing, backing_size);
        munmap(br_mem, ring_bytes);
        return -ENOMEM;
    }

    struct uring_buf_reg reg;
    memset(&reg, 0, sizeof reg);
    reg.ring_addr = (uint64_t)(uintptr_t)br_mem;
    reg.ring_entries = entries;
    reg.bgid = bgid;
    long rc = syscall(__NR_io_uring_register, ring->fd, URING_REGISTER_PBUF_RING, &reg, 1U);
    if (rc < 0) {
        int err = errno;
        free(in_kernel);
        munmap(backing, backing_size);
        munmap(br_mem, ring_bytes);
        return -err;
    }

    pbuf->br = (struct aemi_uring_buf_ring *)br_mem;
    pbuf->backing_memory = backing;
    pbuf->backing_size = backing_size;
    pbuf->ring_bytes = ring_bytes;
    pbuf->entries = entries;
    pbuf->mask = entries - 1U;
    pbuf->buf_size = buf_size;
    pbuf->bgid = bgid;
    pbuf->in_kernel = in_kernel;
    pbuf->tail_local = 0;

    uint8_t *base = (uint8_t *)backing;
    for (uint32_t i = 0; i < entries; i++) {
        struct aemi_uring_buf *slot = &pbuf->br->bufs[i];
        slot->addr = (uint64_t)(uintptr_t)(base + (uint64_t)i * (uint64_t)buf_size);
        slot->len = buf_size;
        slot->bid = (uint16_t)i;
        slot->resv = 0;
        pbuf->in_kernel[i] = 1;
    }
    pbuf->tail_local = (uint16_t)entries;
    STORE_RELEASE_U16(&pbuf->br->tail, pbuf->tail_local);
    return 0;
}

void aemi_uring_pbuf_unregister(aemi_uring *ring, aemi_uring_pbuf_ring *pbuf) {
    if (pbuf->br != NULL) {
        if (ring != NULL && ring->fd >= 0) {
            struct uring_buf_reg reg;
            memset(&reg, 0, sizeof reg);
            reg.bgid = pbuf->bgid;
            (void)syscall(__NR_io_uring_register, ring->fd, URING_UNREGISTER_PBUF_RING, &reg, 1U);
        }
        munmap(pbuf->br, pbuf->ring_bytes);
        pbuf->br = NULL;
    }
    if (pbuf->backing_memory != NULL) {
        munmap(pbuf->backing_memory, pbuf->backing_size);
        pbuf->backing_memory = NULL;
    }
    free(pbuf->in_kernel);
    pbuf->in_kernel = NULL;
}

const uint8_t *aemi_uring_pbuf_data(const aemi_uring_pbuf_ring *pbuf, uint16_t bid) {
    if (pbuf == NULL || pbuf->backing_memory == NULL || (uint32_t)bid >= pbuf->entries) {
        return NULL;
    }
    return (const uint8_t *)pbuf->backing_memory + (uint64_t)bid * (uint64_t)pbuf->buf_size;
}

int aemi_uring_pbuf_take_from_cqe(aemi_uring_pbuf_ring *pbuf, uint16_t bid) {
    if (pbuf == NULL || pbuf->in_kernel == NULL || (uint32_t)bid >= pbuf->entries) {
        return -EINVAL;
    }
    if (pbuf->in_kernel[bid] != 1) {
        return -EINVAL;
    }
    pbuf->in_kernel[bid] = 0;
    return 0;
}

int aemi_uring_pbuf_recycle(aemi_uring_pbuf_ring *pbuf, uint16_t bid) {
    if (pbuf == NULL || pbuf->br == NULL || pbuf->in_kernel == NULL || (uint32_t)bid >= pbuf->entries) {
        return -EINVAL;
    }
    if (pbuf->in_kernel[bid] != 0) {
        return -EINVAL;  // Guard against double-recycle corruption
    }
    struct aemi_uring_buf *slot = &pbuf->br->bufs[pbuf->tail_local & pbuf->mask];
    slot->addr = (uint64_t)(uintptr_t)((uint8_t *)pbuf->backing_memory + (uint64_t)bid * (uint64_t)pbuf->buf_size);
    slot->len = pbuf->buf_size;
    slot->bid = bid;
    slot->resv = 0;
    pbuf->in_kernel[bid] = 1;
    pbuf->tail_local++;
    STORE_RELEASE_U16(&pbuf->br->tail, pbuf->tail_local);
    return 0;
}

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

int aemi_uring_prep_accept(aemi_uring *ring, int listen_fd, int multishot, uint64_t user_data) {
    struct aemi_uring_sqe *sqe = next_slot(ring);
    if (sqe == NULL) {
        return -EBUSY;
    }
    sqe->opcode = AEMI_URING_OP_ACCEPT;
    sqe->fd = listen_fd;
    sqe->ioprio = multishot ? (uint16_t)AEMI_IORING_ACCEPT_MULTISHOT : 0U;
    sqe->op_flags = (uint32_t)(SOCK_NONBLOCK | SOCK_CLOEXEC);
    sqe->user_data = user_data;
    publish(ring);
    return 0;
}

int aemi_uring_prep_recv_pbuf(aemi_uring *ring, int fd, uint16_t bgid, int multishot, uint64_t user_data) {
    struct aemi_uring_sqe *sqe = next_slot(ring);
    if (sqe == NULL) {
        return -EBUSY;
    }
    sqe->opcode = AEMI_URING_OP_RECV;
    sqe->flags = (uint8_t)AEMI_IOSQE_BUFFER_SELECT;
    sqe->ioprio = multishot ? (uint16_t)AEMI_IORING_RECV_MULTISHOT : 0U;
    sqe->fd = fd;
    sqe->buf_index = bgid;
    sqe->user_data = user_data;
    publish(ring);
    return 0;
}

int aemi_uring_prep_send(aemi_uring *ring, int fd, const uint8_t *buf, uint32_t len, uint64_t user_data) {
    struct aemi_uring_sqe *sqe = next_slot(ring);
    if (sqe == NULL) {
        return -EBUSY;
    }
    sqe->opcode = AEMI_URING_OP_SEND;
    sqe->fd = fd;
    sqe->addr = (uint64_t)(uintptr_t)buf;
    sqe->len = len;
    sqe->op_flags = (uint32_t)MSG_NOSIGNAL;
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
    if (ring->sq_flags != NULL && (LOAD_ACQUIRE(ring->sq_flags) & URING_SQ_CQ_OVERFLOW) == 0) {
        return 0;
    }
    ring->stats.cq_overflow_flushes++;
    long result = syscall(__NR_io_uring_enter, ring->fd, 0U, 0U, URING_ENTER_GETEVENTS, NULL, 0);
    return result < 0 ? -errno : 0;
}

int aemi_uring_enter(aemi_uring *ring, uint32_t to_submit, uint32_t min_complete) {
    ring->stats.enter_calls++;
    long result = syscall(__NR_io_uring_enter, ring->fd, to_submit, min_complete, min_complete > 0 ? URING_ENTER_GETEVENTS : 0, NULL, 0);
    if (result > 0) {
        ring->stats.submitted += (uint64_t)result;
    }
    return result < 0 ? -errno : (int)result;
}

uint32_t aemi_uring_cq_ready(const aemi_uring *ring) {
    return LOAD_ACQUIRE(ring->cq_tail) - *ring->cq_head;
}

struct aemi_uring_cqe aemi_uring_cqe_at(const aemi_uring *ring, uint32_t index) {
    return ring->cqes[(*ring->cq_head + index) & ring->cq_mask];
}

void aemi_uring_cq_advance(aemi_uring *ring, uint32_t count) {
    ring->stats.completed += (uint64_t)count;
    STORE_RELEASE(ring->cq_head, *ring->cq_head + count);
}

#else

enum { AEMI_URING_UNAVAILABLE_ON_THIS_PLATFORM = 0 };

#endif
