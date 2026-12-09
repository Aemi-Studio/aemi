#!/usr/bin/env python3
"""
Formal verification runner for Aemi cryptographic kernels (`CAemiMLKEM`, `CAemiAEAD`,
`CAemiArgon2`, `CAemiKernels`).

1. Executes every standalone SMT-LIB2 specification in `docs/formal/*.smt2` with Z3:
   - First `(check-sat)` MUST return `sat` (non-vacuity witness: premises are consistent).
   - Second `(check-sat)` MUST return `unsat` (zero counterexamples to the safety theorem).
2. Runs negative/mutant proof tests against EVERY `.smt2` specification: mutates a key constant,
   bound, or operator and asserts Z3 returns `sat` (proving each spec actually rejects violations).
3. Runs exhaustive finite-domain proofs for ML-KEM Compress_d (∀x∈[0,3328]) and AES S-box (∀x∈[0,255]).
4. Runs the GF(2)-bilinear basis completeness proof for 2-CLMUL Karatsuba GHASH (2^256 pairs).
"""

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FORMAL_DIR = ROOT / "docs/formal"

# One intentional bug mutation per .smt2 spec: Z3 MUST return `sat` (catching the bug).
NEGATIVE_MUTANTS = {
    "aead_counter_length_bounds.smt2": (
        "#x0000000fffffffe0",
        "#x0000001000000000",  # allows GCM plaintext = 2^36 B -> 32-bit counter wraps to J0!
        "GCM plaintext cap raised by 32 B (counter wrap)",
    ),
    "constant_time_primitives.smt2": (
        "(_ bv31 32)",
        "(_ bv30 32)",  # wrong shift breaks ct_eq32/cmov exactness
        "CT shift off by 1 (>>30 instead of >>31)",
    ),
    "mlkem_barrett_canon.smt2": (
        "(_ bv20159 32)",
        "(_ bv20158 32)",  # wrong Barrett multiplier breaks congruence/bound
        "Barrett multiplier off by 1 (20158 instead of 20159)",
    ),
    "mlkem_montgomery_range.smt2": (
        "(<= a 32767)",
        "(<= a 32768)",  # a = 32768, b = 32768 -> a*b = 2^30 saturates SQDMULH!
        "Operand bound widened to 32768 (SQDMULH saturation)",
    ),
    "mlkem_montgomery_simd.smt2": (
        "(bvneg (_ bv3327 16))",
        "(bvneg (_ bv3325 16))",  # wrong q^-1 mod 2^16 breaks Montgomery congruence
        "Montgomery QINV mutated (-3325 instead of -3327)",
    ),
    "mlkem_ntt_bounds.smt2": (
        "(<= c0 q)",
        "(<= c0 10000)",  # excessive input bound overflows int16 across 7 layers
        "NTT input bound widened to 10000 (int16 overflow)",
    ),
    "poly1305_limbs.smt2": (
        "(define-fun h0 () Int 134217727)",
        "(define-fun h0 () Int 4294967295)",  # unreduced 32-bit h0 overflows c0/h0+5*c4!
        "Poly1305 unreduced 32-bit limb h0 (2^32-1 overflows carry bound)",
    ),
    "poly1305_reduction.smt2": (
        "(bvadd h0 (_ bv5 32))",
        "(bvadd h0 (_ bv4 32))",  # wrong reduction offset (+4 instead of +5)
        "Poly1305 reduction offset mutated (+4 instead of +5)",
    ),
}


def run_z3(z3: str, path: Path) -> list[str]:
    proc = subprocess.run([z3, str(path)], text=True, capture_output=True, check=False)
    if proc.returncode != 0:
        print(f"FAIL [{path.name}]: z3 rc={proc.returncode} stderr={proc.stderr!r}")
        sys.exit(1)
    return [ln.strip() for ln in proc.stdout.splitlines() if ln.strip()]


def run_smt_file(z3: str, path: Path) -> None:
    lines = run_z3(z3, path)
    if lines != ["sat", "unsat"]:
        print(f"FAIL [{path.name}]: expected ['sat', 'unsat'] (non-vacuity + proof), got {lines!r}")
        sys.exit(1)
    print(f"PROVED [SMT-LIB2 / Z3 sat-witness + UNSAT] {path.relative_to(ROOT)}")


def run_negative_mutants(z3: str, smt_files: list[Path]) -> None:
    names = {p.name for p in smt_files}
    missing = names - set(NEGATIVE_MUTANTS)
    if missing:
        sys.exit(f"FAIL: missing negative mutant tests for: {sorted(missing)}")
    with tempfile.TemporaryDirectory(prefix="aemi-smt-mutants-") as tmp:
        for path in smt_files:
            old, new, desc = NEGATIVE_MUTANTS[path.name]
            src = path.read_text()
            if old not in src:
                sys.exit(f"FAIL: mutant pattern {old!r} not found in {path.name}")
            mutated = src.replace(old, new, 1)
            mut_path = Path(tmp) / path.name
            mut_path.write_text(mutated)
            lines = run_z3(z3, mut_path)
            if lines != ["sat", "sat"]:
                sys.exit(
                    f"FAIL [mutant {path.name} ({desc})]: expected ['sat', 'sat'] "
                    f"(bug caught), got {lines!r}"
                )
            print(f"CAUGHT [SMT mutant -> sat] {path.name}: {desc}")


def prove_mlkem_compress_and_aes_sbox() -> None:
    q = 3329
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
    print("PROVED [Exhaustive ∀x∈[0,3328]] ML-KEM division-free Compress_d (d∈{1,4,5,10,11}) exact & overflow-free")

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
    print("PROVED [Exhaustive ∀x∈[0,255]] AES zero-table GF(2^8) S-box == FIPS 197 canonical S-box")


def prove_ghash_2clmul_all_2_to_256() -> None:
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

    for i in range(128):
        ei = 1 << i
        for j in range(128):
            ej = 1 << j
            assert ghash_clmul(ei, ej) == ghash_ref(ei, ej), f"basis mismatch ({i}, {j})"
    print("PROVED [GF(2)-Bilinear Basis ∀(X,H)∈GF(2^128)^2 = 2^256 pairs] 2-CLMUL Karatsuba GHASH == NIST SP 800-38D")


if __name__ == "__main__":
    z3 = shutil.which("z3")
    if not z3:
        sys.exit("FAIL: z3 not found on PATH")
    smt_files = sorted(FORMAL_DIR.glob("*.smt2"))
    assert smt_files, "No .smt2 specifications found in docs/formal/"
    for smt_file in smt_files:
        run_smt_file(z3, smt_file)
    run_negative_mutants(z3, smt_files)
    prove_mlkem_compress_and_aes_sbox()
    prove_ghash_2clmul_all_2_to_256()
    print(f"\nALL {len(smt_files)} SMT-LIB2 SPECS (sat-witness + UNSAT + {len(smt_files)} mutants) + 3 ALGEBRAIC PROOFS VERIFIED!")
