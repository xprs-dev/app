#!/usr/bin/env bash
# =============================================================================
# update_check.sh <to> "<from> <from> ..." -- does the published release <to>
# install over each older one, keep what the person had, and start?
#
# Needs one Android emulator that allows `adb root` (update-check.yml starts
# it); it uninstalls the app, so never point it at the phone of a person.
# Checked for each <from>, with the published files:
#   1. every APK of <to> carries the release key, and the feed names its hash
#   2. the ARM file most phones get, and the x86_64 file, install over <from>
#   3. the app data is still there after the update
#   4. the updated app starts and is still running a minute later
#   5. a person who made a profile updates in the app (update_check_ui.py)
# and once: the same APK signed with another key is refused, so a pass of 2
# means the key was really checked.
# =============================================================================
set -uo pipefail
TO="${1:?usage: update_check.sh <to> \"<from> ...\"}"
FROM="${2:?which releases to update from}"
PKG=com.xprs.app
KEY=2a4b4625895e700839415a81c091d949699167abe03c22794376d18f2f7ec2d2
W=update-check; O=$W/out; mkdir -p "$O"
BT=$(ls -d "${ANDROID_HOME:?}"/build-tools/* | sort -V | tail -1)
bad=0
ok() { echo "PASS  $*" | tee -a "$O/result.txt"; }
no() { echo "FAIL  $*" | tee -a "$O/result.txt"; bad=1; }

case "$(adb shell getprop ro.kernel.qemu | tr -d '\r')$(adb shell getprop ro.boot.qemu | tr -d '\r')" in
  *1*) ;;
  *) echo "not an emulator: this would delete the app data of a real phone"; exit 2 ;;
esac
adb root >/dev/null; adb wait-for-device

apk() { echo "$W/xprs-$1-$2.apk"; }
get() { # <version> <abi>
  local f; f=$(apk "$1" "$2")
  local base=https://xprs.dev/downloads
  # xprs.dev keeps the newest releases only; the older ones are on GitHub.
  [ "$1" = "$TO" ] || base=https://github.com/xprs-dev/app/releases/download
  [ -s "$f" ] || curl -fsSL --retry 4 -o "$f" \
    "$base/v$1/xprs-$1-android-$2.apk" || { rm -f "$f"; no "download $1 $2"; }
}
have() { adb shell dumpsys package $PKG | grep -m1 -o "$1=[^ ]*" | cut -d= -f2- | tr -d '\r'; }
shot() { adb exec-out screencap -p > "$O/$1.png"; }
start() { adb shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; }

VER=${TO##*.}; [ "$VER" = 0 ] && FEED=stable || FEED=beta
curl -fsSL "https://xprs.dev/updates/$FEED.json" -o "$W/feed.json" || no "feed"
for abi in arm64-v8a armeabi-v7a x86_64; do
  get "$TO" $abi
  c=$("$BT/apksigner" verify --print-certs "$(apk "$TO" $abi)" | grep -m1 -o 'SHA-256 digest: .*' | cut -d' ' -f3)
  [ "$c" = $KEY ] && ok "$TO $abi: release key" || no "$TO $abi: key is ${c:-none}"
  h=$(sha256sum "$(apk "$TO" $abi)" | cut -d' ' -f1)
  grep -q "$h" "$W/feed.json" && ok "$TO $abi: the hash the $FEED feed names" || no "$TO $abi: hash not in the $FEED feed"
done

for from in $FROM; do
  for abi in x86_64 arm64-v8a; do
    t="$from -> $TO ($abi)"
    get "$from" $abi
    adb uninstall $PKG >/dev/null 2>&1
    if ! r=$(adb install "$(apk "$from" $abi)" 2>&1); then
      echo "SKIP  $t: this emulator does not take the old file ($(echo "$r" | tail -1))" | tee -a "$O/result.txt"; continue
    fi
    # Starting it makes the profile and its keys, what an update must keep.
    if [ $abi = x86_64 ]; then start; sleep 45; shot "$from-before-$TO"; adb shell am force-stop $PKG; fi
    adb shell "echo kept > /data/data/$PKG/update_check"
    first=$(have firstInstallTime)
    files=$(adb shell "find /data/data/$PKG/ -type f -not -path '*/cache/*' -not -path '*/code_cache/*' | sort")
    r=$(adb install -r "$(apk "$TO" $abi)" 2>&1) && ok "$t: installed" || { no "$t: $(echo "$r" | tail -1)"; continue; }
    [ "$(have versionName)" = "$TO" ] && ok "$t: Android says $TO" || no "$t: Android says $(have versionName)"
    now=$(adb shell "find /data/data/$PKG/ -type f | sort")
    lost=$(comm -23 <(echo "$files") <(echo "$now") | grep -c .)
    [ "$(adb shell cat /data/data/$PKG/update_check | tr -d '\r')" = kept ] && [ "$lost" = 0 ] && [ "$(have firstInstallTime)" = "$first" ] \
      && ok "$t: all $(echo "$files" | grep -c .) files of the person kept" || no "$t: $lost files lost"
    if [ $abi = x86_64 ]; then
      adb logcat -c; start; sleep 60; shot "$from-after-$TO"
      [ -n "$(adb shell pidof $PKG)" ] && ok "$t: starts and still runs after a minute" || no "$t: not running"
      adb logcat -d > "$O/$from-to-$TO.log"
      grep -qE "FATAL EXCEPTION|ANR in $PKG" "$O/$from-to-$TO.log" && no "$t: crash or hang in the log"
    fi
  done
done

# The way of a person: a profile, the Updates page, Install.
for from in $FROM; do
  t="$from -> $TO through the Updates page"
  get "$from" x86_64
  adb uninstall $PKG >/dev/null 2>&1
  adb install "$(apk "$from" x86_64)" >/dev/null 2>&1 || { no "$t: $from did not install"; continue; }
  adb logcat -c
  r=$(python3 tool/update_check_ui.py "$from" "$TO" "$O" 2>&1) && ok "$t: $(echo "$r" | tail -1)" || { no "$t: $(echo "$r" | tail -2 | tr '\n' ' ')"; adb logcat -d > "$O/ui-$from.log"; }
done

# The control: another key must be refused.
keytool -genkeypair -keystore "$W/other.jks" -storepass otherkey -keypass otherkey -alias o -keyalg RSA -dname CN=other >/dev/null 2>&1
cp "$(apk "$TO" x86_64)" "$W/other.apk"
"$BT/apksigner" sign --ks "$W/other.jks" --ks-pass pass:otherkey "$W/other.apk"
r=$(adb install -r "$W/other.apk" 2>&1)
echo "$r" | grep -q INSTALL_FAILED_UPDATE_INCOMPATIBLE && ok "another key is refused, as it must be" || no "another key was not refused: $(echo "$r" | tail -1)"
echo; [ $bad = 0 ] && echo "ALL PASSED" || echo "SOMETHING FAILED"
exit $bad
