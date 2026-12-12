# ADR 0037: Formalized Cryptographic Kernels (`AemiMLKEM`, `AemiAEAD`) and Machine-Checked Timing Guarantees

- **Status:** Accepted
- **Date:** 2026-12-09

## Decision

1. **First-party, cross-platform cryptographic kernels in `Aemi`:**
   - `CAemiMLKEM` / `AemiMLKEM`: NIST FIPS 203 (`ML-KEM-512`, `ML-KEM-768`, `ML-KEM-1024`) and FIPS 202 (`SHA3-256`, `SHA3-512`, `SHAKE128`, `SHAKE256`) with C11 scalar oracle, ARM64 NEON + 2-way `FEAT_SHA3`, and x86-64 AVX2 + 4-way Keccak.
   - `CAemiAEAD` / `AemiAEAD`: NIST SP 800-38D (`AES-128-GCM`, `AES-256-GCM`, `AES-ECB`) and RFC 8439 (`ChaCha20-Poly1305`) with zero-table GF(2⁸) C11 scalar oracle, ARM64 `FEAT_AES`+`FEAT_PMULL` / NEON, and x86-64 `AES-NI`+`PCLMULQDQ` / AVX2.
2. **Uniform timing-protection contract matching `CAemiArgon2` (ADR 0024):**
   - Every secret entrypoint brackets execution with `aemi_cpu_timing_safe_begin/end` (`PSTATE.DIT`).
   - Constant-time comparisons (`aemi_mlkem_equal`, `aemi_aead_equal`, `aemi_crypto_equal`, `aemi_ct_memeq`) and conditional moves (`aemi_mlkem_cmov`) place compiler barriers inside every loop iteration.
   - Secret wipes use volatile function-pointer `memset` + memory barrier; AEAD authentication failures wipe caller plaintext buffers even under in-place aliasing (`ciphertext == plaintext`).
3. **Formalized machine-checked proofs & binary audits:**
   - Standalone SMT-LIB2 specifications in `docs/formal/*.smt2` (checked via `Scripts/prove-crypto-kernels.py`) prove Montgomery/Barrett/NTT bounds, SIMD bit-for-bit equivalence, Poly1305 limb overflow-freedom & modular reduction, constant-time finalizers, and AES-GCM/ChaCha20 32-bit counter & 64-bit length-encoding non-overflow.
   - `Scripts/audit-crypto-asm.py` disassembles all 22 C crypto files at `-O3` on both `arm64` and `x86_64` to enforce zero forbidden divisions, 23/23 DIT entrypoints, and zero AES lookup tables.
   - `Scripts/crypto/check.sh` runs ASan + UBSan parity checks natively and under Rosetta 2 (`x86_64` + `AVX2`) in CI across macOS, Linux ARM64 (`gcc`), and Linux x86-64 (`clang`).
