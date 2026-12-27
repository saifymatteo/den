#!/bin/sh
# Installs the latest den release on Linux or macOS, or updates an installed one.
#
#   curl -fsSL https://raw.githubusercontent.com/saifymatteo/den/main/install.sh | sh
#
# While the repository is private, the download goes through `gh` (run `gh auth login` first).
#
# DEN_VERSION      a release tag, for example v0.1.0 (default: the latest release)
# DEN_ARCHIVE      a local archive with its .sha256 file beside it; nothing is downloaded
# DEN_INSTALL_DIR  the files of den (default ~/.local/share/den)
# DEN_BIN_DIR      the link to den (default ~/.local/bin)
set -eu

repo=saifymatteo/den

fail() {
  echo "den install: $*" >&2
  exit 1
}

archive_name() {
  case "$(uname -s) $(uname -m)" in
    "Linux x86_64") echo den-linux-x64.tar.gz ;;
    "Darwin arm64") echo den-macos-arm64.tar.gz ;;
    *) fail "no prebuilt den for $(uname -s) $(uname -m); build it from source (see CONTRIBUTING.md)" ;;
  esac
}

# download <name> <dir>: puts the archive and its .sha256 file in <dir>.
download() {
  version=${DEN_VERSION:-}
  if [ -n "$version" ]; then
    url=https://github.com/$repo/releases/download/$version
  else
    url=https://github.com/$repo/releases/latest/download
  fi
  if curl -fsSL -o "$2/$1.sha256" "$url/$1.sha256" 2>/dev/null; then
    curl -fL --progress-bar -o "$2/$1" "$url/$1" || fail "cannot download $url/$1"
    return
  fi
  command -v gh >/dev/null || fail "cannot download $url/$1. If the repository is private, install gh and run: gh auth login"
  gh release download ${version:+"$version"} --repo "$repo" --dir "$2" --pattern "$1" --pattern "$1.sha256" ||
    fail "gh cannot download $1 from $repo"
}

# verify <archive>: compares the archive with the .sha256 file beside it.
verify() {
  want=$(cut -d ' ' -f 1 "$1.sha256")
  if command -v sha256sum >/dev/null; then
    have=$(sha256sum "$1" | cut -d ' ' -f 1)
  else
    have=$(shasum -a 256 "$1" | cut -d ' ' -f 1)
  fi
  [ -n "$want" ] && [ "$want" = "$have" ] || fail "SHA-256 mismatch for $1: expected $want, got $have"
}

# A running den has its files mapped into memory. Writing into them crashes it
# (SIGBUS), so each file goes in as a new file and then takes the old name:
# a running den keeps the old file until it exits.
copy_files() {
  (cd "$1" && find . -type f) | while read -r file; do
    mkdir -p "$2/$(dirname "$file")"
    cp "$1/$file" "$2/$file.new"
    mv -f "$2/$file.new" "$2/$file"
  done
}

# In a function, so a download of this script that stops halfway runs nothing.
main() {
  dir=${DEN_INSTALL_DIR:-$HOME/.local/share/den}
  bin=${DEN_BIN_DIR:-$HOME/.local/bin}
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT

  archive=${DEN_ARCHIVE:-}
  if [ -z "$archive" ]; then
    name=$(archive_name)
    download "$name" "$tmp"
    archive=$tmp/$name
  fi
  verify "$archive"
  mkdir "$tmp/files"
  tar -xzf "$archive" -C "$tmp/files"
  "$tmp/files/den/bin/den" --help >/dev/null || fail "this den does not run on this system; nothing was installed"

  mkdir -p "$dir" "$bin"
  copy_files "$tmp/files/den" "$dir"
  ln -sfn "$dir/bin/den" "$bin/den"
  echo "installed $bin/den; restart a running den to use it"
  case ":$PATH:" in
    *":$bin:"*) ;;
    *) echo "$bin is not on PATH. Add this line to your shell profile: export PATH=\"$bin:\$PATH\"" ;;
  esac
}

main
