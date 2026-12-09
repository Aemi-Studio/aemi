# Formal Cryptographic Kernel Specifications (`Aemi`)

Every arithmetic, overflow, bit-width, SIMD-equivalence, and constant-time guarantee of Aemi's cryptographic kernels (`CAemiMLKEM`, `CAemiAEAD`, `CAemiArgon2`, `CAemiKernels`) is formalized as a standalone SMT-LIB2 specification checked by Z3 (`Scripts/prove-crypto-kernels.py`), paired with binary-level `-O3` assembly auditing (`Scripts/audit-crypto-asm.py`), ASan/UBSan cross-architecture parity checks (`Scripts/crypto/check.sh`), and statistical Welch's t-test timing verification (`Scripts/dudect-crypto.c`).

## Guarantee Matrix

| Proof Artifact | Method / Logic | Scope / Domain | Implementation Under Proof |
|---|---|---|---|
| `mlkem_montgomery_range.smt2` | Z3 `QF_NIA` (`UNSAT`) | ∀ `a, b ∈ [-32767, 32767]` | `adf_mlkem_{scalar,neon,x86}.c` (`fqmul` SQDMULH non-saturation & product bound) |
| `mlkem_montgomery_simd.smt2` | Z3 `QF_BV` (`UNSAT`) | ∀ `p ∈ (-2³⁰, 2³⁰)` | `adf_mlkem_{scalar,neon,x86}.c` (congruence, `|res| < q`, `NEON == AVX2 == scalar`) |
| `mlkem_barrett_canon.smt2` | Z3 `QF_BV` (`UNSAT`) | ∀ `a ∈ [-32768, 32767]` (all 65,536 `int16`) | `adf_mlkem_{scalar,neon,x86}.c` (`barrett_reduce`, `csubq_canon`, SIMD parity) |
| `mlkem_ntt_bounds.smt2` | Z3 `QF_LIA` (`UNSAT`) | All 7 NTT layers, `k = 4` basemul, 7 InvNTT layers | `adf_mlkem_{scalar,neon,x86,kem}.c` (signed `int16_t` overflow-freedom `|c| ≤ 32767`) |
| `constant_time_primitives.smt2` | Z3 `QF_BV` (`UNSAT`) | ∀ `diff ∈ [0, 2³²-1]`, `d8 ∈ [0, 255]`, `cmov ∈ [0, 2²⁴-1]` | `adf_mlkem_cpu.c`, `adf_aead_cpu.c`, `adf_crypto_secure.c`, `adf_ct.c` |
| `poly1305_limbs.smt2` | Z3 `QF_LIA` (`UNSAT`) | Worst-case RFC 8439 clamped limbs | `adf_chacha_scalar.c` (`d0..d4 < 2⁶⁴`, `c0..c4 < 2³²`, `h0 + 5*c4 < 2³²`) |
| `poly1305_reduction.smt2` | Z3 `QF_BV` (`UNSAT`) | ∀ `H ∈ [0, 2¹³⁰ - 1]` | `adf_chacha_scalar.c` (`poly1305_finish` branchless `H mod (2¹³⁰ - 5)`) |
| `aead_counter_length_bounds.smt2` | Z3 `QF_BV` (`UNSAT`) | ∀ `len, aad_len` within header caps | `CAemiAEAD.h`, `adf_aead_cpu.c` (zero 32-bit CTR wrap to `J0`/OTK, zero `len*8` overflow) |
| `Scripts/prove-crypto-kernels.py` | Exhaustive finite-domain | ∀ `x ∈ [0, 3328]` (`d ∈ {1,4,5,10,11}`) | `adf_mlkem_scalar.c` (division-free `Compress_d` exact & overflow-free) |
| `Scripts/prove-crypto-kernels.py` | Exhaustive finite-domain | ∀ `x ∈ [0, 255]` | `adf_aes_scalar.c` (zero-table GF(2⁸) S-box == FIPS 197 S-box) |
| `Scripts/prove-crypto-kernels.py` | GF(2)-bilinear basis completeness | ∀ `(X, H) ∈ GF(2¹²⁸)²` (**2²⁵⁶** pairs) | `adf_aes_{arm64,x86}.c` (2-CLMUL Karatsuba GHASH == NIST SP 800-38D) |

## Architectural & Runtime Contracts

1. **Compile-time C11 `_Static_assert`:** `CHAR_BIT == 8`, exact `int16_t`/`int32_t`/`uint32_t`/`uint64_t` widths, `sizeof(size_t) >= 4`, two's-complement arithmetic right shift.
2. **Endianness safety:** SIMD byte-order vector casts (`adf_aes_arm64.c`, `adf_chacha_neon.c`) are gated on little-endian (`ADF_AEAD_LITTLE_ENDIAN`) and automatically fall back to endian-neutral scalar on big-endian targets.
3. **Timing & zeroization (`Scripts/audit-crypto-asm.py`):** every public secret entrypoint enters/exits `adf_cpu_timing_safe_begin/end` (`PSTATE.DIT` / Apple `timingsafe`), compiles with **0** hardware division instructions (`sdiv`/`udiv`/`div`/`idiv`) on both `arm64` and `x86_64`, **0** AES S-box lookup tables, volatile function-pointer `memset` + compiler barriers for secret wiping, and passes `dudect` Welch's t-test (`|t| < 4.5`).
