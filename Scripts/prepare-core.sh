#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p work work/deps-cache Vendor
trap 'rm -rf work/deps-unpack work/deps-cache/*.tmp' EXIT

xcrun clang -std=c17 -Wall -Wextra -Werror -O2 -arch arm64 \
    -mmacosx-version-min=14.0 Helpers/MeridianRunner.c -o work/meridian-runner
codesign --force --sign - --options runtime --identifier local.meridian.client.runner --timestamp=none work/meridian-runner
mv work/meridian-runner Vendor/meridian-runner
codesign --verify --all-architectures Vendor/meridian-runner
xcrun lipo Vendor/meridian-runner -verify_arch arm64
if xcrun lipo Vendor/meridian-runner -verify_arch x86_64; then
    echo "Unexpected x86_64 slice in Vendor/meridian-runner" >&2
    exit 1
fi

geo=Meridian/Resources/Mihomo
mkdir -p "$geo"

deps_repo="${WQCLASH_DEPS_REPO:-Yuwanchao/WQClash}"
deps_url="${WQCLASH_DEPS_URL:-https://github.com/$deps_repo/releases/download/deps-v1.19.31/wqclash-runtime-deps-arm64.tar.gz}"
deps_archive="work/deps-cache/wqclash-runtime-deps-arm64.tar.gz"
expected_archive_sha="${WQCLASH_DEPS_ARCHIVE_SHA256:-25b9b1f97e74ebd8d0e18b14845141f15531a347ed3a05c54ec670fe7a001273}"
expected_mihomo_sha="e7a1bb7d875744fbce5135bbe8db9c9260313a4b9b8af67dc9cd6f4d2c22c4c9"

verify_archive_sha() {
    printf '%s  %s\n' "$expected_archive_sha" "$1" | shasum -a 256 -c -
}

if [[ -f "$deps_archive" ]]; then
    if ! verify_archive_sha "$deps_archive"; then
        rm -f "$deps_archive"
        if [[ -n "${CI:-}" ]]; then
            echo "Cached runtime dependencies archive failed SHA-256 verification" >&2
            exit 1
        fi
        echo "Cached runtime dependencies archive failed SHA-256 verification; re-downloading..." >&2
    fi
fi

if [[ ! -f "$deps_archive" ]]; then
    echo "Fetching pinned arm64 runtime dependencies from $deps_url ..."
    tmp_archive="${deps_archive}.tmp"
    rm -f "$tmp_archive"
    curl -fL --retry 3 --connect-timeout 15 "$deps_url" -o "$tmp_archive"
    if ! verify_archive_sha "$tmp_archive"; then
        rm -f "$tmp_archive"
        exit 1
    fi
    mv "$tmp_archive" "$deps_archive"
fi

rm -rf work/deps-unpack
mkdir -p work/deps-unpack
tar -xzf "$deps_archive" -C work/deps-unpack

if [[ -n "${MERIDIAN_GEODATA:-}" && -d "${MERIDIAN_GEODATA}" ]]; then
    for item in Country.mmdb geoip.dat geosite.dat; do
        if [[ ! -s "$geo/$item" && -s "$MERIDIAN_GEODATA/$item" ]]; then
            cp "$MERIDIAN_GEODATA/$item" "$geo/$item"
        fi
    done
fi

for item in Country.mmdb geoip.dat geosite.dat; do
    if [[ ! -s "$geo/$item" ]]; then
        cp "work/deps-unpack/$item" "$geo/$item"
    fi
done

printf '%s  %s\n' "$expected_mihomo_sha" "work/deps-unpack/mihomo" | shasum -a 256 -c -
cp "work/deps-unpack/mihomo" work/mihomo-arm64
chmod 755 work/mihomo-arm64
codesign --force --sign - --identifier local.meridian.client.mihomo --timestamp=none work/mihomo-arm64
mv work/mihomo-arm64 Vendor/mihomo
rm -rf work/deps-unpack

printf '%s  %s\n' \
  21606dfffd4ec39542ec40782bebd37b71310471816e1338b6f6430190cbc85d "$geo/Country.mmdb" \
  f3370cf391831bb01e1e662df88596164d136e7d9f81a91c00bae26587e02d72 "$geo/geoip.dat" \
  9e37f1c1e764a1772f5331b69b20f741944b033f0584aec4fc358330e2d869dd "$geo/geosite.dat" | shasum -a 256 -c -

codesign --verify --all-architectures Vendor/mihomo
xcrun lipo Vendor/mihomo -verify_arch arm64
if xcrun lipo Vendor/mihomo -verify_arch x86_64; then
    echo "Unexpected x86_64 slice in Vendor/mihomo" >&2
    exit 1
fi
