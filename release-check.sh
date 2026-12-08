#!/usr/bin/env bash
set -euo pipefail
trap 'echo "Release check stopped at line $LINENO" >&2' ERR
phase=${1:?}
nonce=${2:?}
apk=/fixture.apk
pkg=com.droidbridge.standalone
adb=(/opt/android/platform-tools/adb -s emulator-5554)
device=("${adb[@]}" shell)
test "$("${adb[@]}" get-state)" = device
[[ "$("${device[@]}" getprop ro.boot.qemu | tr -d '\r')" = 1 || "$("${device[@]}" getprop ro.kernel.qemu | tr -d '\r')" = 1 ]]
packages() { "${device[@]}" pm list packages -3 | tr -d '\r' | sort; }
access() { "${device[@]}" settings get secure enabled_accessibility_services | tr -d '\r'; }
baseline_packages=$(packages)
baseline_access=$(access)
[[ "$baseline_packages" != *"$pkg"* && "$baseline_access" != *"$pkg"* ]]
if [[ "$phase" = fresh ]]; then
  test ! -e "$apk"
  [[ "$baseline_packages" != *"org.example.offlinecounter"* ]]
  echo 'Fresh guest: package and Accessibility service absent.'
  exit 0
fi
test "$phase" = seed
test "$(sha256sum "$apk" | cut -d' ' -f1)" = d003fe2a7aa0d96426310415f7305c66412f46a370e8abbb21d7b4e702b33d24
"${device[@]}" input keyevent KEYCODE_WAKEUP >/dev/null
"${device[@]}" wm dismiss-keyguard >/dev/null
result=$("${adb[@]}" install --no-streaming "$apk")
grep -Fxq Success <<< "$(tr -d '\r' <<< "$result")"
echo 'Exact APK installed in emulator without automatic runtime permission grants.'
expected=$(printf '%s\n%s\n' "$baseline_packages" "package:$pkg" | sed '/^$/d' | sort)
test "$(packages)" = "$expected"
manifest=$("${device[@]}" dumpsys package "$pkg")
grep -q 'versionName=0.5.9' <<< "$manifest"
activity=$("${device[@]}" cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER "$pkg" | tr -d '\r' | tail -1)
[[ "$activity" = "$pkg/"* ]]
launch=$("${device[@]}" am start -W -n "$activity" | tr -d '\r')
grep -Fxq 'Status: ok' <<< "$launch"
sleep 5
test -n "$("${device[@]}" pidof "$pkg")"
state=$("${device[@]}" dumpsys activity activities)
if grep -E 'topResumedActivity|mResumedActivity' <<< "$state" | grep -F "$pkg/" >/dev/null; then
  echo 'DroidBridge launcher reached the foreground; its process remained alive.'
elif grep -E 'topResumedActivity|mResumedActivity' <<< "$state" | grep -F 'permissioncontroller/' >/dev/null; then
  echo 'Android displayed its permission prompt; no grant issued.'
else
  echo 'Foreground screen could not be attributed to the app or system permission dialog.'; exit 1
fi
test "$(access)" = "$baseline_access"
if [[ "${TAP_TRIAL:-false}" = true ]]; then
  python3 /tap-check.py
fi
test "$("${device[@]}" cat /data/local/tmp/permission-baseline-marker | tr -d '\r')" = "$nonce"
"${device[@]}" am force-stop "$pkg"
processes=$("${device[@]}" ps -A -o NAME)
if grep -Eq '^com\.droidbridge\.standalone([:\r]|$)' <<< "$processes"; then exit 1; fi
result=$("${adb[@]}" uninstall "$pkg" | tr -d '\r')
test "$result" = Success
test "$(packages)" = "$baseline_packages"
test "$(access)" = "$baseline_access"
echo 'Stopped and uninstalled. Package list, Accessibility settings and synthetic marker checked.'
