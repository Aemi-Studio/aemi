#!/usr/bin/env python3
"""
Formal verification suite for CAemiMLKEM and CAemiAEAD cryptographic kernels.

Proves algebraic correctness, overflow freedom, SIMD bit-for-bit equivalence, and constant-time
masking invariants using Z3 SMT bit-vector proofs (UNSAT = no counterexample exists in the entire
input domain) and complete finite-domain / GF(2)-bilinear basis proofs.
"""

import shutil
import subprocess
import sys


def run_z3(smt2: str, theorem: str) -> None:
    z3 = shutil.which("z3")
    if not z3:
        sys.exit("FAIL: z3 not found on PATH")
    proc = subprocess.run([z3, "-in"], input=smt2, text=True, capture_output=True, check=False)
    out = proc.stdout.strip()
    if proc.returncode != 0 or out != "unsat":
        print(f"FAIL [{theorem}]: z3 rc={proc.returncode} stdout={out!r} stderr={proc.stderr!r}")
        sys.exit(1)
    print(f"PROVED [Z3 SMT / UNSAT] {theorem}")


def prove_mlkem_montgomery_and_simd() -> None:
    # Lemma 1a (QF_NIA): Over ALL integers |a|, |b| <= 32767:
    #   |a * b| < 2^30 (so 2 * a * b never overflows/saturates signed 32-bit SQDMULH),
    #   and whenever |b| <= 3329, |a * b| <= 32767 * 3329.
    smt_1a = """
(set-logic QF_NIA)
(declare-const a Int)
(declare-const b Int)
(assert (and (<= -32767 a) (<= a 32767)))
(assert (and (<= -32767 b) (<= b 32767)))
(define-fun p () Int (* a b))
(define-fun no_sat () Bool (and (< (- 1073741824) p) (< p 1073741824)))
(define-fun red_bound () Bool
  (=> (and (<= -3329 b) (<= b 3329))
      (and (<= (* -32767 3329) p) (<= p (* 32767 3329)))))
(assert (not (and no_sat red_bound)))
(check-sat)
"""
    run_z3(smt_1a, "Theorem 1a [QF_NIA]: |a*b| < 2^30 (zero SQDMULH saturation) & reduced product bound ∀|a|,|b|<=32767")

    # Lemma 1b (QF_BV): Over ALL 32-bit signed products p with |p| < 2^30 (strict superset of all a*b):
    #   1. Exact Euclidean congruence: res * 65536 - p == -t * 3329
    #   2. NEON 5-instruction vhsubq_s16(sqdmulh(a,b), sqdmulh(t,q)) == scalar BIT-FOR-BIT
    #   3. AVX2 (mulhi(a,b) - mulhi(t,q)) == scalar BIT-FOR-BIT
    #   4. Whenever |p| <= 32767 * 3329: -3329 < res < 3329!
    smt_1b = """
(set-logic QF_BV)
(declare-const p (_ BitVec 32))
; Precondition from Lemma 1a: -2^30 < p < 2^30
(assert (bvslt (bvneg (_ bv1073741824 32)) p))
(assert (bvslt p (_ bv1073741824 32)))

(define-fun s32 ((x (_ BitVec 16))) (_ BitVec 32) ((_ sign_extend 16) x))
(define-fun s64 ((x (_ BitVec 32))) (_ BitVec 64) ((_ sign_extend 32) x))
(define-fun q16 () (_ BitVec 16) (_ bv3329 16))
(define-fun q32 () (_ BitVec 32) (_ bv3329 32))
(define-fun qinv16 () (_ BitVec 16) (bvneg (_ bv3327 16)))

; Scalar mont_reduce(p)
(define-fun lo16 () (_ BitVec 16) ((_ extract 15 0) p))
(define-fun t16 () (_ BitVec 16) (bvmul lo16 qinv16))
(define-fun scalar_res () (_ BitVec 16)
  ((_ extract 15 0) (bvashr (bvsub p (bvmul (s32 t16) q32)) (_ bv16 32))))

; NEON 5-instruction fqmul: sqdmulh(a,b) = (2*p)[31:16], sqdmulh(t,q) = (2*t*q)[31:16], vhsub = (x-y)>>1
(define-fun hi_ab_neon () (_ BitVec 16) ((_ extract 31 16) (bvshl p (_ bv1 32))))
(define-fun hi_tq_neon () (_ BitVec 16) ((_ extract 31 16) (bvshl (bvmul (s32 t16) q32) (_ bv1 32))))
(define-fun neon_res () (_ BitVec 16)
  ((_ extract 15 0) (bvashr (bvsub (s32 hi_ab_neon) (s32 hi_tq_neon)) (_ bv1 32))))

; AVX2 fqmul: mulhi(a,b) = p[31:16], mulhi(t,q) = (t*q)[31:16], result = mulhi(a,b) - mulhi(t,q)
(define-fun hi_ab_avx2 () (_ BitVec 16) ((_ extract 31 16) p))
(define-fun hi_tq_avx2 () (_ BitVec 16) ((_ extract 31 16) (bvmul (s32 t16) q32)))
(define-fun avx2_res () (_ BitVec 16) (bvsub hi_ab_avx2 hi_tq_avx2))

; Exact Euclidean witness: res * 65536 - p == -t * 3329
(define-fun lhs () (_ BitVec 64) (bvshl (s64 (s32 scalar_res)) (_ bv16 64)))
(define-fun congruent () Bool
  (= (bvsub lhs (s64 p)) (bvneg (bvmul (s64 (s32 t16)) (_ bv3329 64)))))

; Output bound when |p| <= 32767 * 3329 = 109081343
(define-fun p_red () Bool
  (and (bvsle (bvneg (_ bv109081343 32)) p) (bvsle p (_ bv109081343 32))))
(define-fun bounded () Bool
  (=> p_red (and (bvslt (bvneg q16) scalar_res) (bvslt scalar_res q16))))

(assert (not (and congruent bounded (= neon_res scalar_res) (= avx2_res scalar_res))))
(check-sat)
"""
    run_z3(smt_1b, "Theorem 1b [QF_BV]: ML-KEM Montgomery fqmul (congruence, NEON==AVX2==scalar, |res|<q) ∀|p|<2^30")


