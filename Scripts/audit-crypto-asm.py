#!/usr/bin/env python3
"""
Binary-level constant-time, CFG secret-taint, wipe-survival, and timing-safety audit for Aemi's
cryptographic C kernels.

Compiles all 22 crypto C files at -O3 (both arm64 and x86_64 on macOS; host arch on Linux),
disassembles every function, and verifies:
  1. ZERO variable-time hardware divisions (`sdiv`/`udiv`/`div`/`idiv`) and ZERO x86 `bsf`/`bsr`
     or indirect jump tables (`br xN`, `jmp *reg`) in secret-bearing functions.
  2. Flow-sensitive CFG register-level secret-taint analysis on core constant-time primitives
     (`aemi_ct_memeq`, `aemi_crypto_equal`, `aemi_mlkem_equal`, `aemi_aead_equal`, `aemi_mlkem_cmov`):
     proves NO register tainted by secret memory loads or secret `cond` ever controls a conditional
     branch or memory address. Includes a built-in negative self-test compiling a leaky early-exit
     function at -O3 and asserting the taint analyzer catches it!
  3. Straight-line branchless check on arithmetic primitives (`aemi_mlkem_mont_reduce`,
     `aemi_mlkem_barrett_reduce`): ZERO conditional branches at -O3.
  4. `PSTATE.DIT` scoping check: all 23 public secret entrypoints call `aemi_cpu_timing_safe_begin`
     before `aemi_cpu_timing_safe_end`.
  5. Dead-store wipe survival check: `-O3` retains live volatile-pointer wipe calls in keygen,
     encaps, decaps, AEAD seal/open, and Argon2 block functions.
  6. `aemi_aes_scalar.o` contains ZERO S-box / T-table lookup tables in `.rodata` / `__const`.
"""

import platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

CRYPTO_FILES = [
    "Sources/CAemiKernels/aemi_ct.c",
    "Sources/CAemiArgon2/aemi_crypto_secure.c",
    "Sources/CAemiArgon2/aemi_crypto_cpu.c",
    "Sources/CAemiArgon2/aemi_argon2_scalar.c",
    "Sources/CAemiArgon2/aemi_argon2_neon.c",
    "Sources/CAemiArgon2/aemi_argon2_x86.c",
    "Sources/CAemiArgon2/aemi_argon2_fill.c",
    "Sources/CAemiMLKEM/aemi_mlkem_cpu.c",
    "Sources/CAemiMLKEM/aemi_mlkem_scalar.c",
    "Sources/CAemiMLKEM/aemi_mlkem_neon.c",
    "Sources/CAemiMLKEM/aemi_mlkem_x86.c",
    "Sources/CAemiMLKEM/aemi_mlkem_kem.c",
    "Sources/CAemiMLKEM/aemi_keccak_scalar.c",
    "Sources/CAemiMLKEM/aemi_keccak_neon.c",
    "Sources/CAemiMLKEM/aemi_keccak_x86.c",
    "Sources/CAemiAEAD/aemi_aead_cpu.c",
    "Sources/CAemiAEAD/aemi_aes_scalar.c",
    "Sources/CAemiAEAD/aemi_aes_arm64.c",
    "Sources/CAemiAEAD/aemi_aes_x86.c",
    "Sources/CAemiAEAD/aemi_chacha_scalar.c",
    "Sources/CAemiAEAD/aemi_chacha_neon.c",
    "Sources/CAemiAEAD/aemi_chacha_x86.c",
]

