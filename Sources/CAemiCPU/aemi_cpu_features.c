//
//  aemi_cpu_features.c
//  CAemiCPU
//
//  The feature set, resolved once with `pthread_once`. Moved from CAemiKernels' `aemi_cpu.c` and widened from a tier to
//  a set; no `ifunc` or `target_clones` (ELF only; Mach-O has neither).
//

#include "CAemiCPU.h"

#include <pthread.h>
#include <stddef.h>

#if defined(__APPLE__)
#include <sys/sysctl.h>
#endif
#if defined(__aarch64__) && defined(__linux__)
// `<asm/hwcap.h>` is the kernel's UAPI header: glibc systems have it, musl (the Swift static Linux SDK) does not, and a hard
// include broke that build. musl's `<sys/auxv.h>` brings in its own `<bits/hwcap.h>` with the same bits.
#if defined(__has_include)
#if __has_include(<asm/hwcap.h>)
#include <asm/hwcap.h>
#endif
#endif
#include <sys/auxv.h>
// musl's `<bits/hwcap.h>` predates SME; the bit is kernel ABI (arch/arm64/include/uapi/asm/hwcap.h), so without this an
// SME-capable CPU would read as lacking it.
#ifndef HWCAP2_SME
#define HWCAP2_SME (1UL << 23)
#endif
#endif

static uint64_t g_features = 0;
static pthread_once_t g_once = PTHREAD_ONCE_INIT;

#if defined(__APPLE__)
/// 1 when the named `sysctl` integer is present and nonzero.
static int aemi_sysctl_flag(const char *name) {
    int value = 0;
    size_t size = sizeof value;
    if (sysctlbyname(name, &value, &size, NULL, 0) != 0) {
        return 0;
    }
    return value != 0;
}
#endif

#if defined(__aarch64__)
static uint64_t aemi_arm_features(void) {
    uint64_t features = AEMI_CPU_NEON;
#if defined(__APPLE__)
    static const struct {
        const char *name;
        uint64_t feature;
    } flags[] = {
        {"hw.optional.armv8_crc32", AEMI_CPU_CRC32},       {"hw.optional.arm.FEAT_PMULL", AEMI_CPU_PMULL},
        {"hw.optional.arm.FEAT_AES", AEMI_CPU_AES},        {"hw.optional.arm.FEAT_SHA256", AEMI_CPU_SHA2},
        {"hw.optional.arm.FEAT_SHA3", AEMI_CPU_SHA3},      {"hw.optional.arm.FEAT_SHA512", AEMI_CPU_SHA512},
        {"hw.optional.arm.FEAT_DotProd", AEMI_CPU_DOTPROD}, {"hw.optional.arm.FEAT_I8MM", AEMI_CPU_I8MM},
        {"hw.optional.arm.FEAT_BF16", AEMI_CPU_BF16},      {"hw.optional.arm.FEAT_SME", AEMI_CPU_SME},
        {"hw.optional.arm.FEAT_DIT", AEMI_CPU_DIT},        {"hw.optional.arm.FEAT_SB", AEMI_CPU_SB},
    };
    for (size_t index = 0; index < sizeof flags / sizeof flags[0]; index++) {
        if (aemi_sysctl_flag(flags[index].name)) {
            features |= flags[index].feature;
        }
    }
#elif defined(__linux__)
    const unsigned long hwcap = getauxval(AT_HWCAP);
    const unsigned long hwcap2 = getauxval(AT_HWCAP2);
#define AEMI_HWCAP(set, bit, feature)                                                                                   \
    if ((set) & (bit)) {                                                                                               \
        features |= (feature);                                                                                         \
    }
#if defined(HWCAP_CRC32)
    AEMI_HWCAP(hwcap, HWCAP_CRC32, AEMI_CPU_CRC32)
#endif
#if defined(HWCAP_PMULL)
    AEMI_HWCAP(hwcap, HWCAP_PMULL, AEMI_CPU_PMULL)
#endif
#if defined(HWCAP_AES)
    AEMI_HWCAP(hwcap, HWCAP_AES, AEMI_CPU_AES)
#endif
#if defined(HWCAP_SHA2)
    AEMI_HWCAP(hwcap, HWCAP_SHA2, AEMI_CPU_SHA2)
#endif
#if defined(HWCAP_SHA3)
    AEMI_HWCAP(hwcap, HWCAP_SHA3, AEMI_CPU_SHA3)
#endif
#if defined(HWCAP_SHA512)
    AEMI_HWCAP(hwcap, HWCAP_SHA512, AEMI_CPU_SHA512)
#endif
#if defined(HWCAP_ASIMDDP)
    AEMI_HWCAP(hwcap, HWCAP_ASIMDDP, AEMI_CPU_DOTPROD)
#endif
#if defined(HWCAP_SVE)
    AEMI_HWCAP(hwcap, HWCAP_SVE, AEMI_CPU_SVE)
#endif
#if defined(HWCAP_DIT)
    AEMI_HWCAP(hwcap, HWCAP_DIT, AEMI_CPU_DIT)
#endif
#if defined(HWCAP_SB)
    AEMI_HWCAP(hwcap, HWCAP_SB, AEMI_CPU_SB)
#endif
#if defined(HWCAP2_I8MM)
    AEMI_HWCAP(hwcap2, HWCAP2_I8MM, AEMI_CPU_I8MM)
#endif
#if defined(HWCAP2_BF16)
    AEMI_HWCAP(hwcap2, HWCAP2_BF16, AEMI_CPU_BF16)
#endif
#if defined(HWCAP2_SVE2)
    AEMI_HWCAP(hwcap2, HWCAP2_SVE2, AEMI_CPU_SVE2)
#endif
#if defined(HWCAP2_SME)
    AEMI_HWCAP(hwcap2, HWCAP2_SME, AEMI_CPU_SME)
#endif
#undef AEMI_HWCAP
    (void)hwcap2;
#endif
    return features;
}
#endif

