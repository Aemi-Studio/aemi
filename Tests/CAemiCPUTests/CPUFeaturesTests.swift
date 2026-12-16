import CAemiCPU
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

@Suite
struct CPUFeaturesTests {
    #if canImport(Darwin) && arch(arm64)
        private static func sysctlFlag(_ name: String) -> Bool {
            var value: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &value, &size, nil, 0) == 0 && value != 0
        }

        @Test(arguments: [
            ("hw.optional.arm.FEAT_SHA3", AEMI_CPU_SHA3), ("hw.optional.arm.FEAT_SHA512", AEMI_CPU_SHA512),
            ("hw.optional.arm.FEAT_DotProd", AEMI_CPU_DOTPROD), ("hw.optional.arm.FEAT_I8MM", AEMI_CPU_I8MM),
            ("hw.optional.arm.FEAT_PMULL", AEMI_CPU_PMULL), ("hw.optional.armv8_crc32", AEMI_CPU_CRC32),
            ("hw.optional.arm.FEAT_AES", AEMI_CPU_AES), ("hw.optional.arm.FEAT_BF16", AEMI_CPU_BF16),
            ("hw.optional.arm.FEAT_SME", AEMI_CPU_SME)
        ])
        func `each arm64 feature is what sysctl says`(name: String, feature: UInt64) {
            #expect((aemi_cpu_features() & feature != 0) == Self.sysctlFlag(name), "\(name)")
        }
    #endif

    #if arch(arm64) && os(Linux)
        /// The `Features` line of the first CPU in `/proc/cpuinfo`: what the kernel says the CPU can do.
        private static func kernelFeatureNames() -> Set<String> {
            guard let file = fopen("/proc/cpuinfo", "r") else { return [] }
            defer { fclose(file) }
            var line = [CChar](repeating: 0, count: 4096)
            while fgets(&line, Int32(line.count), file) != nil {
                let text = String(cString: line)
                if text.hasPrefix("Features") {
                    return Set(text.split(whereSeparator: { " \t:\n".contains($0) }).map(String.init))
                }
            }
            return []
        }

        /// Regression: the Swift static Linux SDK (musl) has no `<asm/hwcap.h>`, so a hard include stopped the target
        /// compiling; and musl's own `<bits/hwcap.h>` has no `HWCAP2_SME`, which would have read as absent.
        @Test(arguments: [
            ("crc32", AEMI_CPU_CRC32), ("pmull", AEMI_CPU_PMULL), ("aes", AEMI_CPU_AES), ("sha2", AEMI_CPU_SHA2),
            ("sha3", AEMI_CPU_SHA3), ("sha512", AEMI_CPU_SHA512), ("asimddp", AEMI_CPU_DOTPROD),
            ("i8mm", AEMI_CPU_I8MM), ("bf16", AEMI_CPU_BF16), ("sve", AEMI_CPU_SVE), ("sve2", AEMI_CPU_SVE2),
            ("sme", AEMI_CPU_SME), ("dit", AEMI_CPU_DIT), ("sb", AEMI_CPU_SB)
        ])
        func `each arm64 Linux feature is what the kernel's cpuinfo says`(name: String, feature: UInt64) {
            let kernel = Self.kernelFeatureNames()
            #expect(!kernel.isEmpty, "/proc/cpuinfo has no Features line")
            #expect((aemi_cpu_features() & feature != 0) == kernel.contains(name), "\(name)")
        }
    #endif

    @Test
    func `the set names one architecture's features only, and the same set every time`() {
        let features = aemi_cpu_features()
        #if arch(arm64)
            #expect(features & AEMI_CPU_NEON != 0)
            #expect(features >> 32 == 0)
        #elseif arch(x86_64)
            #expect(features & AEMI_CPU_SSE2 != 0)
            #expect(features & 0xFFFF_FFFF == 0)
        #endif
        #expect(aemi_cpu_features() == features)
    }
}

@Suite
struct TimingSafeTests {
    @Test
    func `a scope turns data-independent timing on, nests, and restores what it found`() {
        let supported = aemi_cpu_features() & AEMI_CPU_DIT != 0
        #expect(aemi_cpu_timing_safe_is_on() == 0)
        let outer = aemi_cpu_timing_safe_begin()
        #expect((aemi_cpu_timing_safe_is_on() == 1) == supported)
        let inner = aemi_cpu_timing_safe_begin()
        aemi_cpu_timing_safe_end(inner)
        #expect((aemi_cpu_timing_safe_is_on() == 1) == supported, "an inner scope's end leaves the outer one on")
        aemi_cpu_timing_safe_end(outer)
        #expect(aemi_cpu_timing_safe_is_on() == 0)
    }

    #if arch(arm64) && canImport(Darwin)
        @Test
        func `Apple silicon from M1 on has DIT`() {
            #expect(aemi_cpu_features() & AEMI_CPU_DIT != 0)
        }
    #endif
}
