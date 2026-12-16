//
//  CAemiIOURing.h
//  CAemiIOURing
//
//  A minimal io_uring (Linux 5.13+; 6.x recommended) over the raw `io_uring_setup`/`io_uring_enter` system calls: no liburing, no
//  libc wrapper, so it builds for glibc and musl (the Swift static Linux SDK) alike. The kernel ABI structs are defined here
//  (stable UAPI; musl has no <linux/io_uring.h>, and old glibc distributions have an outdated one).
//
//  Threading: nothing here locks. The caller serializes `prep`, `take_pending` and `cq_*` calls (one mutex); `enter` makes only the
//  system call and may run without it, so a thread can block in `enter` while others prepare entries.
//
//  Little-endian only (aarch64, x86_64): `poll_events` is stored without the big-endian byte swap the kernel expects there.
//
//  Standards: io_uring_setup(2), io_uring_enter(2), io_uring_register(2); the C11 atomics the kernel's ring protocol needs
//  (store-release on the producer index, load-acquire on the consumer index).
//

#ifndef CAEMIIOURING_H
#define CAEMIIOURING_H

#include <stdint.h>

#if defined(__linux__)

/// One submission queue entry: 64 bytes (UAPI `struct io_uring_sqe`), the fields this shim uses named, the rest zero.
struct aemi_uring_sqe {
    uint8_t opcode;
    uint8_t flags;
    uint16_t ioprio;
    int32_t fd;
    uint64_t off;
    uint64_t addr;
    uint32_t len;
    uint32_t op_flags;  ///< `poll32_events` for POLL_ADD, `cancel_flags` for ASYNC_CANCEL, `timeout_flags`, ...
    uint64_t user_data;
    uint16_t buf_index;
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

/// An open ring: the descriptor, the three mappings and pointers into them.
typedef struct aemi_uring {
    int fd;
    uint32_t features;      ///< `IORING_FEAT_*` the kernel reported at setup.
    uint32_t sq_entries;
    uint32_t cq_entries;
    uint32_t sq_mask;
    uint32_t cq_mask;
    uint32_t pending;       ///< Entries published but not yet handed to the kernel by `enter`.
    uint32_t sq_tail_local; ///< The producer index this process owns.
    uint32_t *sq_head;
    uint32_t *sq_tail;
    uint32_t *sq_array;
    uint32_t *cq_head;
    uint32_t *cq_tail;
    struct aemi_uring_sqe *sqes;
    struct aemi_uring_cqe *cqes;
    void *ring_map;
    uint64_t ring_map_size;
    void *sqe_map;
    uint64_t sqe_map_size;
} aemi_uring;

/// Opcodes this shim prepares (UAPI `IORING_OP_*`).
enum {
    AEMI_URING_OP_NOP = 0,
    AEMI_URING_OP_POLL_ADD = 6,
    AEMI_URING_OP_POLL_REMOVE = 7,
    AEMI_URING_OP_ASYNC_CANCEL = 14
};

/// Creates a ring of `entries` submission slots (rounded up to a power of two by the kernel). Returns 0, or `-errno`
/// (`-ENOSYS` without io_uring, `-EPERM` when a sandbox or `kernel.io_uring_disabled` forbids it).
int aemi_uring_open(aemi_uring *ring, uint32_t entries);

/// Unmaps and closes the ring. Safe on a ring that failed to open.
void aemi_uring_close(aemi_uring *ring);

/// Prepares and publishes `POLL_ADD fd` for the `poll(2)` event mask `events` (one-shot). Returns 0, or `-EBUSY` when the submission
/// queue is full: call `take_pending` + `enter` to make room, then retry.
int aemi_uring_prep_poll(aemi_uring *ring, int fd, uint32_t events, uint64_t user_data);

/// Prepares and publishes a cancel of the in-flight request whose `user_data` is `target`. Returns 0 or `-EBUSY` (queue full).
int aemi_uring_prep_cancel(aemi_uring *ring, uint64_t target, uint64_t user_data);

/// Prepares and publishes a no-op that completes at once with `res` 0 (a wakeup that needs no file descriptor).
int aemi_uring_prep_nop(aemi_uring *ring, uint64_t user_data);

/// Returns how many published entries have not been submitted, and resets the count. The caller passes it to `enter`.
uint32_t aemi_uring_take_pending(aemi_uring *ring);

/// Submits `to_submit` entries and, when `min_complete` > 0, waits until that many completions are ready. Returns the count the
/// kernel consumed, or `-errno` (`-EINTR` is retried by the caller). Makes only the system call; needs no lock.
int aemi_uring_enter(aemi_uring *ring, uint32_t to_submit, uint32_t min_complete);

/// Asks the kernel to move completions it is holding because the completion queue was full into the queue (an `io_uring_enter` with
/// no submissions and no wait). Returns 0 or `-errno`. A reaping loop calls it after emptying the queue.
int aemi_uring_flush_overflow(aemi_uring *ring);

/// How many completions are ready (load-acquire of the producer index).
uint32_t aemi_uring_cq_ready(const aemi_uring *ring);

/// The `index`th ready completion (0 = oldest).
struct aemi_uring_cqe aemi_uring_cqe_at(const aemi_uring *ring, uint32_t index);

/// Releases the oldest `count` completions back to the kernel (store-release of the consumer index).
void aemi_uring_cq_advance(aemi_uring *ring, uint32_t count);

#endif  // __linux__
#endif  // CAEMIIOURING_H