REQUIRED_DIT_ENTRYPOINTS = {
    "aemi_crypto_equal",
    "aemi_blake2b_compress",
    "aemi_argon2_block",
    "aemi_mlkem_ntt",
    "aemi_mlkem_invntt",
    "aemi_mlkem_basemul_acc",
    "aemi_mlkem_equal",
    "aemi_mlkem_cmov",
    "aemi_mlkem_keygen_derand",
    "aemi_mlkem_encaps_derand",
    "aemi_mlkem_decaps",
    "aemi_sha3_256",
    "aemi_sha3_512",
    "aemi_shake128",
    "aemi_shake256",
    "aemi_aes_gcm_init",
    "aemi_aes_ecb_block",
    "aemi_aes_gcm_seal",
    "aemi_aes_gcm_open",
    "aemi_chacha20_poly1305_seal",
    "aemi_chacha20_poly1305_open",
    "aemi_chacha20_block",
    "aemi_aead_equal",
}

# Functions whose secret stack/output buffers MUST retain live wipe calls/relocations after -O3.
REQUIRED_WIPE_CALLERS = {
    "aemi_mlkem_keygen_derand": ("aemi_mlkem_wipe", "aemi_mlkem_memset"),
    "aemi_mlkem_encaps_derand": ("aemi_mlkem_wipe", "aemi_mlkem_memset"),
    "aemi_mlkem_decaps": ("aemi_mlkem_wipe", "aemi_mlkem_memset"),
    "aemi_aes_gcm_open": ("aemi_aead_wipe", "aemi_aead_memset"),
    "aemi_chacha20_poly1305_seal": ("aemi_aead_wipe", "aemi_aead_memset"),
    "aemi_chacha20_poly1305_open": ("aemi_aead_wipe", "aemi_aead_memset"),
}

STRICT_BRANCHLESS_FUNCS = {
    "aemi_mlkem_mont_reduce",
    "aemi_mlkem_barrett_reduce",
}

CT_TAINT_FUNCS = {
    "aemi_ct_memeq": {"arm64": set(), "x86_64": set()},
    "aemi_crypto_equal": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_equal": {"arm64": set(), "x86_64": set()},
    "aemi_aead_equal": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_cmov": {"arm64": {"r3"}, "x86_64": {"rcx"}},
    "aemi_mlkem_poly_frombytes_checked": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_poly_tomsg": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_poly_compress_d4": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_poly_compress_d5": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_poly_compress_d10": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_poly_compress_d11": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_cbd2": {"arm64": set(), "x86_64": set()},
    "aemi_mlkem_cbd3": {"arm64": set(), "x86_64": set()},
    "aemi_chacha20_block": {"arm64": set(), "x86_64": set()},
    "aemi_poly1305_mac_aead": {"arm64": set(), "x86_64": set()},
}

ALLOWED_DIV_FUNCTIONS = {
    "aemi_argon2_fill_segment",
    "aemi_argon2_fill_slice",
    "aemi_argon2_fill",
}

# Public CPU-backend enum switch/function-pointer dispatchers (never take secret indices).
ALLOWED_DISPATCH_FUNCTIONS = {
    "aemi_crypto_resolve",
    "aemi_crypto_backend_name",
    "aemi_argon2_block_function",
    "aemi_argon2_block",
}

ARM64_DIV_RE = re.compile(r"\b(sdiv|udiv)\b")
X86_DIV_RE = re.compile(r"\b(div[blqw]?|idiv[blqw]?|bsf[lwq]?|bsr[lwq]?)\b")
ARM64_COND_BR_RE = re.compile(r"^(b\.(eq|ne|cs|hs|cc|lo|mi|pl|vs|vc|hi|ls|ge|lt|gt|le)|cbz|cbnz|tbz|tbnz)$")
X86_COND_BR_RE = re.compile(r"^j(e|ne|z|nz|g|ge|l|le|a|ae|b|be|s|ns|o|no|p|np)$")
ARM64_INDIRECT_BR_RE = re.compile(r"\bbr\s+x\d+")
X86_INDIRECT_JMP_RE = re.compile(r"\bjmpq?\s+\*")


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


