#!/usr/bin/env bash
# Builds den and packs it for this platform, with a .sha256 file beside it:
# dist/den-<os>-<arch>.tar.gz, or .zip on Windows. The last output line is the path of the archive.
set -euo pipefail
cd "$(dirname "$0")/.."

dart build cli -t bin/den.dart
bundles=(build/cli/*/bundle)
if ((${#bundles[@]} != 1)); then
  echo "expected one bundle in build/cli, found: ${bundles[*]}" >&2
  exit 1
fi
platform=$(basename "$(dirname "${bundles[0]}")") # for example linux_x64
name=den-${platform/_/-}

rm -rf dist
mkdir -p dist/den
cp -R "${bundles[0]}/." dist/den
cp LICENSE THIRD_PARTY.md dist/den
# The guides for the user and the agent (ADR 0030). They link to the examples and the schemas.
mkdir dist/den/docs
cp docs/*.md dist/den/docs
rm dist/den/docs/BRAND.md
cp -R docs/examples dist/den/docs
cp -R schemas dist/den
# `den update` and `den --version` read this. A build between releases gets a name such as v0.2.1-3-gabc1234.
echo "${DEN_VERSION:-$(git describe --tags --always --dirty)}" >dist/den/den-version
cd dist
if [[ $platform == windows_* ]]; then
  archive=$name.zip
  powershell -NoProfile -Command "Compress-Archive den $archive"
else
  archive=$name.tar.gz
  tar -czf "$archive" den
fi
rm -r den
if command -v sha256sum >/dev/null; then
  sha256sum "$archive" >"$archive.sha256"
else
  shasum -a 256 "$archive" >"$archive.sha256"
fi
echo "dist/$archive"
