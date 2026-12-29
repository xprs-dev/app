#!/usr/bin/env bash
# Builds the `xprs` command (bin/xprs_cli.dart) as a Termux package for
# Android, ARM 64:
#
#   TERMUX_RUN=<program> tool/build_termux.sh <out folder> [rebuild]
#
# A release has the version of the app and no [rebuild]; a number there names
# one made by hand between two releases (1.17.33-4). The program updates itself
# to a later release (docs/updates.md 5.4), never to the release it rebuilds.
#
# Android has its own C library, so the Linux program does not start there.
# Termux builds Dart for Android; its small runtime (it needs nothing but the
# libraries of the system) goes into the package beside our compiled program.
# Compiled code must match the runtime exactly, so both are pinned here to one
# Dart version, and the last step runs Termux's own gen_snapshot, which only
# starts on Android or in a Termux image. TERMUX_RUN names a program that runs
# `-c "<command>"` in such an image with $TERMUX_SHARE seen as /share. The
# result is the same, byte for byte, as when built on a phone.
#
# WASM_LIB names libwasm_run_dart.so for ARM 64, which runs the Torrents wapp
# (`xprs torrents`): the one in the APK of the app, built from source there. It
# needs nothing but the C library of Android.
#
# Needs `flutter pub get` before. Run it through the build queue like any
# other compile.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mkdir -p "${1:?usage: tool/build_termux.sh <out folder> [revision]}" && cd "$1" && pwd)
REV=${2:-}
: "${TERMUX_RUN:?names a program that runs a command in a Termux image}"
: "${TERMUX_SHARE:?the folder that image sees as /share}"
: "${WASM_LIB:?libwasm_run_dart.so for ARM 64, as in the APK}"

DART_VER=3.14.5
SDK_URL=https://storage.googleapis.com/dart-archive/channels/stable/release/$DART_VER/sdk/dartsdk-linux-x64-release.zip
SDK_SUM=a3adc63537fd9b84a3cc53bd3efff002f9360afb73ca9da6c43e1295e1b1051c
DEB_URL=https://packages.termux.dev/apt/termux-main/pool/main/d/dart/dart_${DART_VER}_aarch64.deb
DEB_SUM=2f148d6dfc965b465a56ed9ccb7ece455ff1a400488a7f52b5c1d0f21579864e

CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/xprs-termux-build/$DART_VER
PREFIX=/data/data/com.termux/files/usr
mkdir -p "$CACHE"
fetch() { # url sha256 file
  [ -f "$3" ] || curl -fsSL --retry 3 "$1" -o "$3"
  echo "$2  $3" | sha256sum -c --quiet
}
fetch "$SDK_URL" "$SDK_SUM" "$CACHE/sdk.zip"
fetch "$DEB_URL" "$DEB_SUM" "$CACHE/dart.deb"
[ -d "$CACHE/dart-sdk" ] || unzip -q "$CACHE/sdk.zip" -d "$CACHE"
[ -d "$CACHE/deb" ] || dpkg-deb -x "$CACHE/dart.deb" "$CACHE/deb"
SDK=$CACHE/dart-sdk
TERMUX_DART=$CACHE/deb$PREFIX/lib/dart-sdk/bin

VER=$(sed -n 's/^version: *\([^+]*\).*/\1/p' pubspec.yaml)${REV:+-$REV}
"$SDK/bin/dartaotruntime" "$SDK/bin/snapshots/gen_kernel_aot.dart.snapshot" \
  --platform "$SDK/lib/_internal/vm_platform_product.dill" \
  --packages .dart_tool/package_config.json --aot --tfa --target-os android \
  -Ddart.vm.product=true -DXPRS_VERSION="$VER" \
  -DXPRS_PACKAGE=termux \
  -o "$TERMUX_SHARE/xprs.dill" bin/xprs_cli.dart
cp "$TERMUX_DART/utils/gen_snapshot" "$TERMUX_SHARE/"
rm -f "$TERMUX_SHARE/xprs.aot"
"$TERMUX_RUN" -c '/share/gen_snapshot --snapshot_kind=app-aot-elf \
  --elf=/share/xprs.aot --strip /share/xprs.dill'

PKG=$(mktemp -d)
trap 'rm -rf "$PKG"' EXIT
D=$PKG$PREFIX
mkdir -p "$PKG/DEBIAN" "$D/bin" "$D/lib/xprs" "$D/share/doc/xprs"
install -m 755 "$TERMUX_DART/dartaotruntime" "$D/lib/xprs/runtime"
install -m 644 "$TERMUX_SHARE/xprs.aot" "$D/lib/xprs/xprs.aot"
install -m 644 "$WASM_LIB" "$D/lib/xprs/libwasm_run_dart.so"
install -m 644 assets/wapps/collections.wapp "$D/lib/xprs/collections.wapp"
install -m 644 "$SDK/LICENSE" "$D/share/doc/xprs/LICENSE.dart"
install -m 644 LICENSE "$D/share/doc/xprs/LICENSE"
cat > "$D/bin/xprs" <<EOF
#!$PREFIX/bin/sh
exec $PREFIX/lib/xprs/runtime $PREFIX/lib/xprs/xprs.aot "\$@"
EOF
chmod 755 "$D/bin/xprs"
cat > "$PKG/DEBIAN/control" <<EOF
Package: xprs
Version: $VER
Architecture: aarch64
Maintainer: XPRS
Installed-Size: $(du -sk "$PKG/data" | cut -f1)
Homepage: https://xprs.dev
Description: XPRS in a terminal: torrents here, and chat, e-mail and games on a station
EOF
chmod -R u=rwX,go=rX "$PKG"
dpkg-deb --root-owner-group -Zxz -b "$PKG" "$OUT/xprs-$VER-termux-arm64.deb"
sha256sum "$OUT/xprs-$VER-termux-arm64.deb"
