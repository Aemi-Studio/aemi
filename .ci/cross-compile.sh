#!/bin/bash
# Every target compiles for each Apple platform Package.swift lists, with SwiftPM and that platform's SDK: the
# consumers' own cross-compile jobs (AemiCSV's, for one) build Aemi, so a gap here breaks them first. 32-bit watchOS
# (arm64_32, armv7k) has no String.utf8Span, and only macOS ships libproc.
set -uo pipefail

failed=()
build() { # name, sdk, triple
    echo "::group::Compatibility · $1"
    local sdk_path
    sdk_path="$(xcrun --sdk "$2" --show-sdk-path)"
    if ! swift build --sdk "$sdk_path" --triple "$3" --scratch-path ".build/cross-$3"; then failed+=("$1"); fi
    echo "::endgroup::"
}

build iOS iphoneos arm64-apple-ios18.0
build tvOS appletvos arm64-apple-tvos18.0
build "watchOS (arm64_32)" watchos arm64_32-apple-watchos11.0
build "watchOS (armv7k)" watchos armv7k-apple-watchos11.0
build "watchOS (arm64)" watchos arm64-apple-watchos11.0
build visionOS xros arm64-apple-xros2.0

if [ "${#failed[@]}" -gt 0 ]; then
    echo "::error::Aemi does not compile for: ${failed[*]}"
    exit 1
fi
