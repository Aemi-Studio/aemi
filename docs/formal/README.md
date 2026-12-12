# Formal Cryptographic Kernel Specifications (`CAemiMLKEM`, `CAemiAEAD`, `CAemiArgon2`, `CAemiKernels`)

Machine-checked proofs, direct C-source CBMC verification harnesses, compiler-checked constant synchronization, and binary `-O3` constant-time / secret-taint audits for Aemi's cryptographic kernels (ADR 0037).

## Proof-to-Code Synchronization Guarantees

To prevent model-code drift and vacuous proofs, four independent layers run in CI (`Scripts/crypto/check.sh`):

1. **Direct C-source CBMC verification (`Tests/FormalCBMC/cbmc_crypto_harnesses.c`, `Scripts/run-cbmc-proofs.sh`):**
   CBMC (`cbmc --bounds-check --pointer-check --div-by-zero-check --signed-overflow-check --undefined-shift-check --unwinding-assertions`) symbolically verifies the **real production `.c` implementations** directly—zero hand-copied model—covering:
   - `aemi_mlkem_mont_reduce` (exact congruence mod 3329 & `(-q, q)` bound, ∀`|a| < 2³⁰`),
   - `aemi_mlkem_barrett_reduce` & `csubq_canon` (exact congruence & bounds, ∀65,536 `int16_t`),
   - `aemi_ct_memeq`, `aemi_mlkem_equal`, `aemi_aead_equal`, `aemi_mlkem_cmov` (exact functional equivalence & bounds),
   - `ct_aes_sbox` (exact equality with FIPS 197 canonical S-box, ∀256 bytes),
   - `poly1305_finish` (exact canonical reduction mod `2¹³⁰ - 5`, ∀130-bit `H`),
   - `aemi_aes_gcm_seal/open` & `aemi_chacha20_poly1305_seal/open` (NIST SP 800-38D & RFC 8439 max-length guards reject oversized inputs before touching buffers),
   - `aemi_mlkem_poly_frombytes_checked` (FIPS 203 §7.2 exact modulus check over all 256 12-bit coefficients),
   - `aemi_mlkem_poly_tomsg` & `aemi_mlkem_poly_compress_d{4,5,10,11}` / `decompress_d{4,5,10,11}` (exact FIPS 203 division-free rounding & overflow-freedom),
   - `poly1305_init` + `poly1305_blocks` (RFC 8439 §2.5 inductive limb-bound preservation & `--unsigned-overflow-check`),
   - `aemi_mlkem_decaps` constant-time implicit-rejection selector (`aemi_mlkem_equal` + `aemi_mlkem_cmov`).
2. **Compiler-verified C11 `_Static_assert` constant bridge (`Scripts/check-formal-constants.py`):**
   Extracts every constant from `docs/formal/*.smt2`, emits a C11 translation unit `#include`-ing the real `CAemiMLKEM` and `CAemiAEAD` headers, and compiles it with `-std=c11 -Wall -Wextra -Werror`. Any constant mismatch fails the C compiler directly.
3. **Non-vacuity witnesses + negative mutant testing (`Scripts/prove-crypto-kernels.py`):**
   Every standalone `.smt2` specification must return **`sat`** on its premises alone (proving non-vacuity) followed by **`unsat`** on the negated safety theorem, AND an intentional mutant of each `.smt2` spec must return **`sat`** (proving the specification actually rejects violations).
4. **Binary `-O3` CFG secret-taint, branchless, `PSTATE.DIT` & wipe-survival audit (`Scripts/audit-crypto-asm.py`):**
   Compiles all 22 crypto C files at `-O3` (`arm64` and `x86_64`), disassembles every function, and verifies:
   - Flow-sensitive CFG register secret-taint analysis on 15 secret-bearing functions (`aemi_ct_memeq`, `aemi_crypto_equal`, `aemi_mlkem_equal`, `aemi_aead_equal`, `aemi_mlkem_cmov`, `aemi_mlkem_poly_frombytes_checked`, `aemi_mlkem_poly_tomsg`, `aemi_mlkem_poly_compress_d{4,5,10,11}`, `aemi_mlkem_cbd{2,3}`, `aemi_chacha20_block`, `aemi_poly1305_mac_aead`) (including a built-in negative self-test compiling a leaky early-exit compare at `-O3` and asserting detection),
   - Zero conditional branches in `aemi_mlkem_mont_reduce` and `aemi_mlkem_barrett_reduce`,
   - Zero forbidden hardware divisions (`sdiv`/`udiv`/`div`/`idiv`) and zero indirect jump tables outside public CPU-backend dispatchers,
   - Balanced `aemi_cpu_timing_safe_begin` / `aemi_cpu_timing_safe_end` scoping across all 23 secret entrypoints,
   - Volatile-pointer wipe survival (`aemi_mlkem_wipe`/`aemi_aead_wipe`) after `-O3`,
   - Zero AES S-box/T-table `.rodata` in `aemi_aes_scalar.o`.