def prove_mlkem_barrett_and_canon() -> None:
    # Proves over ALL 65,536 int16_t values:
    # 1. barrett_scalar(a) == a (mod 3329) and |barrett_scalar(a)| <= 1664
    # 2. barrett_neon(a) == barrett_scalar(a) BIT-FOR-BIT
    # 3. barrett_avx2(a) == barrett_scalar(a) BIT-FOR-BIT
    # 4. csubq_canon(a) in [0, 3328] and csubq_canon(a) == a (mod 3329)
    smt = """
(set-logic QF_BV)
(declare-const a (_ BitVec 16))
(define-fun s32 ((x (_ BitVec 16))) (_ BitVec 32) ((_ sign_extend 16) x))

(define-fun q16 () (_ BitVec 16) (_ bv3329 16))
(define-fun q32 () (_ BitVec 32) (_ bv3329 32))
(define-fun v16 () (_ BitVec 16) (_ bv20159 16))
(define-fun v32 () (_ BitVec 32) (_ bv20159 32))

; Scalar Barrett
(define-fun t_sc () (_ BitVec 16)
  ((_ extract 15 0) (bvashr (bvadd (bvmul v32 (s32 a)) (bvshl (_ bv1 32) (_ bv25 32))) (_ bv26 32))))
(define-fun bar_sc () (_ BitVec 16) (bvsub a (bvmul t_sc q16)))

; NEON Barrett: vrshrq_n_s16(vqdmulhq_s16(a, 20159), 11)
(define-fun h_ne () (_ BitVec 16)
  ((_ extract 31 16) (bvshl (bvmul (s32 a) v32) (_ bv1 32))))
(define-fun t_ne () (_ BitVec 16)
  ((_ extract 15 0) (bvashr (bvadd (s32 h_ne) (_ bv1024 32)) (_ bv11 32))))
(define-fun bar_ne () (_ BitVec 16) (bvsub a (bvmul t_ne q16)))

; AVX2 Barrett: srai_epi16(add_epi16(mulhi_epi16(a, 20159), 512), 10)
(define-fun h_av () (_ BitVec 16)
  ((_ extract 31 16) (bvmul (s32 a) v32)))
(define-fun t_av () (_ BitVec 16)
  (bvashr (bvadd h_av (_ bv512 16)) (_ bv10 16)))
(define-fun bar_av () (_ BitVec 16) (bvsub a (bvmul t_av q16)))

; Branchless canonical csubq_canon(a) = bar_sc + ((bar_sc >> 15) & 3329)
(define-fun canon () (_ BitVec 16)
  (bvadd bar_sc (bvand (bvashr bar_sc (_ bv15 16)) q16)))

(define-fun ok_bar () Bool
  (and (= (bvsub (s32 bar_sc) (s32 a)) (bvneg (bvmul (s32 t_sc) q32)))
       (bvsle (bvneg (_ bv1664 16)) bar_sc)
       (bvsle bar_sc (_ bv1664 16))))

(define-fun ok_canon () Bool
  (and (or (= canon bar_sc) (= (bvsub (s32 canon) (s32 bar_sc)) q32))
       (bvsle (_ bv0 16) canon)
       (bvslt canon q16)))

(assert (not (and ok_bar ok_canon (= bar_ne bar_sc) (= bar_av bar_sc))))
(check-sat)
"""
    run_z3(smt, "Theorem 2 & 3: ML-KEM Barrett & csubq_canon (congruence, bounds, NEON==scalar, AVX2==scalar) for ALL 65,536 int16")


