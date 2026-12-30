#!/usr/bin/env bash
# Prints the section of CHANGELOG.md for a release tag. Fails when there is none, so a release cannot go out without notes.
#
#   bash tool/release-notes.sh v0.3.0
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?usage: release-notes.sh <tag>}
version=${version#v}
notes=$(awk -v heading="## [$version]" '/^## / { on = index($0, heading) == 1; next } on' CHANGELOG.md)
if [[ -z ${notes//[[:space:]]/} ]]; then
  echo "CHANGELOG.md has no section \"## [$version]\" with notes" >&2
  exit 1
fi
printf '%s\n' "$notes"
