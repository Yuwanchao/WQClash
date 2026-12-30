#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -lt 1 ]]; then
  echo "Usage: ./Scripts/publish-release.sh <version> [release-notes]" >&2
  exit 2
fi

clean_ver="${1#v}"
tag="v${clean_ver}"
notes="${2:-}"

cur_build=$(awk -F'=' '/^CURRENT_PROJECT_VERSION/ {gsub(/[[:space:]]/, "", $2); print $2}' Build.xcconfig)
next_build=$((cur_build + 1))

sed -i '' "s/^MARKETING_VERSION = .*/MARKETING_VERSION = ${clean_ver}/" Build.xcconfig
sed -i '' "s/^CURRENT_PROJECT_VERSION = .*/CURRENT_PROJECT_VERSION = ${next_build}/" Build.xcconfig

./Scripts/test.sh arm64
./Scripts/build.sh Release

mkdir -p work
if [[ -n "$notes" ]]; then
  printf '%s\n' "$notes" > work/release-notes.md
else
  prev_tag=$(git describe --tags --abbrev=0 2>/dev/null || echo "")
  if [[ -n "$prev_tag" && "$prev_tag" != "deps-"* ]]; then
    git log "${prev_tag}..HEAD" --pretty=format:"- %s" --no-merges | head -n 12 > work/release-notes.md
  else
    git log -n 8 --pretty=format:"- %s" --no-merges > work/release-notes.md
  fi
fi

swift Scripts/sign-release.swift \
  --app WQClash.app \
  --zip WQClash-macOS.zip \
  --output appcast.json \
  --tag "$tag" \
  --notes-file work/release-notes.md

git add Build.xcconfig Scripts/publish-release.sh
if ! git diff --cached --quiet; then
  git commit -m "chore(release): ${tag} (build ${next_build})"
  git push origin main
fi

if gh release view "$tag" >/dev/null 2>&1; then
  gh release upload "$tag" WQClash-macOS.zip appcast.json --clobber
else
  gh release create "$tag" WQClash-macOS.zip appcast.json \
    --target "$(git rev-parse HEAD)" \
    --title "WQClash ${clean_ver}" \
    --notes-file work/release-notes.md \
    --latest
fi

echo "Published ${tag} (build ${next_build}) to GitHub Releases."
