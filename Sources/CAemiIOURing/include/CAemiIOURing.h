//
//  CAemiIOURing.h
//  CAemiIOURing
//
//  A minimal, cancellation-safe io_uring (Linux 5.13+; 6.1+ for SINGLE_ISSUER / DEFER_TASKRUN /
//  PBUF_RING / multishot) over the raw `io_uring_setup` / `io_uring_enter` / `io_uring_register`
//  system calls: no liburing, no libc wrapper, so it builds for glibc and musl (the Swift static
//  Linux SDK) alike. The kernel ABI structs are defined here (stable UAPI).
//
//  Memory & concurrency safety (per 3-pass SOTA study S-27):
//  - Supports `IORING_SETUP_SINGLE_ISSUER | IORING_SETUP_DEFER_TASKRUN` (eliminates kernel
//    task_work IPI preemptions and internal ring locks; kernel enforces single-issuer ownership).
//  - Supports `IORING_REGISTER_PBUF_RING` (ring-owned provided buffer rings with 16-byte
//    `io_uring_buf` entries and C11 release/acquire tail commits): buffers are recycled ONLY on
//    matching CQE delivery, preventing kernel-DMA use-after-free on task cancellation.
//  - Supports `IORING_REGISTER_RESTRICTIONS` opcode allow-listing (hardens against io_uring
//    kernel attack surface when enabled).
//  - Tracks `uringscope`-inspired health counters (SQ full retries, CQ overflow flushes, ENOBUFS,
//    enter calls, total submissions/completions).
//
//  Little-endian only (aarch64, x86_64).
//

#ifndef CAEMIIOURING_H
#define CAEMIIOURING_H

#include <stdint.h>

#if defined(__linux__)

/// One submission queue entry: 64 bytes (UAPI `struct io_uring_sqe`).
struct aemi_uring_sqe {
    uint8_t opcode;
    uint8_t flags;
    uint16_t ioprio;
    int32_t fd;
    uint64_t off;
    uint64_t addr;
    uint32_t len;
    uint32_t op_flags;  ///< `poll32_events`, `cancel_flags`, `msg_flags`, `accept_flags`, ...
    uint64_t user_data;
    uint16_t buf_index;  ///< `buf_group` when `IOSQE_BUFFER_SELECT` is set.
    uint16_t personality;
    int32_t splice_fd_in;
    uint64_t addr3;
    uint64_t pad;
};

/// One completion queue entry: 16 bytes (UAPI `struct io_uring_cqe`).
struct aemi_uring_cqe {
    uint64_t user_data;
    int32_t res;  ///< The operation's result, or `-errno`.
    uint32_t flags;
};

/// One provided-buffer descriptor in a kernel `IORING_REGISTER_PBUF_RING`: 16 bytes (`struct io_uring_buf`).
struct aemi_uring_buf {
    uint64_t addr;
    uint32_t len;
    uint16_t bid;
    uint16_t resv;
};

/// Kernel-shared provided-buffer ring header (page-aligned; `bufs[0]` overlaps `tail` at offset 14).
struct aemi_uring_buf_ring {
    union {
        struct {
            uint64_t resv1;
            uint32_t resv2;
            uint16_t resv3;
            uint16_t tail;
        };
        struct aemi_uring_buf bufs[1];
    };
};

/// Runtime health counters (`uringscope`-inspired observability, zero-cost increments on the loop).
typedef struct aemi_uring_stats {
    uint64_t enter_calls;
    uint64_t submitted;
    uint64_t completed;
    uint64_t sq_full_flushes;
    uint64_t cq_overflow_flushes;
    uint64_t enobufs_events;
} aemi_uring_stats;

