#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/prepare-core.sh
config=${1:-Release}
case "$config" in Debug|Release) ;; *) echo 'Use Debug or Release.' >&2; exit 2 ;; esac
archs="arm64"
xcodebuild -project Meridian.xcodeproj -scheme Meridian -configuration "$config" \
  -derivedDataPath "$PWD/work/DerivedData" -destination "platform=macOS,arch=arm64" \
  -disableAutomaticPackageResolution -skipPackageUpdates -quiet \
  ARCHS="$archs" EXCLUDED_ARCHS="x86_64" ONLY_ACTIVE_ARCH=NO MACOSX_DEPLOYMENT_TARGET=14.0 build
app="$PWD/work/DerivedData/Build/Products/$config/WQClash.app"
test "$(plutil -extract CFBundleIconFile raw "$app/Contents/Info.plist")" = "AppIcon.icns"
test "$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")" = "14.0"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = "local.meridian.client"
for binary in "$app/Contents/MacOS/WQClash" "$app/Contents/Helpers/mihomo" "$app/Contents/Helpers/meridian-runner"; do
    xcrun lipo "$binary" -verify_arch arm64
    if xcrun lipo "$binary" -verify_arch x86_64; then
        echo "Unexpected x86_64 slice in $binary" >&2
        exit 1
    fi
done
for resource in ne_50m_land.geojson ne_50m_admin_0_boundary_lines_land.geojson AppIcon.icns Country.mmdb geosite.dat geoip.dat; do
    test -s "$app/Contents/Resources/$resource" || { echo "Missing $resource"; exit 1; }
done
codesign --verify --deep --strict --all-architectures "$app"
if [[ "$config" == Release ]]; then
  stage=$(mktemp -d "$PWD/work/package.XXXXXXXX")
  ditto "$app" "$stage/WQClash.app"
  if [[ -e WQClash.app ]]; then mv WQClash.app "$stage/previous.app"; fi
  if [[ -e Meridian.app ]]; then mv Meridian.app "$stage/previous-meridian.app"; fi
  mv "$stage/WQClash.app" .
  codesign --verify --deep --strict --all-architectures WQClash.app
  ditto -c -k --norsrc --keepParent WQClash.app "$stage/WQClash-macOS.zip"
  ditto -x -k "$stage/WQClash-macOS.zip" "$stage/unpacked"
  diff -qr WQClash.app "$stage/unpacked/WQClash.app"
  codesign --verify --deep --strict --all-architectures "$stage/unpacked/WQClash.app"
  mv "$stage/WQClash-macOS.zip" .
  shasum -a 256 WQClash-macOS.zip
fi
echo "$app"
