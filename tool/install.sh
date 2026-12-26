#!/usr/bin/env bash
# Builds den and installs it as `den` on PATH (Linux and macOS).
#
#   bash tool/install.sh
#
# DEN_INSTALL_DIR (default ~/.local/share/den) gets the bundle, and
# DEN_BIN_DIR (default ~/.local/bin) the link to it.
#
# A running den has its files mapped into memory. Writing into them crashes it
# (SIGBUS), so each file goes in as a new file and then takes the old name:
# a running den keeps the old file until it exits.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=${DEN_INSTALL_DIR:-$HOME/.local/share/den}
bin=${DEN_BIN_DIR:-$HOME/.local/bin}

dart build cli -t bin/den.dart
bundles=(build/cli/*/bundle)
if ((${#bundles[@]} != 1)); then
  echo "expected one bundle in build/cli, found: ${bundles[*]}" >&2
  exit 1
fi
bundle=${bundles[0]}

mkdir -p "$dir" "$bin"
(cd "$bundle" && find . -type f) | while read -r file; do
  mkdir -p "$dir/$(dirname "$file")"
  cp "$bundle/$file" "$dir/$file.new"
  mv -f "$dir/$file.new" "$dir/$file"
done
ln -sfn "$dir/bin/den" "$bin/den"
echo "installed $bin/den; restart a running den to use it"