#if defined(__x86_64__)
static uint64_t aemi_x86_features(void) {
    __builtin_cpu_init();
    uint64_t features = AEMI_CPU_SSE2;
#define AEMI_CPUID(name, feature)                                                                                       \
    if (__builtin_cpu_supports(name)) {                                                                                \
        features |= (feature);                                                                                         \
    }
    AEMI_CPUID("ssse3", AEMI_CPU_SSSE3)
    AEMI_CPUID("sse4.2", AEMI_CPU_SSE42)
    AEMI_CPUID("pclmul", AEMI_CPU_PCLMUL)
    AEMI_CPUID("aes", AEMI_CPU_AESNI)
    AEMI_CPUID("avx", AEMI_CPU_AVX)
    AEMI_CPUID("avx2", AEMI_CPU_AVX2)
    AEMI_CPUID("bmi2", AEMI_CPU_BMI2)
    AEMI_CPUID("fma", AEMI_CPU_FMA)
    AEMI_CPUID("avx512f", AEMI_CPU_AVX512F)
    AEMI_CPUID("avx512bw", AEMI_CPU_AVX512BW)
    AEMI_CPUID("avx512vl", AEMI_CPU_AVX512VL)
#undef AEMI_CPUID
#if defined(__APPLE__)
    // `sysctl.proc_translated` is absent (so 0) in a native process. Rosetta's CPUID is trusted: it reports AVX, AVX2,
    // BMI2 and FMA only when it runs them (macOS 15 on, when the process is started with ROSETTA_ADVERTISE_AVX=1), and
    // never AVX-512 (measured 2026-11-01, macOS 27; aemi ADR 0024).
    if (aemi_sysctl_flag("sysctl.proc_translated")) {
        features |= AEMI_CPU_TRANSLATED;
    }
#endif
    return features;
}
#endif

static void aemi_cpu_resolve(void) {
#if defined(__aarch64__)
    g_features = aemi_arm_features();
#elif defined(__x86_64__)
    g_features = aemi_x86_features();
#else
    g_features = 0;
#endif
}

uint64_t aemi_cpu_features(void) {
    pthread_once(&g_once, aemi_cpu_resolve);
    return g_features;
}