## Standalone SMT-LIB2 Specifications

| File | Logic | Property Proved (`sat` witness + `UNSAT` + mutant caught) |
| --- | --- | --- |
| `mlkem_montgomery_range.smt2` | `QF_NIA` | `\|a*b\| < 2³⁰` (zero ARM64 `SQDMULH` saturation) & reduced product bound ∀`\|a\|,\|b\| ≤ 32767` |
| `mlkem_montgomery_simd.smt2` | `QF_BV` | Montgomery congruence, `(-q, q)` bound, and bit-exact `NEON == AVX2 == scalar` ∀`\|p\| < 2³⁰` |
| `mlkem_barrett_canon.smt2` | `QF_BV` | Barrett & `csubq_canon` bounds/congruence & `NEON == AVX2 == scalar` ∀65,536 `int16_t` |
| `mlkem_ntt_bounds.smt2` | `QF_LIA` | 7-layer forward NTT, `k = 4` basemul accumulation, and 7-layer inverse NTT `int16_t` overflow-freedom |
| `constant_time_primitives.smt2` | `QF_BV` | Exactness of `aemi_mlkem_equal`, `aemi_aead_equal` (∀`2³²`), `aemi_crypto_equal`, `aemi_ct_memeq` (∀`256`), `aemi_mlkem_cmov` (∀`2²⁴`) |
| `poly1305_limbs.smt2` | `QF_LIA` | RFC 8439 §2.5 clamped 5-limb accumulation `d0..d4 < 2⁶⁴`, `c0..c4 < 2³²`, `h0 + 5*c4 < 2³²` |
| `poly1305_reduction.smt2` | `QF_BV` | Branchless `poly1305_finish == H mod (2¹³⁰ - 5)` ∀`H ∈ [0, 2¹³⁰ - 1]` |
| `aead_counter_length_bounds.smt2` | `QF_BV` | Exact header hex literals, AES-GCM/ChaCha20 32-bit counter non-wrap, 64-bit bit-length non-overflow |

Plus exhaustive finite-domain proofs (`Compress_d` ∀`x ∈ [0,3328]`, AES S-box ∀`x ∈ [0,255]`) and the GF(2)-bilinear basis proof of 2-CLMUL Karatsuba GHASH across all **`2²⁵⁶`** input pairs.

## Running Locally

```sh
sh Scripts/crypto/check.sh          # ASan+UBSan parity + binary CFG audit + Z3 + _Static_assert + CBMC
python3 Scripts/prove-crypto-kernels.py
python3 Scripts/check-formal-constants.py
bash Scripts/run-cbmc-proofs.sh
python3 Scripts/audit-crypto-asm.py
```

## Explicit Trusted Computing Base (TCB)

- **Directly machine-checked on code:** scalar C arithmetic/CT/reduction/guard semantics (CBMC), header constant equality (C11 compiler `_Static_assert`), `-O3` binary division/branch/taint/DIT/wipe invariants (`audit-crypto-asm.py`), SIMD-vs-scalar parity across all backends (ASan+UBSan + Rosetta `x86_64` + `AVX2` + Welch's `t`-test `dudect-crypto.c`).
- **Assumed in the TCB (outside the formal proof boundary):** soundness of Z3, CBMC, and LLVM/GCC backends outside audited instruction patterns; CPU silicon implementation of `PSTATE.DIT` / AES-NI / PMULL / NEON / AVX2 instructions; OS CSPRNG (`SecRandomCopyBytes` / `getrandom`).
