#!/bin/sh
# Everything needed to go on with XPRS on another computer: every repository,
# in the folder layout the path dependencies expect. Run it again to update.
#
#   curl -fsSLO https://raw.githubusercontent.com/xprs-dev/app/main/tool/setup_workspace.sh
#   sh setup_workspace.sh [folder]        (default: ~/code)
#
#   <folder>/xprs/app, core, apps, server, reticulum-dart, mtproto-dart, ...
#   <folder>/x1watt/zx                    (the database, a dependency of core)
#
# Clones over HTTPS; XPRS_GIT=ssh uses git@github.com, to push. A repository
# with local changes is left alone. Each step is tried several times, for a
# bad connection.
set -u
ROOT="${1:-$HOME/code}"
case "${XPRS_GIT:-https}" in
  ssh) BASE="git@github.com:" ;;
  *) BASE="https://github.com/" ;;
esac
failed=""

try() {
  n=1
  while ! "$@"; do
    [ "$n" -ge 6 ] && return 1
    n=$((n + 1))
    echo "  again ($n of 6)"
    sleep 5
  done
}

get() { # <owner/repo> <folder>
  if [ ! -d "$2/.git" ]; then
    echo "$1"
    rm -rf "$2.part"
    clone() { rm -rf "$2.part"; git clone -q "$BASE$1.git" "$2.part"; }
    if try clone "$1" "$2"; then mv "$2.part" "$2"; else failed="$failed $1"; fi
  elif [ -n "$(git -C "$2" status --porcelain --untracked-files=no)" ]; then
    echo "$1: local changes, left as it is"
  else
    echo "$1: update"
    try git -C "$2" pull -q --ff-only || failed="$failed $1"
  fi
}

mkdir -p "$ROOT/xprs" "$ROOT/x1watt" || exit 1
get x1watt/zx "$ROOT/x1watt/zx"
for r in app core apps server reticulum-dart mtproto-dart spec portal \
         firmware xprs-dev.github.io; do
  get "xprs-dev/$r" "$ROOT/xprs/$r"
done

if [ -n "$failed" ]; then
  echo "NOT complete:$failed. Run it again."
  exit 1
fi
echo "Complete, in $ROOT. Read xprs/app/CLAUDE.md first; the app needs Flutter,"
echo "core and server its Dart: cd $ROOT/xprs/core && dart pub get && dart test"