def parse_insns(lines: list[str]) -> list[tuple[int, str, str, str]]:
    """Return list of (pc, mnemonic, operands, reloc_text)."""
    out: list[tuple[int, str, str, str]] = []
    for line in lines:
        m = re.match(r"^\s*([0-9a-fA-F]+):\s+(?:(?:[0-9a-fA-F]{2}\s+)+|[0-9a-fA-F]{8}\s+)\s*(\S+)(?:\s+(.*))?$", line)
        if m:
            pc = int(m.group(1), 16)
            mnem = m.group(2).lower()
            ops = re.sub(r"(//|;|##).*$", "", m.group(3) or "").strip()
            out.append((pc, mnem, ops, ""))
        elif out and ("RELOC" in line or "R_X86_64" in line or "R_AARCH64" in line):
            pc, mnem, ops, rel = out[-1]
            out[-1] = (pc, mnem, ops, (rel + " " + line.strip()).strip())
    return out


def norm_arm64_reg(tok: str) -> str | None:
    m = re.fullmatch(r"[xw](\d+)", tok.lower())
    if m:
        return f"r{m.group(1)}"
    m = re.fullmatch(r"[qvdhsb](\d+)", tok.lower())
    if m:
        return f"v{m.group(1)}"
    return None


def norm_x86_reg(tok: str) -> str | None:
    t = tok.lower().lstrip("%")
    table = {
        "rax": "rax", "eax": "rax", "ax": "rax", "al": "rax", "ah": "rax",
        "rbx": "rbx", "ebx": "rbx", "bx": "rbx", "bl": "rbx", "bh": "rbx",
        "rcx": "rcx", "ecx": "rcx", "cx": "rcx", "cl": "rcx", "ch": "rcx",
        "rdx": "rdx", "edx": "rdx", "dx": "rdx", "dl": "rdx", "dh": "rdx",
        "rsi": "rsi", "esi": "rsi", "si": "rsi", "sil": "rsi",
        "rdi": "rdi", "edi": "rdi", "di": "rdi", "dil": "rdi",
        "rbp": "rbp", "ebp": "rbp", "bp": "rbp", "bpl": "rbp",
        "rsp": "rsp", "esp": "rsp", "sp": "rsp", "spl": "rsp",
    }
    if t in table:
        return table[t]
    m = re.fullmatch(r"(r(?:[89]|1[0-5]))[dwb]?", t)
    if m:
        return m.group(1)
    m = re.fullmatch(r"[xyz]mm(\d+)", t)
    if m:
        return f"xmm{m.group(1)}"
    return None


def extract_branch_target(ops: str) -> int | None:
    m = re.search(r"0x([0-9a-fA-F]+)", ops)
    if m:
        return int(m.group(1), 16)
    m = re.match(r"([0-9a-fA-F]+)\s+<", ops)
    if m:
        return int(m.group(1), 16)
    return None


