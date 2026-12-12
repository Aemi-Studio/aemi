# Threat Model — `Aemi`

This document defines the security inputs, trust boundaries, attacker profiles, mitigations, and machine-checked verification controls for `Aemi`'s cryptographic and low-level system modules (`CAemiCPU`, `CAemiKernels`, `AemiKernels`, `CAemiArgon2`, `AemiArgon2`, `CAemiMLKEM`, `AemiMLKEM`, `CAemiAEAD`, `AemiAEAD`, `AemiDigest`, `AemiRuntime`).

## Inputs

| Input | Trust | Limit | Tests |
| --- | --- | --- | --- |
| ML-KEM encapsulation keys & ciphertexts (`AemiMLKEM`) | Untrusted network bytes | FIPS 203 exact lengths (`800`/`1184`/`1568` B ek; `768`/`1088`/`1568` B ct) & 12-bit coeff `< 3329` | `MLKEMAdversarialTests`, `MLKEMInteropTests` |
| ML-KEM decapsulation keys & seeds (`AemiMLKEM`) | Secret / caller-supplied | Exact FIPS 203 lengths + constant-time `H(ek)` check; wiped via `SecretBox` + `aemi_mlkem_wipe` | `MLKEMConstantTimeTests`, `MLKEMAdversarialTests` |
| AES-128/256-GCM nonce, AAD, plaintext, ciphertext & tag (`AemiAEAD`) | Untrusted network bytes | 12 B nonce, 16 B tag, `plaintext ≤ 2³⁶ - 32` B, `AAD ≤ 2⁶¹ - 1` B (NIST SP 800-38D §5.2.1.1) | `AEADTests`, `AEADAdversarialTests` |
| ChaCha20-Poly1305 nonce, AAD, plaintext, ciphertext & tag (`AemiAEAD`) | Untrusted network bytes | 12 B nonce, 16 B tag, `plaintext ≤ (2³² - 1) × 64` B (RFC 8439 §2.4) | `AEADTests`, `AEADAdversarialTests`, `AEADConstantTimeTests` |
| Argon2id password, salt & parameters (`AemiArgon2`) | Untrusted / secret bytes | RFC 9106 parameter bounds (`m`, `t`, `p`, tag length), `PSTATE.DIT` & `aemi_crypto_secure_zero` | `Argon2Tests` |
| Secret key buffers & IVs (`AemiKernels.SecretBuffer` / `SecretBox`, `XORNonceSequencer`) | Secret bytes | CoW-immune `mlock` + `aemi_secure_zero` on `deinit`; `sequence < min(limit, 2⁶⁴ - 2)` | `SecretBufferTests`, `AEADProtocolAndSequencerTests`, `ConstantTimeAndSecretBufferTests` |
| Rate-limited event charges (`AemiRuntime.RollingRateBudget`) | Untrusted peer events | Non-negative `limit`, monotonic `RollingWindow`, saturating `Int` addition | `RollingRateBudgetTests` |

## Trust boundaries

1. **Swift API → C11 SIMD/scalar kernels (`CAemiKernels`, `CAemiMLKEM`, `CAemiAEAD`, `CAemiArgon2`):**
   - Swift wrappers enforce exact slice/key/nonce/tag sizes and buffer capacities before entering C.
   - C entrypoints re-enforce spec-mandated max input lengths (`AEMI_AEAD_ERR_INPUT_TOO_LONG`), enter `PSTATE.DIT` (`aemi_cpu_timing_safe_begin/end`), perform zero secret-dependent branches/divisions/lookup tables, and wipe stack/output buffers via `noinline` volatile-pointer wipes before returning.
2. **Untrusted network ciphertext → Decrypted plaintext:**
   - AEAD `openInto` verifies the 128-bit tag in constant time (`aemi_aead_equal`) and unconditionally wipes the destination buffer on authentication failure (zero unauthenticated plaintext release).
   - ML-KEM `decapsulate` re-encrypts and selects `K` vs implicit-rejection `SHAKE256(z || ct)` via branchless `aemi_mlkem_equal` + `aemi_mlkem_cmov` with zero timing difference.
3. **Secret memory → General heap, swap & diagnostic logs (CWE-316):**
   - `SecretBuffer` (`~Copyable`) and `SecretBox` allocate raw heap storage outside Swift `Array` (immune to Copy-on-Write cloning), lock pages via `mlock` when permitted, scrub via `AemiKernels.secureZero` before `munlock`/`deallocate`, and redact `description`/`debugDescription`.
4. **Explicit Trusted Computing Base (TCB) & Formal Proofs:**
   - **Machine-checked directly on code:** 10 direct C-source CBMC harnesses (`Tests/FormalCBMC/cbmc_crypto_harnesses.c`), C11 compiler `_Static_assert` constant bridge (`12/12`), 8 Z3 SMT-LIB2 proofs (`sat` non-vacuity witness + `UNSAT` + 8 negative mutants), `2²⁵⁶` GHASH bilinear proof, `-O3` binary CFG secret-taint/branchless/DIT/wipe audit across 15 functions on `arm64` & `x86_64` (`Scripts/audit-crypto-asm.py`), and `dudect` Welch's `t`-test (`|t| < 4.5`).
   - **Assumed in the TCB:** Z3, CBMC, and C/Swift compiler soundness outside audited instruction patterns; CPU silicon implementation of `PSTATE.DIT`, NEON, `FEAT_SHA3`, `FEAT_AES`/`PMULL`, `AES-NI`/`PCLMULQDQ`/`AVX2`; OS CSPRNG (`SystemRandomNumberGenerator`); `CryptoKit` / `swift-crypto` for `AemiDigest` SHA-256.
