#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/prepare-core.sh
mkdir -p work/tests
cpus=("$@")
if [[ $# == 0 ]]; then
  cpus=(arm64)
fi
for cpu in "${cpus[@]}"; do
    case "$cpu" in arm64) ;; *) echo "Apple Silicon (arm64) only." >&2; exit 2 ;; esac
    args=(--package-path Packages/MeridianCore --scratch-path "$PWD/work/swift-$cpu"
          --cache-path "$PWD/work/swift-cache" --triple "$cpu-apple-macosx14.0")
    MERIDIAN_STRICT_WARNINGS=1 /usr/bin/arch -"$cpu" xcrun swift test "${args[@]}" --enable-swift-testing --no-parallel 2>&1 | tee "work/tests/$cpu.log"
    MERIDIAN_STRICT_WARNINGS=1 product=$(xcrun swift build "${args[@]}" --show-bin-path)
    verified=0
    for candidate in \
        "$product/MeridianCoreTests.xctest/Contents/MacOS/MeridianCoreTests" \
        "$product/MeridianCorePackageTests.xctest/Contents/MacOS/MeridianCorePackageTests" \
        "$product/MeridianCorePackageTests" \
        "$product/libMeridianCore.a" \
        "$product/MeridianCore.o"; do
        if [[ -f "$candidate" ]]; then
            xcrun lipo "$candidate" -verify_arch "$cpu"
            verified=1
            break
        fi
    done
    test "$verified" = 1
    grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "work/tests/$cpu.log"
done