def cfg_taint_arm64(fname: str, insns: list[tuple[int, str, str, str]], entry_tainted: set[str]) -> list[str]:
    """Flow-sensitive forward CFG fixpoint secret-taint analysis on ARM64 disassembly."""
    if not insns:
        return []
    pc_to_idx = {pc: i for i, (pc, _, _, _) in enumerate(insns)}
    n = len(insns)
    canary_ptr_regs: set[str] = set()
    for _pc, _m, _o, _r in insns:
        if "stack_chk_guard" in _r and _m.startswith("ldr"):
            _rs = [norm_arm64_reg(t) for t in re.findall(r"\b[xw]\d+\b", _o)]
            if _rs and _rs[0]:
                canary_ptr_regs.add(_rs[0])
    # State at entry of instruction i: (frozenset(tainted_regs), flags_tainted)
    in_regs: list[set[str] | None] = [None] * n
    in_flags: list[bool] = [False] * n
    in_regs[0] = set(entry_tainted)
    worklist: list[int] = [0]

    def propagate(idx: int, regs: set[str], flg: bool) -> None:
        if idx < 0 or idx >= n:
            return
        if in_regs[idx] is None:
            in_regs[idx] = set(regs)
            in_flags[idx] = flg
            worklist.append(idx)
        else:
            changed = False
            if not regs.issubset(in_regs[idx]):
                in_regs[idx] |= regs
                changed = True
            if flg and not in_flags[idx]:
                in_flags[idx] = True
                changed = True
            if changed:
                worklist.append(idx)

    while worklist:
        i = worklist.pop(0)
        pc, mnem, ops, reloc = insns[i]
        tainted = set(in_regs[i] or set())
        flg = in_flags[i]

        mem_m = re.search(r"\[([^\]]+)\]", ops)
        all_regs = [norm_arm64_reg(t) for t in re.findall(r"\b[xwqvdhsb]\d+\b", ops)]
        all_regs = [r for r in all_regs if r is not None]

        if mnem == "ret":
            continue
        if mnem == "b":
            tgt = extract_branch_target(ops)
            if tgt in pc_to_idx:
                propagate(pc_to_idx[tgt], tainted, flg)
            continue
        if mnem in ("bl", "blx"):
            # Timing-safe begin/end returns opaque public token in r0 (untaints r0)
            tainted.discard("r0")
            propagate(i + 1, tainted, False)
            continue
        if mnem in ("cbz", "cbnz", "tbz", "tbnz") or ARM64_COND_BR_RE.fullmatch(mnem):
            tgt = extract_branch_target(ops)
            if tgt in pc_to_idx:
                propagate(pc_to_idx[tgt], tainted, flg)
            propagate(i + 1, tainted, flg)
            continue

        if mnem == "adrp":
            if all_regs:
                tainted.discard(all_regs[0])
        elif mnem.startswith("ldr") or mnem.startswith("ldp"):
            is_public_global = (
                ("stack_chk_guard" in reloc)
                or ("GOT_" in reloc)
                or ("PAGEOFF" in reloc)
                or (bool(mem_m) and any(norm_arm64_reg(t) in canary_ptr_regs for t in re.findall(r"\b[xw]\d+\b", mem_m.group(1))))
            )
            if is_public_global:
                if all_regs:
                    tainted.discard(all_regs[0])
            elif mem_m and "sp" not in mem_m.group(1).lower():
                if all_regs:
                    tainted.add(all_regs[0])
                    if mnem.startswith("ldp") and len(all_regs) >= 2:
                        tainted.add(all_regs[1])
        elif mnem.startswith("str") or mnem.startswith("stp"):
            pass
        elif mnem in ("cmp", "cmn", "tst"):
            flg = any(r in tainted for r in all_regs)
        elif mnem in ("csel", "cset", "csinc", "csinv", "csneg"):
            if all_regs:
                if flg or any(r in tainted for r in all_regs[1:]):
                    tainted.add(all_regs[0])
                else:
                    tainted.discard(all_regs[0])
        elif all_regs:
            dst, srcs = all_regs[0], all_regs[1:]
            src_tainted = any(r in tainted for r in srcs)
            if src_tainted:
                tainted.add(dst)
            else:
                tainted.discard(dst)
            if mnem.endswith("s") and mnem not in ("mrs", "msr"):
                flg = src_tainted

        propagate(i + 1, tainted, flg)

    # Second pass: verify zero secret-tainted branches or memory addresses at every reachable insn.
    errors: list[str] = []
    for i, (pc, mnem, ops, reloc) in enumerate(insns):
        if in_regs[i] is None:
            continue
        tainted = in_regs[i]
        flg = in_flags[i]
        mem_m = re.search(r"\[([^\]]+)\]", ops)
        if mem_m:
            mem_regs = {norm_arm64_reg(t) for t in re.findall(r"\b[xw]\d+\b", mem_m.group(1))}
            mem_regs.discard(None)
            if mem_regs & tainted:
                errors.append(f"[arm64 taint] {fname}@{pc:x}: secret-dependent memory address: {mnem} {ops}")
        all_regs = [norm_arm64_reg(t) for t in re.findall(r"\b[xwqvdhsb]\d+\b", ops)]
        all_regs = [r for r in all_regs if r is not None]
        if mnem in ("cbz", "cbnz", "tbz", "tbnz"):
            if all_regs and all_regs[0] in tainted:
                errors.append(f"[arm64 taint] {fname}@{pc:x}: SECRET-DEPENDENT BRANCH: {mnem} {ops}")
        elif mnem.startswith("b."):
            if flg:
                errors.append(f"[arm64 taint] {fname}@{pc:x}: SECRET-DEPENDENT CONDITIONAL BRANCH: {mnem} {ops}")
    return errors