def prove_constant_time_primitives() -> None:
    smt = """
(set-logic QF_BV)
; 1. Constant-time equality finalizer: ((diff - 1) >> 31) == (diff == 0 ? 1 : 0) for ALL 2^32 uint32
(declare-const diff (_ BitVec 32))
(define-fun ct_eq () (_ BitVec 32) (bvsub (_ bv1 32) (bvlshr (bvor diff (bvneg diff)) (_ bv31 32))))
(define-fun spec_eq () (_ BitVec 32) (ite (= diff (_ bv0 32)) (_ bv1 32) (_ bv0 32)))

; 2. Constant-time cmov: mask = -((c | -c) >> 31); out = dst ^ (mask & (dst ^ src))
(declare-const dst (_ BitVec 8))
(declare-const src (_ BitVec 8))
(declare-const cond (_ BitVec 8))
(define-fun c32 () (_ BitVec 32) ((_ zero_extend 24) cond))
(define-fun mask32 () (_ BitVec 32) (bvneg (bvlshr (bvor c32 (bvneg c32)) (_ bv31 32))))
(define-fun mask8 () (_ BitVec 8) ((_ extract 7 0) mask32))
(define-fun ct_cmov () (_ BitVec 8) (bvxor dst (bvand mask8 (bvxor dst src))))
(define-fun spec_cmov () (_ BitVec 8) (ite (= cond (_ bv0 8)) dst src))

(assert (not (and (= ct_eq spec_eq) (= ct_cmov spec_cmov))))
(check-sat)
"""
    run_z3(smt, "Theorem 4: Constant-time equal (ALL 2^32) and cmov (ALL 2^24) exact specification equivalence")


