#!/usr/bin/env bash
# Adds the macOS archive to the draft release of a tag, then publishes the release.
# The `release` workflow makes the draft; it has no macOS runner while the repo is private.
# Usage: bash tool/mac-release.sh v0.1.0
set -euo pipefail
tag=$1
cd "$(dirname "$0")/.."

assets=$(gh release view "$tag" --json assets --jq '.assets[].name')
for name in den-linux-x64.tar.gz den-windows-x64.zip; do
  grep -qx "$name" <<<"$assets" || { echo "release $tag has no $name yet; wait for the release workflow" >&2; exit 1; }
done

# The tag, not the working tree: the archive must hold what the tag says.
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT
git archive "$tag" | tar -xf - -C "$src"
bash "$src/tool/on-mac.sh" "bash tool/package.sh"
gh release upload "$tag" --clobber "$src"/dist/den-macos-arm64.tar.gz{,.sha256}
gh release edit "$tag" --draft=false