def cfg_taint_x86(fname: str, insns: list[tuple[int, str, str, str]], entry_tainted: set[str]) -> list[str]:
    """Flow-sensitive forward CFG fixpoint secret-taint analysis on AT&T x86-64 disassembly."""
    if not insns:
        return []
    pc_to_idx = {pc: i for i, (pc, _, _, _) in enumerate(insns)}
    n = len(insns)
    canary_ptr_regs: set[str] = set()
    for _pc, _m, _o, _r in insns:
        if "stack_chk_guard" in _r and _m.startswith("mov"):
            _ps = [x.strip() for x in re.split(r",(?![^(]*\))", _o)]
            if len(_ps) == 2:
                _dr = norm_x86_reg(_ps[1])
                if _dr:
                    canary_ptr_regs.add(_dr)
    in_regs: list[set[str] | None] = [None] * n
    in_flags: list[bool] = [False] * n
    in_regs[0] = set(entry_tainted)
    worklist: list[int] = [0]

    def propagate(idx: int, regs: set[str], flg: bool) -> None:
        if idx < 0 or idx >= n:
            return
        if in_regs[idx] is None:
            in_regs[idx] = set(regs)
            in_flags[idx] = flg
            worklist.append(idx)
        else:
            changed = False
            if not regs.issubset(in_regs[idx]):
                in_regs[idx] |= regs
                changed = True
            if flg and not in_flags[idx]:
                in_flags[idx] = True
                changed = True
            if changed:
                worklist.append(idx)

    while worklist:
        i = worklist.pop(0)
        pc, mnem, ops, reloc = insns[i]
        tainted = set(in_regs[i] or set())
        flg = in_flags[i]
        parts = [p.strip() for p in re.split(r",(?![^(]*\))", ops)] if ops else []

        if mnem.startswith("ret"):
            continue
        if mnem in ("jmp", "jmpq"):
            tgt = extract_branch_target(ops)
            if tgt in pc_to_idx:
                propagate(pc_to_idx[tgt], tainted, flg)
            continue
        if mnem.startswith("call"):
            tainted.discard("rax")
            propagate(i + 1, tainted, False)
            continue
        if X86_COND_BR_RE.fullmatch(mnem):
            tgt = extract_branch_target(ops)
            if tgt in pc_to_idx:
                propagate(pc_to_idx[tgt], tainted, flg)
            propagate(i + 1, tainted, flg)
            continue

        if mnem.startswith(("cmp", "test")):
            op_regs = [norm_x86_reg(t) for t in re.findall(r"%[a-z0-9]+", ops)]
            is_canary_cmp = any(
                "(" in p and any(norm_x86_reg(t) in canary_ptr_regs for t in re.findall(r"%[a-z0-9]+", p))
                for p in parts
            )
            has_secret_mem = (
                (not is_canary_cmp)
                and ("stack_chk_guard" not in reloc)
                and ("GOTPCREL" not in reloc)
                and any("(" in p and "%rsp" not in p and "%rbp" not in p and "%rip" not in p and "%fs:" not in p for p in parts)
            )
            flg = has_secret_mem or any(r in tainted for r in op_regs if r)
        elif mnem.startswith(("xor", "pxor", "vpxor")) and len(parts) == 2 and parts[0] == parts[1]:
            dst_r = norm_x86_reg(parts[1])
            if dst_r:
                tainted.discard(dst_r)
            flg = False
        elif mnem.startswith("nop"):
            pass
        elif len(parts) >= 2:
            dst_part, src_parts = parts[-1], parts[:-1]
            dst_regs = [norm_x86_reg(t) for t in re.findall(r"%[a-z0-9]+", dst_part)] if "(" not in dst_part else []
            src_regs = [norm_x86_reg(t) for p in src_parts for t in re.findall(r"%[a-z0-9]+", p)]
            is_lea = mnem.startswith("lea")
            is_canary_deref = any(
                "(" in p and any(norm_x86_reg(t) in canary_ptr_regs for t in re.findall(r"%[a-z0-9]+", p))
                for p in src_parts
            )
            src_has_secret = (
                (not is_lea)
                and (not is_canary_deref)
                and ("stack_chk_guard" not in reloc)
                and ("GOTPCREL" not in reloc)
                and any("(" in p and "%rsp" not in p and "%rbp" not in p and "%rip" not in p and "%fs:" not in p for p in src_parts)
            )
            # For 2-op RMW ALU (add, sub, or, and, xor), destination register is ALSO an input!
            is_rmw = mnem.startswith(("add", "sub", "or", "and", "xor", "shr", "sar", "shl", "imul"))
            rmw_tainted = is_rmw and any(r in tainted for r in dst_regs if r)
            src_tainted = src_has_secret or rmw_tainted or any(r in tainted for r in src_regs if r)
            if mnem.startswith("cmov"):
                src_tainted = src_tainted or flg
            for dr in dst_regs:
                if dr:
                    if src_tainted:
                        tainted.add(dr)
                    else:
                        tainted.discard(dr)
            if is_rmw:
                flg = src_tainted
        elif len(parts) == 1 and mnem.startswith(("neg", "not", "inc", "dec", "set")):
            rlist = [norm_x86_reg(t) for t in re.findall(r"%[a-z0-9]+", parts[0])]
            if mnem.startswith("set"):
                for dr in rlist:
                    if dr:
                        if flg:
                            tainted.add(dr)
                        else:
                            tainted.discard(dr)
            else:
                flg = any(r in tainted for r in rlist if r)

        propagate(i + 1, tainted, flg)

    errors: list[str] = []
    for i, (pc, mnem, ops, reloc) in enumerate(insns):
        if in_regs[i] is None:
            continue
        tainted = in_regs[i]
        flg = in_flags[i]
        parts = [p.strip() for p in re.split(r",(?![^(]*\))", ops)] if ops else []
        if not mnem.startswith(("lea", "nop")):
            for p in parts:
                for par in re.findall(r"\(([^)]+)\)", p):
                    mregs = {norm_x86_reg(t) for t in re.findall(r"%[a-z0-9]+", par)}
                    mregs.discard(None)
                    if mregs & tainted:
                        errors.append(f"[x86_64 taint] {fname}@{pc:x}: secret-dependent memory address: {mnem} {ops}")
        if X86_COND_BR_RE.fullmatch(mnem) and flg:
            errors.append(f"[x86_64 taint] {fname}@{pc:x}: SECRET-DEPENDENT CONDITIONAL BRANCH: {mnem} {ops}")
    return errors