/// Ring setup option bits for `aemi_uring_open_with_flags`.
enum {
    AEMI_URING_OPT_DEFAULT = 0,
    AEMI_URING_OPT_SINGLE_ISSUER = 1U << 0,   ///< `IORING_SETUP_SINGLE_ISSUER` (Linux 6.0+)
    AEMI_URING_OPT_DEFER_TASKRUN = 1U << 1,   ///< `IORING_SETUP_DEFER_TASKRUN` (Linux 6.1+, implies SINGLE_ISSUER)
    AEMI_URING_OPT_RESTRICT_OPS = 1U << 2     ///< Start R_DISABLED, apply opcode allow-list, then ENABLE_RINGS
};

/// Opcodes this shim prepares (UAPI `IORING_OP_*`).
enum {
    AEMI_URING_OP_NOP = 0,
    AEMI_URING_OP_POLL_ADD = 6,
    AEMI_URING_OP_POLL_REMOVE = 7,
    AEMI_URING_OP_ACCEPT = 13,
    AEMI_URING_OP_ASYNC_CANCEL = 14,
    AEMI_URING_OP_SEND = 26,
    AEMI_URING_OP_RECV = 27
};

/// SQE / CQE flags (UAPI `IOSQE_*` / `IORING_CQE_F_*` / `IORING_RECVSEND_*`).
enum {
    AEMI_IOSQE_BUFFER_SELECT = 1U << 5,
    AEMI_IORING_RECV_MULTISHOT = 1U << 1,
    AEMI_IORING_ACCEPT_MULTISHOT = 1U << 0,
    AEMI_IORING_CQE_F_BUFFER = 1U << 0,
    AEMI_IORING_CQE_F_MORE = 1U << 1,
    AEMI_IORING_CQE_BUFFER_SHIFT = 16
};

/// A ring-owned provided buffer ring (`IORING_REGISTER_PBUF_RING`).
typedef struct aemi_uring_pbuf_ring {
    struct aemi_uring_buf_ring *br;
    void *backing_memory;
    uint64_t backing_size;
    uint64_t ring_bytes;
    uint32_t entries;      ///< Power of 2 (<= 32768)
    uint32_t mask;
    uint32_t buf_size;
    uint16_t bgid;
    uint16_t tail_local;
    uint8_t *in_kernel;    ///< Per-buffer ownership state: 1 = owned by kernel, 0 = owned by user
} aemi_uring_pbuf_ring;

/// An open ring: descriptor, mappings, setup flags, and telemetry.
typedef struct aemi_uring {
    int fd;
    uint32_t features;      ///< `IORING_FEAT_*` reported by kernel.
    uint32_t setup_flags;   ///< Effective `IORING_SETUP_*` flags accepted by kernel.
    uint32_t sq_entries;
    uint32_t cq_entries;
    uint32_t sq_mask;
    uint32_t cq_mask;
    uint32_t pending;       ///< Entries published but not yet handed to the kernel by `enter`.
    uint32_t sq_tail_local; ///< Producer index owned by this process.
    uint32_t *sq_head;
    uint32_t *sq_tail;
    uint32_t *sq_flags;
    uint32_t *sq_array;
    uint32_t *cq_head;
    uint32_t *cq_tail;
    struct aemi_uring_sqe *sqes;
    struct aemi_uring_cqe *cqes;
    void *ring_map;
    uint64_t ring_map_size;
    void *sqe_map;
    uint64_t sqe_map_size;
    aemi_uring_stats stats;
} aemi_uring;

/// Creates a ring with default readiness flags (`IORING_SETUP_CQSIZE`). Returns 0 or `-errno`.
int aemi_uring_open(aemi_uring *ring, uint32_t entries);

/// Creates a ring with `AEMI_URING_OPT_*` options (gracefully degrades SINGLE_ISSUER/DEFER_TASKRUN
/// on kernels older than 6.0/6.1, and enforces `IORING_REGISTER_RESTRICTIONS` when requested).
int aemi_uring_open_with_options(aemi_uring *ring, uint32_t entries, uint32_t options);

/// Unmaps and closes the ring. Safe on a ring that failed to open.
void aemi_uring_close(aemi_uring *ring);

