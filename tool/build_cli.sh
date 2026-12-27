#!/usr/bin/env bash
# Builds the `xprs` command for a terminal (bin/xprs_cli.dart) into the
# desktop bundle, beside the window program:
#
#   tool/build_cli.sh build/linux/x64/release/bundle
#
# Linux: <bundle>/lib/xprs-cli, which <bundle>/xprs starts for a launch that
# names a callsign or a station. Run it through the build queue like any
# other compile.
set -euo pipefail
cd "$(dirname "$0")/.."
BUNDLE="${1:?usage: tool/build_cli.sh <bundle folder>}"
DART="${DART:-$(command -v dart || echo "$HOME/flutter/bin/dart")}"
VER=$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)
mkdir -p "$BUNDLE/lib"
"$DART" compile exe -DXPRS_VERSION="$VER" -o "$BUNDLE/lib/xprs-cli" \
  bin/xprs_cli.dart
ls -l "$BUNDLE/lib/xprs-cli"