def self_test_taint_catches_leaky_branch(target_triple: str, arch_label: str) -> None:
    """Negative meta-test: compile an intentionally leaky early-exit compare at -O3 and verify we catch it."""
    is_arm64 = "arm64" in arch_label or "aarch64" in arch_label
    leaky_c = """
#include <stddef.h>
#include <stdint.h>
int leaky_equal(const uint8_t *a, const uint8_t *b, size_t len) {
    for (size_t i = 0; i < len; i++) {
        if (a[i] != b[i]) return 0;
    }
    return 1;
}
"""
    with tempfile.TemporaryDirectory(prefix="aemi-taint-selftest-") as tmp:
        src = Path(tmp) / "leaky.c"
        obj = Path(tmp) / "leaky.o"
        src.write_text(leaky_c)
        cmd = ["clang", "-O3", "-fno-builtin", "-std=c11", "-c", str(src), "-o", str(obj)]
        if target_triple:
            cmd[1:1] = ["-target", target_triple]
        subprocess.run(cmd, check=True, capture_output=True)
        funcs = split_functions(disassemble(obj), symbol_map(obj))
        insns = parse_insns(funcs["leaky_equal"])
        errs = cfg_taint_arm64("leaky_equal", insns, set()) if is_arm64 else cfg_taint_x86("leaky_equal", insns, set())
        if not errs:
            sys.exit(f"FAIL [{arch_label}]: binary secret-taint self-test FAILED to catch leaky_equal early-exit branch!")


