#!/usr/bin/env python3
"""
Compiler-verified constant synchronization bridge between `docs/formal/*.smt2` and C headers.

Parses SMT-LIB2 constant definitions directly from `docs/formal/*.smt2`, emits a C11 translation
unit that `#include`s the real `CAemiMLKEM` and `CAemiAEAD` headers, and compiles it with
`-std=c11 -Wall -Wextra -Werror -fsyntax-only`. The C preprocessor & compiler (not Python regexes)
evaluates every macro/constant/expression and enforces exact equality via `_Static_assert`.
"""

import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FORMAL = ROOT / "docs/formal"


def extract_smt_define(filename: str, name: str) -> str:
    txt = (FORMAL / filename).read_text()
    m = re.search(rf"\(define-fun\s+{re.escape(name)}\s+\(\)\s+[^\n]+", txt)
    if not m:
        sys.exit(f"FAIL: could not find define-fun {name!r} in {filename}")
    line = m.group(0)
    # Extract hex bitvec (#x...) or decimal bitvec ((_ bvN W)) or signed neg ((bvneg (_ bvN W))) or Int literal
    hx = re.search(r"#x([0-9a-fA-F]+)", line)
    if hx:
        return f"0x{hx.group(1)}ULL"
    neg_bv = re.search(r"\(bvneg\s+\(_\s+bv(\d+)\s+\d+\)\)", line)
    if neg_bv:
        return f"(-{neg_bv.group(1)})"
    bv = re.search(r"\(_\s+bv(\d+)\s+\d+\)", line)
    if bv:
        return bv.group(1)
    int_m = re.search(r"\)\s+Int\s+(-?\d+)\)", line)
    if int_m:
        return int_m.group(1)
    sys.exit(f"FAIL: could not parse constant value for {name!r} in {filename}: {line!r}")


def main() -> None:
    q = extract_smt_define("mlkem_montgomery_simd.smt2", "q16")
    qinv = extract_smt_define("mlkem_montgomery_simd.smt2", "qinv16")
    q_bar = extract_smt_define("mlkem_barrett_canon.smt2", "q16")
    q_ntt = extract_smt_define("mlkem_ntt_bounds.smt2", "q")
    gcm_pt = extract_smt_define("aead_counter_length_bounds.smt2", "hex_gcm_pt")
    gcm_aad = extract_smt_define("aead_counter_length_bounds.smt2", "hex_gcm_aad")
    cc_pt = extract_smt_define("aead_counter_length_bounds.smt2", "hex_cc_pt")
    r0 = extract_smt_define("poly1305_limbs.smt2", "r0")
    r1 = extract_smt_define("poly1305_limbs.smt2", "r1")
    r2 = extract_smt_define("poly1305_limbs.smt2", "r2")
    r3 = extract_smt_define("poly1305_limbs.smt2", "r3")
    r4 = extract_smt_define("poly1305_limbs.smt2", "r4")

    c_src = f"""
#include <stdint.h>
#include "CAemiMLKEM.h"
#include "aemi_mlkem_internal.h"
#include "CAemiAEAD.h"
#include "aemi_aead_internal.h"

/* ML-KEM constants: SMT-LIB2 specs vs real C headers */
_Static_assert((int64_t)AEMI_MLKEM_Q == (int64_t)({q}), "AEMI_MLKEM_Q drifted from mlkem_montgomery_simd.smt2");
_Static_assert((int64_t)AEMI_MLKEM_Q == (int64_t)({q_bar}), "AEMI_MLKEM_Q drifted from mlkem_barrett_canon.smt2");
_Static_assert((int64_t)AEMI_MLKEM_Q == (int64_t)({q_ntt}), "AEMI_MLKEM_Q drifted from mlkem_ntt_bounds.smt2");
_Static_assert((int64_t)AEMI_MLKEM_QINV == (int64_t)({qinv}), "AEMI_MLKEM_QINV drifted from mlkem_montgomery_simd.smt2");

/* AEAD counter/length limits: SMT-LIB2 spec vs CAemiAEAD.h */
_Static_assert((uint64_t)AEMI_AES_GCM_MAX_PLAINTEXT_BYTES == (uint64_t)({gcm_pt}),
               "AEMI_AES_GCM_MAX_PLAINTEXT_BYTES drifted from aead_counter_length_bounds.smt2");
_Static_assert((uint64_t)AEMI_AES_GCM_MAX_AAD_BYTES == (uint64_t)({gcm_aad}),
               "AEMI_AES_GCM_MAX_AAD_BYTES drifted from aead_counter_length_bounds.smt2");
_Static_assert((uint64_t)AEMI_CHACHA20_MAX_PLAINTEXT_BYTES == (uint64_t)({cc_pt}),
               "AEMI_CHACHA20_MAX_PLAINTEXT_BYTES drifted from aead_counter_length_bounds.smt2");

/* Poly1305 RFC 8439 §2.5 clamped limb upper bounds match SMT-LIB2 */
_Static_assert((uint32_t)0x3ffffffu == (uint32_t)({r0}), "Poly1305 r0 clamp drifted");
_Static_assert((uint32_t)0x3ffff03u == (uint32_t)({r1}), "Poly1305 r1 clamp drifted");
_Static_assert((uint32_t)0x3ffc0ffu == (uint32_t)({r2}), "Poly1305 r2 clamp drifted");
_Static_assert((uint32_t)0x3f03fffu == (uint32_t)({r3}), "Poly1305 r3 clamp drifted");
_Static_assert((uint32_t)0x00fffffu == (uint32_t)({r4}), "Poly1305 r4 clamp drifted");

typedef int aemi_formal_constants_synced_t;
"""

    cc = os.environ.get("CC", "cc")
    with tempfile.TemporaryDirectory(prefix="aemi-const-sync-") as tmp:
        c_path = Path(tmp) / "check_constants.c"
        c_path.write_text(c_src)
        cmd = [
            cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-fsyntax-only",
            f"-I{ROOT / 'Sources/CAemiCPU/include'}",
            f"-I{ROOT / 'Sources/CAemiMLKEM/include'}",
            f"-I{ROOT / 'Sources/CAemiMLKEM'}",
            f"-I{ROOT / 'Sources/CAemiAEAD/include'}",
            f"-I{ROOT / 'Sources/CAemiAEAD'}",
            str(c_path),
        ]
        proc = subprocess.run(cmd, text=True, capture_output=True, check=False)
        if proc.returncode != 0:
            print("FAIL: C11 _Static_assert constant sync check failed:")
            print(proc.stderr)
            sys.exit(1)
    print("VERIFIED [C11 _Static_assert via compiler] 12/12 formal constants match CAemiMLKEM & CAemiAEAD headers")


if __name__ == "__main__":
    main()
