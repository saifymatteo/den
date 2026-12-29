#!/usr/bin/env bash
# Runs every check that a change must pass: format, analyze, test. CI runs this script too.
set -euo pipefail
cd "$(dirname "$0")/.."
dart format --output=none --set-exit-if-changed .
dart analyze --fatal-infos
dart test
