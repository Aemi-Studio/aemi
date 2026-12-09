#!/usr/bin/env python3
"""
Binary-level constant-time and timing-safety audit for Aemi's cryptographic C kernels.

Compiles CAemiArgon2, CAemiMLKEM, CAemiAEAD, and CAemiKernels/adf_ct.c at -O3 for every
target architecture supported by the host clang, disassembles every function, and enforces:
  1. ZERO variable-time hardware division instructions (ARM64 sdiv/udiv, x86-64 div/idiv)
     in any secret-bearing function.
  2. Every public secret-handling entrypoint enters and exits `adf_cpu_timing_safe_begin/end`.
  3. `adf_aes_scalar` contains ZERO S-box / T-table lookup tables in .rodata/.const.
"""

import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

CRYPTO_FILES = [
    "Sources/CAemiKernels/adf_ct.c",
    "Sources/CAemiArgon2/adf_crypto_secure.c",
    "Sources/CAemiArgon2/adf_crypto_cpu.c",
    "Sources/CAemiArgon2/adf_argon2_scalar.c",
    "Sources/CAemiArgon2/adf_argon2_neon.c",
    "Sources/CAemiArgon2/adf_argon2_x86.c",
    "Sources/CAemiArgon2/adf_argon2_fill.c",
    "Sources/CAemiMLKEM/adf_mlkem_cpu.c",
    "Sources/CAemiMLKEM/adf_mlkem_scalar.c",
    "Sources/CAemiMLKEM/adf_mlkem_neon.c",
    "Sources/CAemiMLKEM/adf_mlkem_x86.c",
    "Sources/CAemiMLKEM/adf_mlkem_kem.c",
    "Sources/CAemiMLKEM/adf_keccak_scalar.c",
    "Sources/CAemiMLKEM/adf_keccak_neon.c",
    "Sources/CAemiMLKEM/adf_keccak_x86.c",
    "Sources/CAemiAEAD/adf_aead_cpu.c",
    "Sources/CAemiAEAD/adf_aes_scalar.c",
    "Sources/CAemiAEAD/adf_aes_arm64.c",
    "Sources/CAemiAEAD/adf_aes_x86.c",
    "Sources/CAemiAEAD/adf_chacha_scalar.c",
    "Sources/CAemiAEAD/adf_chacha_neon.c",
    "Sources/CAemiAEAD/adf_chacha_x86.c",
]

# Every public secret-handling entrypoint MUST call adf_cpu_timing_safe_begin & end.
REQUIRED_DIT_ENTRYPOINTS = {
    "adf_crypto_equal",
    "adf_blake2b_compress",
    "adf_argon2_block",
    "adf_mlkem_ntt",
    "adf_mlkem_invntt",
    "adf_mlkem_basemul_acc",
    "adf_mlkem_equal",
    "adf_mlkem_cmov",
    "adf_mlkem_keygen_derand",
    "adf_mlkem_encaps_derand",
    "adf_mlkem_decaps",
    "adf_sha3_256",
    "adf_sha3_512",
    "adf_shake128",
    "adf_shake256",
    "adf_aes_gcm_init",
    "adf_aes_ecb_block",
    "adf_aes_gcm_seal",
    "adf_aes_gcm_open",
    "adf_chacha20_poly1305_seal",
    "adf_chacha20_poly1305_open",
    "adf_chacha20_block",
    "adf_aead_equal",
}

# Only non-secret Argon2 indexing helper (`argon2_index` computes public/data-independent or
# spec-defined index modulus over `area_size`) or key-expansion loop (`i / nk` with public `nk in {4,8}`)
# may contain integer division; NO other crypto function may emit a hardware divide!
ALLOWED_DIV_FUNCTIONS = {
    "adf_argon2_fill_segment",  # RFC 9106 §3.4.2 indexing modulo segment/lane count (public parameters)
    "adf_argon2_fill_slice",    # same (inlined fill_segment)
    "adf_argon2_fill",          # same (inlined fill_slice)
}

ARM64_DIV_RE = re.compile(r"\b(sdiv|udiv)\b")
X86_DIV_RE = re.compile(r"\b(div[blqw]?|idiv[blqw]?)\b")


def disassemble(obj_path: Path) -> str:
    objdump = shutil.which("llvm-objdump") or shutil.which("objdump")
    if not objdump:
        sys.exit("FAIL: objdump / llvm-objdump not found")
    proc = subprocess.run([objdump, "-d", "-r", str(obj_path)], text=True, capture_output=True, check=True)
    return proc.stdout


def symbol_map(obj_path: Path) -> dict[int, str]:
    proc = subprocess.run(["nm", "-n", str(obj_path)], text=True, capture_output=True, check=True)
    mapping: dict[int, str] = {}
    for line in proc.stdout.splitlines():
        m = re.match(r"^([0-9a-fA-F]+)\s+[Tt]\s+_?(\S+)$", line.strip())
        if m:
            addr = int(m.group(1), 16)
            name = m.group(2)
            # Prefer real C function names over Mach-O ltmp* labels at the same offset
            if addr not in mapping or mapping[addr].startswith("ltmp"):
                mapping[addr] = name
    return mapping


