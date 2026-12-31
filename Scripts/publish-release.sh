#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -lt 1 ]]; then
  echo "Usage: ./Scripts/publish-release.sh <version> [release-notes]" >&2
  exit 2
fi

SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$'
TAG_RE='^v[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$'
BUILD_RE='^[0-9]+$'

clean_ver="${1#v}"
if [[ "${clean_ver}" == *$'\n'* || "${clean_ver}" == *$'\r'* || ! "${clean_ver}" =~ ${SEMVER_RE} ]]; then
  echo "Error: Invalid release version '${1}'. Expected semantic version (e.g., 1.6.3 or v1.6.3)." >&2
  exit 1
fi

tag="v${clean_ver}"
if [[ "${tag}" == *$'\n'* || "${tag}" == *$'\r'* || ! "${tag}" =~ ${TAG_RE} ]]; then
  echo "Error: Invalid release tag '${tag}'." >&2
  exit 1
fi

notes="${2:-}"

cur_build=$(awk -F'=' '/^CURRENT_PROJECT_VERSION[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2}' Build.xcconfig)
if [[ "${cur_build}" == *$'\n'* || "${cur_build}" == *$'\r'* || ! "${cur_build}" =~ ${BUILD_RE} ]]; then
  echo "Error: Invalid or missing CURRENT_PROJECT_VERSION in Build.xcconfig: '${cur_build}'." >&2
  exit 1
fi
next_build=$((10#${cur_build} + 1))

CLEAN_VER="${clean_ver}" NEXT_BUILD="${next_build}" python3 - <<'PY'
import os
from pathlib import Path

path = Path("Build.xcconfig")
clean_ver = os.environ["CLEAN_VER"]
next_build = os.environ["NEXT_BUILD"]

lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
found_ver = False
found_build = False
updated = []
for line in lines:
    if line.startswith("MARKETING_VERSION = "):
        ending = "\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
        updated.append(f"MARKETING_VERSION = {clean_ver}{ending}")
        found_ver = True
    elif line.startswith("CURRENT_PROJECT_VERSION = "):
        ending = "\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
        updated.append(f"CURRENT_PROJECT_VERSION = {next_build}{ending}")
        found_build = True
    else:
        updated.append(line)

if not found_ver or not found_build:
    raise SystemExit("Error: Build.xcconfig is missing MARKETING_VERSION or CURRENT_PROJECT_VERSION")

path.write_text("".join(updated), encoding="utf-8")
PY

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
