#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HARNESS="$ROOT/Tests/FormalCBMC/cbmc_crypto_harnesses.c"

if ! command -v cbmc >/dev/null 2>&1; then
    echo "FAIL: cbmc not found on PATH" >&2
    exit 1
fi

INCLUDES=(
    "-I$ROOT/Sources/CAemiCPU/include"
    "-I$ROOT/Sources/CAemiKernels/include"
    "-I$ROOT/Sources/CAemiMLKEM/include"
    "-I$ROOT/Sources/CAemiMLKEM"
    "-I$ROOT/Sources/CAemiAEAD/include"
    "-I$ROOT/Sources/CAemiAEAD"
)

COMMON_FLAGS=(
    --bounds-check
    --pointer-check
    --div-by-zero-check
    --signed-overflow-check
    --undefined-shift-check
    --unwinding-assertions
)

run_harness() {
    local fn="$1"
    shift
    echo "==> CBMC verifying $fn directly on C source..."
    cbmc "$HARNESS" "${INCLUDES[@]}" "${COMMON_FLAGS[@]}" --function "$fn" "$@" >/tmp/aemi-cbmc-"$fn".log 2>&1 || {
        tail -40 /tmp/aemi-cbmc-"$fn".log
        echo "FAIL [CBMC] $fn" >&2
        exit 1
    }
    echo "PROVED [CBMC direct C verification] $fn (VERIFICATION SUCCESSFUL)"
}

run_harness harness_mlkem_mont_reduce
run_harness harness_mlkem_barrett_and_csubq
run_harness harness_ct_primitives --unwind 6
run_harness harness_aes_sbox --unwind 10
run_harness harness_poly1305_finish --unwind 18
run_harness harness_aead_length_guards --unwind 4
run_harness harness_mlkem_frombytes_checked --unwind 386
run_harness harness_mlkem_compress_all --unwind 260
run_harness harness_poly1305_blocks --unsigned-overflow-check --unwind 34
run_harness harness_mlkem_decaps_selector --unwind 10

echo ""
echo "ALL 10 DIRECT C-SOURCE CBMC PROOFS VERIFIED!"
