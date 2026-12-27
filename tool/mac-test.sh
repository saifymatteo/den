#!/usr/bin/env bash
# Runs `dart test` on a macOS host over SSH. See tool/on-mac.sh for the host.
exec bash "$(dirname "$0")/on-mac.sh" "dart test"
