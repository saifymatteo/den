#!/usr/bin/env bash
# Builds den from this checkout and installs it as `den` on PATH (Linux and macOS).
# DEN_INSTALL_DIR and DEN_BIN_DIR work as in ../install.sh.
#
#   bash tool/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."
bash tool/package.sh
archives=(dist/*.tar.gz)
DEN_ARCHIVE=${archives[0]} sh install.sh