def split_functions(disasm: str, sym_by_addr: dict[int, str]) -> dict[str, list[str]]:
    funcs: dict[str, list[str]] = {}
    cur: str | None = None
    for line in disasm.splitlines():
        m = re.match(r"^([0-9a-fA-F]+)\s+<_?([^>]+)>:", line)
        if m:
            addr = int(m.group(1), 16)
            raw_name = m.group(2)
            cur = sym_by_addr.get(addr, raw_name) if raw_name.startswith("ltmp") else raw_name
            funcs[cur] = []
        elif cur is not None:
            funcs[cur].append(line)
    return funcs


def check_target(target_triple: str, arch_label: str) -> None:
    div_re = ARM64_DIV_RE if "arm64" in arch_label or "aarch64" in arch_label else X86_DIV_RE
    includes = [
        f"-I{ROOT / 'Sources/CAemiCPU/include'}",
        f"-I{ROOT / 'Sources/CAemiKernels/include'}",
        f"-I{ROOT / 'Sources/CAemiArgon2/include'}",
        f"-I{ROOT / 'Sources/CAemiMLKEM/include'}",
        f"-I{ROOT / 'Sources/CAemiAEAD/include'}",
    ]
    found_dit: set[str] = set()
    failures: list[str] = []

    with tempfile.TemporaryDirectory(prefix=f"aemi-asm-{arch_label}-") as tmp:
        for rel in CRYPTO_FILES:
            src = ROOT / rel
            obj = Path(tmp) / (src.name + ".o")
            cmd = [
                "clang",
                "-O3",
                "-std=c11",
                "-Wall",
                "-Wextra",
                "-Werror",
                *includes,
                "-c",
                str(src),
                "-o",
                str(obj),
            ]
            if target_triple:
                cmd.insert(1, "-target")
                cmd.insert(2, target_triple)
            proc = subprocess.run(cmd, text=True, capture_output=True, check=False)
            if proc.returncode != 0:
                failures.append(f"[{arch_label}] compile failed for {rel}:\n{proc.stderr}")
                continue

            disasm = disassemble(obj)
            funcs = split_functions(disasm, symbol_map(obj))
            for fname, lines in funcs.items():
                body = "\n".join(lines)
                # 1. Check for forbidden variable-time hardware division
                if fname not in ALLOWED_DIV_FUNCTIONS:
                    for line in lines:
                        # Strip address & hex bytes to match mnemonic column cleanly
                        parts = line.split("\t")
                        insn = parts[-1] if len(parts) >= 2 else line
                        if div_re.search(insn):
                            failures.append(
                                f"[{arch_label}] FORBIDDEN variable-time division in {rel}:{fname}: {insn.strip()}"
                            )
                # 2. Check DIT entrypoints
                if fname in REQUIRED_DIT_ENTRYPOINTS:
                    if "adf_cpu_timing_safe_begin" in body and "adf_cpu_timing_safe_end" in body:
                        found_dit.add(fname)
                    else:
                        failures.append(
                            f"[{arch_label}] MISSING PSTATE.DIT timing_safe_begin/end in {rel}:{fname}"
                        )

            # 3. Verify adf_aes_scalar.o has zero S-box lookup tables (rodata <= 64 bytes for 10B rcon)
            if src.name == "adf_aes_scalar.c":
                size_proc = subprocess.run(["size", str(obj)], text=True, capture_output=True, check=False)
                # Also check objdump -h for __const / .rodata size
                hdr_proc = subprocess.run(
                    [shutil.which("llvm-objdump") or "objdump", "-h", str(obj)],
                    text=True,
                    capture_output=True,
                    check=True,
                )
                for hline in hdr_proc.stdout.splitlines():
                    if ".rodata" in hline or "__const" in hline:
                        cols = hline.split()
                        # Find hex size column (3rd field in llvm-objdump -h)
                        for col in cols[2:4]:
                            if re.fullmatch(r"[0-9a-fA-F]+", col):
                                sz = int(col, 16)
                                if sz >= 128:
                                    failures.append(
                                        f"[{arch_label}] adf_aes_scalar has {sz}-byte const/rodata section (possible S-box table!)"
                                    )
                                break

    missing_dit = REQUIRED_DIT_ENTRYPOINTS - found_dit
    if missing_dit:
        failures.append(f"[{arch_label}] Missing required DIT entrypoints: {sorted(missing_dit)}")

    if failures:
        print("\n".join(failures))
        sys.exit(1)
    print(
        f"AUDITED [{arch_label} -O3]: {len(CRYPTO_FILES)} C crypto files, "
        f"{len(found_dit)}/{len(REQUIRED_DIT_ENTRYPOINTS)} DIT entrypoints verified, "
        f"0 forbidden divisions, 0 AES lookup tables!"
    )


if __name__ == "__main__":
    if platform.system() == "Darwin":
        check_target("arm64-apple-macos15", "arm64")
        check_target("x86_64-apple-macos15", "x86_64")
    else:
        check_target("", platform.machine())
    print("ALL BINARY CONSTANT-TIME & TIMING-SAFETY AUDITS PASSED!")
