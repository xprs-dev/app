#!/usr/bin/env bash
# tool/release_symbols.sh <tag> <offset>...
#
# Names the functions behind offsets into the libapp.so (arm64) of a release,
# as `simpleperf report --sort symbol` prints them (libapp.so[+241d7b4]).
#
# A release carries no symbols. The same sources with the same Flutter give the
# same code layout, so the tag is compiled again with them kept
# (docs/performance.md 8.47, 8.48). The first run for a tag takes about ten
# minutes; the result stays in $XPRS_SYMBOLS (default ~/.cache/xprs-symbols).
set -euo pipefail
tag="${1:?usage: release_symbols.sh <tag> <offset>...}"; shift
root="${XPRS_SYMBOLS:-$HOME/.cache/xprs-symbols}/$tag"
so="$root/out/arm64-v8a/app.so"
run() { if command -v xbuild >/dev/null; then xbuild --no-share timeout -k 10 900 "$@"; else "$@"; fi; }
if [[ ! -f "$so" ]]; then
  mkdir -p "$root/xprs"
  [[ -d "$root/xprs/app" ]] ||
    git clone -q --depth 1 --branch "$tag" https://github.com/xprs-dev/app.git "$root/xprs/app"
  cd "$root/xprs/app"
  [[ -d ../core ]] || bash tool/ci_fetch_siblings.sh --pinned
  v=$(cat .flutter-version)
  sdk="$root/../flutter-$v"
  [[ -d "$sdk" ]] || git clone -q --depth 1 --branch "$v" https://github.com/flutter/flutter.git "$sdk"
  run "$sdk/bin/flutter" precache --android
  run "$sdk/bin/flutter" pub get --enforce-lockfile
  run "$sdk/bin/flutter" assemble -o "$root/out" -dTargetPlatform=android-arm64 \
    -dBuildMode=release -dTargetFile=lib/main.dart -dTreeShakeIcons=true \
    "--extra-gen-snapshot-options=--save-debugging-info=$root/app.sym" \
    android_aot_bundle_release_android-arm64
fi
# File offsets equal addresses here only when .text says so; checked, not assumed.
read -r addr off < <(readelf -SW "$so" | sed -n 's/.* \.text *PROGBITS *\([0-9a-f]*\) \([0-9a-f]*\) .*/\1 \2/p')
nm -n "$so" > "$root/symbols.txt"
for o in "$@"; do
  a=$(( 16#${o#0x} - 16#$off + 16#$addr ))
  printf '%s  ' "$o"
  awk -v a="$(printf '%016x' "$a")" '$1 > a { exit } { $1=""; $2=""; last=$0 } END { print last }' "$root/symbols.txt"
done
