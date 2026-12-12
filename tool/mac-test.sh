#!/usr/bin/env bash
# Run `dart test` on a macOS host over SSH (macOS CI is off while the repo is private).
# Usage: DEN_MAC_HOST=<ssh host or alias> bash tool/mac-test.sh   (default host: mac)
set -euo pipefail
host="${DEN_MAC_HOST:-mac}"
ver=$(dart --version 2>&1 | sed -E 's/.*version: ([^ ]+).*/\1/')
cd "$(dirname "$0")/.."

dir=$(ssh "$host" 'mktemp -d -t den-test')
trap 'ssh "$host" "rm -rf \"$dir\""' EXIT

echo "Copy working tree to $host:$dir"
tar -cf - --exclude=.dart_tool --exclude=build --exclude=.git . \
  | ssh "$host" "mkdir -p '$dir/src' && tar -xf - -C '$dir/src'"

ssh "$host" bash -s -- "$dir" "$ver" <<'EOF'
set -euo pipefail
dir=$1 ver=$2
if ! command -v dart >/dev/null; then
  echo "Download Dart SDK $ver"
  url=https://storage.googleapis.com/dart-archive/channels/stable/release/$ver/sdk/dartsdk-macos-arm64-release.zip
  curl -fsSL -o "$dir/sdk.zip" "$url"
  want=$(curl -fsSL "$url.sha256sum" | cut -d' ' -f1)
  have=$(shasum -a 256 "$dir/sdk.zip" | cut -d' ' -f1)
  [ "$want" = "$have" ] || { echo "sha256 mismatch: $have != $want" >&2; exit 1; }
  unzip -q "$dir/sdk.zip" -d "$dir"
  export PATH="$dir/dart-sdk/bin:$PATH"
fi
cd "$dir/src"
dart pub get
dart test
EOF
echo "macOS ($host): dart test passed"
