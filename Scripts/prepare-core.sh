#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p work Vendor

if [[ ! -x Vendor/meridian-runner || Helpers/MeridianRunner.c -nt Vendor/meridian-runner ]] \
    || ! xcrun lipo Vendor/meridian-runner -verify_arch arm64 \
    || xcrun lipo Vendor/meridian-runner -verify_arch x86_64 \
    || ! codesign --verify --all-architectures Vendor/meridian-runner; then
    xcrun clang -std=c17 -Wall -Wextra -Werror -O2 -arch arm64 \
        -mmacosx-version-min=14.0 Helpers/MeridianRunner.c -o work/meridian-runner
    codesign --force --sign - --options runtime --identifier local.meridian.client.runner --timestamp=none work/meridian-runner
    mv work/meridian-runner Vendor/meridian-runner
fi

geo=Meridian/Resources/Mihomo
mkdir -p "$geo"

need_deps=0
for item in Country.mmdb geoip.dat geosite.dat; do
    if [[ ! -s "$geo/$item" ]]; then need_deps=1; fi
done
if [[ ! -x Vendor/mihomo ]] \
    || ! xcrun lipo Vendor/mihomo -verify_arch arm64 \
    || xcrun lipo Vendor/mihomo -verify_arch x86_64; then
    need_deps=1
fi

if [[ "$need_deps" == 1 ]]; then
    deps_repo="${WQCLASH_DEPS_REPO:-Yuwanchao/WQClash}"
    deps_url="${WQCLASH_DEPS_URL:-https://github.com/$deps_repo/releases/download/deps-v1.19.31/wqclash-runtime-deps-arm64.tar.gz}"
    rm -rf work/deps-unpack
    mkdir -p work/deps-unpack
    if [[ -n "${MERIDIAN_GEODATA:-}" && -d "${MERIDIAN_GEODATA}" ]]; then
        for item in Country.mmdb geoip.dat geosite.dat; do
            if [[ ! -s "$geo/$item" && -s "$MERIDIAN_GEODATA/$item" ]]; then
                cp "$MERIDIAN_GEODATA/$item" "$geo/$item"
            fi
        done
    fi
    if [[ ! -s "$geo/Country.mmdb" || ! -s "$geo/geoip.dat" || ! -s "$geo/geosite.dat" || ! -x Vendor/mihomo ]]; then
        echo "Fetching pinned arm64 runtime dependencies from $deps_url ..."
        curl -fL --retry 3 --connect-timeout 15 "$deps_url" -o work/deps-unpack/deps.tar.gz
        printf '%s  %s\n' \
          "${WQCLASH_DEPS_ARCHIVE_SHA256:-25b9b1f97e74ebd8d0e18b14845141f15531a347ed3a05c54ec670fe7a001273}" "work/deps-unpack/deps.tar.gz" | shasum -a 256 -c -
        tar -xzf work/deps-unpack/deps.tar.gz -C work/deps-unpack
        for item in Country.mmdb geoip.dat geosite.dat; do
            if [[ ! -s "$geo/$item" ]]; then
                cp "work/deps-unpack/$item" "$geo/$item"
            fi
        done
        if [[ ! -x Vendor/mihomo ]]; then
            printf '%s  %s\n' \
              "e7a1bb7d875744fbce5135bbe8db9c9260313a4b9b8af67dc9cd6f4d2c22c4c9" "work/deps-unpack/mihomo" | shasum -a 256 -c -
            cp "work/deps-unpack/mihomo" work/mihomo-arm64
            chmod 755 work/mihomo-arm64
            codesign --force --sign - --identifier local.meridian.client.mihomo --timestamp=none work/mihomo-arm64
            mv work/mihomo-arm64 Vendor/mihomo
        fi
    fi
    rm -rf work/deps-unpack
fi

printf '%s  %s\n' \
  21606dfffd4ec39542ec40782bebd37b71310471816e1338b6f6430190cbc85d "$geo/Country.mmdb" \
  f3370cf391831bb01e1e662df88596164d136e7d9f81a91c00bae26587e02d72 "$geo/geoip.dat" \
  9e37f1c1e764a1772f5331b69b20f741944b033f0584aec4fc358330e2d869dd "$geo/geosite.dat" | shasum -a 256 -c -

if ! codesign --verify --all-architectures Vendor/mihomo; then
    chmod 755 Vendor/mihomo
    codesign --force --sign - --identifier local.meridian.client.mihomo --timestamp=none Vendor/mihomo
fi
xcrun lipo Vendor/mihomo -verify_arch arm64
if xcrun lipo Vendor/mihomo -verify_arch x86_64; then
    echo "Unexpected x86_64 slice in Vendor/mihomo" >&2
    exit 1
fi