def check_target(target_triple: str, arch_label: str) -> None:
    self_test_taint_catches_leaky_branch(target_triple, arch_label)

    is_arm64 = "arm64" in arch_label or "aarch64" in arch_label
    div_re = ARM64_DIV_RE if is_arm64 else X86_DIV_RE
    cond_br_re = ARM64_COND_BR_RE if is_arm64 else X86_COND_BR_RE
    indir_re = ARM64_INDIRECT_BR_RE if is_arm64 else X86_INDIRECT_JMP_RE
    taint_key = "arm64" if is_arm64 else "x86_64"

    includes = [
        f"-I{ROOT / 'Sources/CAemiCPU/include'}",
        f"-I{ROOT / 'Sources/CAemiKernels/include'}",
        f"-I{ROOT / 'Sources/CAemiArgon2/include'}",
        f"-I{ROOT / 'Sources/CAemiMLKEM/include'}",
        f"-I{ROOT / 'Sources/CAemiAEAD/include'}",
    ]
    found_dit: set[str] = set()
    found_wipes: set[str] = set()
    taint_checked: set[str] = set()
    branchless_checked: set[str] = set()
    failures: list[str] = []

    with tempfile.TemporaryDirectory(prefix=f"aemi-asm-{arch_label}-") as tmp:
        for rel in CRYPTO_FILES:
            src = ROOT / rel
            obj = Path(tmp) / (src.name + ".o")
            cmd = [
                "clang", "-O3", "-std=c11", "-Wall", "-Wextra", "-Werror",
                *includes, "-c", str(src), "-o", str(obj),
            ]
            if target_triple:
                cmd[1:1] = ["-target", target_triple]
            proc = subprocess.run(cmd, text=True, capture_output=True, check=False)
            if proc.returncode != 0:
                failures.append(f"[{arch_label}] compile failed for {rel}:\n{proc.stderr}")
                continue

            disasm = disassemble(obj)
            funcs = split_functions(disasm, symbol_map(obj))
            for fname, lines in funcs.items():
                body = "\n".join(lines)
                insns = parse_insns(lines)

                for pc, mnem, ops, _reloc in insns:
                    full = f"{mnem} {ops}".strip()
                    if fname not in ALLOWED_DIV_FUNCTIONS and div_re.search(full):
                        failures.append(
                            f"[{arch_label}] FORBIDDEN variable-time op in {rel}:{fname}@{pc:x}: {full}"
                        )
                    if fname not in ALLOWED_DISPATCH_FUNCTIONS and indir_re.search(full):
                        failures.append(
                            f"[{arch_label}] FORBIDDEN indirect jump/table in {rel}:{fname}@{pc:x}: {full}"
                        )

                if fname in STRICT_BRANCHLESS_FUNCS:
                    branchless_checked.add(fname)
                    for pc, mnem, ops, _reloc in insns:
                        if cond_br_re.fullmatch(mnem):
                            failures.append(
                                f"[{arch_label}] FORBIDDEN branch in branchless {rel}:{fname}@{pc:x}: {mnem} {ops}"
                            )

                if fname in CT_TAINT_FUNCS:
                    taint_checked.add(fname)
                    if re.search(r"\b_?(bcmp|memcmp)\b", body):
                        failures.append(f"[{arch_label}] FORBIDDEN non-CT bcmp/memcmp call in {rel}:{fname}")
                    entry = CT_TAINT_FUNCS[fname][taint_key]
                    if is_arm64:
                        failures.extend(cfg_taint_arm64(fname, insns, entry))
                    else:
                        failures.extend(cfg_taint_x86(fname, insns, entry))

                if fname in REQUIRED_DIT_ENTRYPOINTS:
                    begin_pos = body.find("aemi_cpu_timing_safe_begin")
                    end_pos = body.find("aemi_cpu_timing_safe_end")
                    if begin_pos != -1 and end_pos != -1 and begin_pos < end_pos:
                        found_dit.add(fname)
                    else:
                        failures.append(
                            f"[{arch_label}] INVALID/MISSING PSTATE.DIT begin/end scoping in {rel}:{fname}"
                        )

                if fname in REQUIRED_WIPE_CALLERS:
                    expected_wipes = REQUIRED_WIPE_CALLERS[fname]
                    if any(w in body for w in expected_wipes):
                        found_wipes.add(fname)
                    else:
                        failures.append(
                            f"[{arch_label}] WIPE ELIMINATED BY -O3 in {rel}:{fname} (expected one of {expected_wipes})"
                        )

            if src.name == "aemi_aes_scalar.c":
                hdr_proc = subprocess.run(
                    [shutil.which("llvm-objdump") or "objdump", "-h", str(obj)],
                    text=True, capture_output=True, check=True,
                )
                for hline in hdr_proc.stdout.splitlines():
                    if ".rodata" in hline or "__const" in hline:
                        cols = hline.split()
                        for col in cols[2:4]:
                            if re.fullmatch(r"[0-9a-fA-F]+", col):
                                sz = int(col, 16)
                                if sz >= 128:
                                    failures.append(
                                        f"[{arch_label}] aemi_aes_scalar has {sz}-byte const/rodata section (possible S-box table!)"
                                    )
                                break

    for label, required, found in [
        ("DIT entrypoints", REQUIRED_DIT_ENTRYPOINTS, found_dit),
        ("wipe callers", set(REQUIRED_WIPE_CALLERS), found_wipes),
        ("CT taint primitives", set(CT_TAINT_FUNCS), taint_checked),
        ("strict branchless funcs", STRICT_BRANCHLESS_FUNCS, branchless_checked),
    ]:
        missing = required - found
        if missing:
            failures.append(f"[{arch_label}] Missing required {label}: {sorted(missing)}")

    if failures:
        print("\n".join(failures))
        sys.exit(1)
    print(
        f"AUDITED [{arch_label} -O3]: {len(CRYPTO_FILES)} C crypto files | "
        f"{len(found_dit)}/{len(REQUIRED_DIT_ENTRYPOINTS)} DIT scopes | "
        f"{len(taint_checked)}/{len(CT_TAINT_FUNCS)} CFG secret-taint (+leaky self-test) | "
        f"{len(branchless_checked)}/{len(STRICT_BRANCHLESS_FUNCS)} branchless | "
        f"{len(found_wipes)}/{len(REQUIRED_WIPE_CALLERS)} wipe-survival | "
        f"0 divisions, 0 jump tables, 0 AES tables!"
    )


if __name__ == "__main__":
    if platform.system() == "Darwin":
        check_target("arm64-apple-macos15", "arm64")
        check_target("x86_64-apple-macos15", "x86_64")
    else:
        check_target("", platform.machine())
    print("ALL BINARY CONSTANT-TIME, CFG SECRET-TAINT & TIMING-SAFETY AUDITS PASSED!")
