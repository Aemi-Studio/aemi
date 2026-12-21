//
//  aemi_tsan.c
//  CAemiCPU
//
//  Linux ThreadSanitizer mutex annotations for `AemiKernel.Lock`.
//
//  On Linux, Swift's `Synchronization.Mutex` lives inside precompiled, uninstrumented `libswiftSynchronization.so` and
//  blocks via raw `futex(2)` syscalls, so `libtsan` observes no happens-before edge across `withLock`. Forwarding
//  `pre_lock`, `post_lock`, `pre_unlock`, and `post_unlock` to Clang's `<sanitizer/tsan_interface.h>` keyed on the
//  underlying `Mutex` storage address restores full happens-before tracking and lock-order deadlock detection under
//  `--sanitize=thread` on Linux with zero extra bytes in `Lock` and zero overhead outside Linux TSan.
//

#include "CAemiCPU.h"

#if AEMI_LINUX_TSAN_ENABLED
#include <sanitizer/tsan_interface.h>
#endif

void aemi_tsan_mutex_pre_lock(uintptr_t addr) {
#if AEMI_LINUX_TSAN_ENABLED
    __tsan_mutex_pre_lock((void *)addr, 0U);
#else
    (void)addr;
#endif
}

void aemi_tsan_mutex_post_lock(uintptr_t addr) {
#if AEMI_LINUX_TSAN_ENABLED
    __tsan_mutex_post_lock((void *)addr, 0U, 0);
#else
    (void)addr;
#endif
}

void aemi_tsan_mutex_pre_try_lock(uintptr_t addr) {
#if AEMI_LINUX_TSAN_ENABLED
    __tsan_mutex_pre_lock((void *)addr, __tsan_mutex_try_lock);
#else
    (void)addr;
#endif
}

void aemi_tsan_mutex_post_try_lock(uintptr_t addr, int acquired) {
#if AEMI_LINUX_TSAN_ENABLED
    unsigned flags = __tsan_mutex_try_lock;
    if (!acquired) {
        flags |= __tsan_mutex_try_lock_failed;
    }
    __tsan_mutex_post_lock((void *)addr, flags, 0);
#else
    (void)addr;
    (void)acquired;
#endif
}

void aemi_tsan_mutex_pre_unlock(uintptr_t addr) {
#if AEMI_LINUX_TSAN_ENABLED
    (void)__tsan_mutex_pre_unlock((void *)addr, 0U);
#else
    (void)addr;
#endif
}

void aemi_tsan_mutex_post_unlock(uintptr_t addr) {
#if AEMI_LINUX_TSAN_ENABLED
    __tsan_mutex_post_unlock((void *)addr, 0U);
#else
    (void)addr;
#endif
}