/// Registers a ring-owned provided buffer ring (`entries` power of 2, each `buf_size` bytes, group `bgid`).
/// All buffers start kernel-owned; returns 0 or `-errno`.
int aemi_uring_pbuf_register(
    aemi_uring *ring,
    aemi_uring_pbuf_ring *pbuf,
    uint32_t entries,
    uint32_t buf_size,
    uint16_t bgid
);

/// Unregisters and frees a provided buffer ring. Safe on zeroed structs.
void aemi_uring_pbuf_unregister(aemi_uring *ring, aemi_uring_pbuf_ring *pbuf);

/// Returns pointer to buffer `bid` (read-only view for user after CQE delivery), or NULL if out of range.
const uint8_t *aemi_uring_pbuf_data(const aemi_uring_pbuf_ring *pbuf, uint16_t bid);

/// Marks `bid` as user-owned upon CQE delivery (returns 0 on valid kernel->user transition, -EINVAL otherwise).
int aemi_uring_pbuf_take_from_cqe(aemi_uring_pbuf_ring *pbuf, uint16_t bid);

/// Recycles user-owned buffer `bid` back to the kernel ring (release-stores tail; rejects double-recycle with -EINVAL).
int aemi_uring_pbuf_recycle(aemi_uring_pbuf_ring *pbuf, uint16_t bid);

/// Prepares `POLL_ADD fd` (one-shot). Returns 0 or `-EBUSY`.
int aemi_uring_prep_poll(aemi_uring *ring, int fd, uint32_t events, uint64_t user_data);

/// Prepares `ASYNC_CANCEL` of `target`. Returns 0 or `-EBUSY`.
int aemi_uring_prep_cancel(aemi_uring *ring, uint64_t target, uint64_t user_data);

/// Prepares `NOP` wakeup. Returns 0 or `-EBUSY`.
int aemi_uring_prep_nop(aemi_uring *ring, uint64_t user_data);

/// Prepares `IORING_OP_ACCEPT` (multishot when `multishot != 0`, `SOCK_NONBLOCK | SOCK_CLOEXEC`). Returns 0 or `-EBUSY`.
int aemi_uring_prep_accept(aemi_uring *ring, int listen_fd, int multishot, uint64_t user_data);

/// Prepares `IORING_OP_RECV` selecting a buffer from provided buffer group `bgid` (multishot when `multishot != 0`).
int aemi_uring_prep_recv_pbuf(aemi_uring *ring, int fd, uint16_t bgid, int multishot, uint64_t user_data);

/// Prepares `IORING_OP_SEND` from caller-pinned memory `buf[0..len)` with `MSG_NOSIGNAL`. Returns 0 or `-EBUSY`.
int aemi_uring_prep_send(aemi_uring *ring, int fd, const uint8_t *buf, uint32_t len, uint64_t user_data);

/// Returns pending count and resets it to 0.
uint32_t aemi_uring_take_pending(aemi_uring *ring);

/// Submits `to_submit` entries and optionally waits for `min_complete` completions.
int aemi_uring_enter(aemi_uring *ring, uint32_t to_submit, uint32_t min_complete);

/// Flushes kernel CQ overflow into the completion queue (only issues syscall if `IORING_SQ_CQ_OVERFLOW` is set or forced).
int aemi_uring_flush_overflow(aemi_uring *ring);

/// Returns number of ready CQEs (load-acquire).
uint32_t aemi_uring_cq_ready(const aemi_uring *ring);

/// Returns the `index`th ready CQE (0 = oldest).
struct aemi_uring_cqe aemi_uring_cqe_at(const aemi_uring *ring, uint32_t index);

/// Releases `count` CQEs back to kernel (store-release).
void aemi_uring_cq_advance(aemi_uring *ring, uint32_t count);

#endif  // __linux__
#endif  // CAEMIIOURING_H
