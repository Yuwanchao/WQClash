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
    xcrun swift build "${args[@]}" --build-tests --enable-swift-testing
    product=$(xcrun swift build "${args[@]}" --show-bin-path)
    bundle="$product/MeridianCoreTests.xctest"
    xcrun lipo "$bundle/Contents/MacOS/MeridianCoreTests" -verify_arch "$cpu"
    /usr/bin/arch -"$cpu" "$(xcrun -f xctest)" "$bundle" 2>&1 | tee "work/tests/$cpu.log"
    grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "work/tests/$cpu.log"
done