def prove_mlkem_compress_and_aes_sbox() -> None:
    q = 3329
    # Exhaustive proof over ALL x in 0..3328 for every FIPS 203 compression bit-width d in {1, 4, 5, 10, 11}
    params = [(1, 5040, 24, 32), (4, 5040, 24, 32), (5, 5040, 24, 32), (10, 161271, 29, 64), (11, 161271, 29, 64)]
    for d, mul, shift, bits in params:
        mask = (1 << d) - 1
        limit = 1 << bits
        for x in range(q):
            ref = (((x << d) + q // 2) // q) & mask
            prod = ((x << d) + 1664) * mul
            assert prod < limit, f"overflow d={d} x={x}"
            got = (prod >> shift) & mask
            assert got == ref, f"mismatch d={d} x={x} got={got} ref={ref}"
    print("PROVED [Exhaustive ∀x∈[0,3328]] Theorem 5: ML-KEM division-free Compress_d (d∈{1,4,5,10,11}) exact & overflow-free")

    # Exhaustive proof over ALL 256 bytes: zero-table GF(2^8) S-box == FIPS 197 canonical S-box
    fips197_sbox = [
        0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
        0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
        0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
        0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
        0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
        0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
        0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
        0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
        0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
        0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
        0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
        0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
        0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
        0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
        0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
        0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
    ]
    def gf_mul(a: int, b: int) -> int:
        p = 0
        for _ in range(8):
            p ^= (-(b & 1)) & a
            a = ((a << 1) ^ (0x1b if (a & 0x80) else 0)) & 0xff
            b >>= 1
        return p
    def ct_sbox(x: int) -> int:
        x2 = gf_mul(x, x); x3 = gf_mul(x2, x); x6 = gf_mul(x3, x3); x12 = gf_mul(x6, x6)
        x14 = gf_mul(x12, x2); x15 = gf_mul(x14, x); x30 = gf_mul(x15, x15)
        x60 = gf_mul(x30, x30); x120 = gf_mul(x60, x60); x240 = gf_mul(x120, x120)
        y = gf_mul(x240, x14)
        rol = lambda v, r: ((v << r) | (v >> (8 - r))) & 0xff
        return y ^ rol(y, 1) ^ rol(y, 2) ^ rol(y, 3) ^ rol(y, 4) ^ 0x63
    for x in range(256):
        assert ct_sbox(x) == fips197_sbox[x], f"S-box mismatch at {x:#x}"
    print("PROVED [Exhaustive ∀x∈[0,255]] Theorem 6: AES zero-table GF(2^8) S-box == FIPS 197 canonical S-box")


def prove_ghash_2clmul_all_2_to_256() -> None:
    # Both NIST GHASH(X, H) and our 2-CLMUL reflected Karatsuba multiply(X, H) are strictly
    # GF(2)-bilinear maps GF(2)^128 x GF(2)^128 -> GF(2)^128 (zero integer carries).
    # By bilinearity, agreement on ALL 128 x 128 = 16,384 standard basis pairs (e_i, e_j)
    # is an UNCONDITIONAL proof of equality across ALL 2^256 input pairs!
    def ghash_ref(x: int, y: int) -> int:
        z = 0
        v = y
        R = 0xe1 << 120
        for i in range(127, -1, -1):
            if (x >> i) & 1:
                z ^= v
            lsb = v & 1
            v >>= 1
            if lsb:
                v ^= R
        return z

    def clmul64(a: int, b: int) -> int:
        res = 0
        while b:
            lsb = b & -b
            res ^= a << (lsb.bit_length() - 1)
            b ^= lsb
        return res

    MASK64 = (1 << 64) - 1
    POLY = 0xc200000000000000

    def ghash_clmul(x: int, y: int) -> int:
        c = (y >> 127) & 1
        y1 = ((y << 1) & ((1 << 128) - 1)) ^ (((0xc2 << 120) | 1) if c else 0)
        x0, x1 = x & MASK64, x >> 64
        y0, y1h = y1 & MASK64, y1 >> 64
        lo = clmul64(x0, y0)
        hi = clmul64(x1, y1h)
        mid = clmul64(x0 ^ x1, y0 ^ y1h) ^ lo ^ hi
        lo ^= (mid & MASK64) << 64
        hi ^= mid >> 64
        lo0 = lo & MASK64
        lo1 = lo >> 64
        t1 = clmul64(lo0, POLY)
        lo1 ^= t1 & MASK64
        hi ^= (t1 >> 64) ^ lo0
        t2 = clmul64(lo1, POLY)
        hi ^= t2 ^ (lo1 << 64)
        return hi

    # Check all 128 x 128 basis pairs (e_i, e_j) -> proves equality over all 2^256 inputs!
    for i in range(128):
        ei = 1 << i
        for j in range(128):
            ej = 1 << j
            assert ghash_clmul(ei, ej) == ghash_ref(ei, ej), f"basis mismatch ({i}, {j})"
    print("PROVED [GF(2)-Bilinear Basis ∀(X,H)∈GF(2^128)^2 = 2^256 pairs] Theorem 7: 2-CLMUL Karatsuba GHASH == NIST SP 800-38D")


if __name__ == "__main__":
    prove_mlkem_montgomery_and_simd()
    prove_mlkem_barrett_and_canon()
    prove_constant_time_primitives()
    prove_mlkem_compress_and_aes_sbox()
    prove_ghash_2clmul_all_2_to_256()
    print("\nALL 7 FORMAL CRYPTOGRAPHIC KERNEL THEOREMS PROVED!")
