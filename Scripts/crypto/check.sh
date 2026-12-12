#!/bin/sh
# Runs CAemiMLKEM and CAemiAEAD parity checks under ASan + UBSan natively and (on Apple Silicon)
# under Rosetta 2 x86-64 (SSE4.1+AES-NI+PCLMUL and AVX2), plus binary constant-time ASM audit.
set -eu
cd "$(dirname "$0")"
AEMI_ROOT=$(cd ../.. && pwd)
OUT="${TMPDIR:-/tmp}/aemi-crypto-check"
CC="${CC:-cc}"
mkdir -p "$OUT"

INCLUDES="-I$AEMI_ROOT/Sources/CAemiCPU/include -I$AEMI_ROOT/Sources/CAemiMLKEM/include -I$AEMI_ROOT/Sources/CAemiAEAD/include"
SOURCES="$AEMI_ROOT/Sources/CAemiCPU/aemi_cpu_features.c $AEMI_ROOT/Sources/CAemiCPU/aemi_cpu_timing.c"
for f in "$AEMI_ROOT"/Sources/CAemiMLKEM/*.c "$AEMI_ROOT"/Sources/CAemiAEAD/*.c; do
    SOURCES="$SOURCES $f"
done

FLAGS="-O2 -std=c11 -Wall -Wextra -Werror $INCLUDES"
SANITIZE="-fsanitize=address,undefined -fno-sanitize-recover=all"
[ -n "${NO_SANITIZE:-}" ] && SANITIZE=""

# shellcheck disable=SC2086
"$CC" $FLAGS ${EXTRA_CFLAGS:-} $SANITIZE -o "$OUT/check-host" kernels-check.c $SOURCES
echo "host ($(uname -m))${SANITIZE:+, ASan+UBSan}:"
"$OUT/check-host"

if [ "$(uname -s)-$(uname -m)" = "Darwin-arm64" ]; then
    # shellcheck disable=SC2086
    "$CC" $FLAGS -arch x86_64 -fsanitize=address,undefined -fno-sanitize-recover=all -o "$OUT/check-x86" kernels-check.c $SOURCES
    echo "x86_64 under Rosetta, ASan+UBSan:"
    arch -x86_64 "$OUT/check-x86"
    echo "x86_64 under Rosetta, AVX2 advertised:"
    ROSETTA_ADVERTISE_AVX=1 arch -x86_64 "$OUT/check-x86"
fi

if command -v python3 >/dev/null 2>&1 && command -v clang >/dev/null 2>&1; then
    python3 "$AEMI_ROOT/Scripts/audit-crypto-asm.py"
fi

if command -v python3 >/dev/null 2>&1 && command -v z3 >/dev/null 2>&1; then
    python3 "$AEMI_ROOT/Scripts/prove-crypto-kernels.py"
fi

if command -v python3 >/dev/null 2>&1; then
    python3 "$AEMI_ROOT/Scripts/check-formal-constants.py"
fi

if command -v cbmc >/dev/null 2>&1; then
    bash "$AEMI_ROOT/Scripts/run-cbmc-proofs.sh"
fi
