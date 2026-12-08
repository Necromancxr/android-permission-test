#!/usr/bin/env bash
set -euo pipefail
trap 'echo "Guest check failed at line $LINENO" >&2' ERR
phase=${1:?}
nonce=${2:?}
test "$(id -u)" = 65534
test ! -e /var/run/docker.sock && test ! -e /dev/bus/usb
python3 - <<'PY'
import errno, os, socket
assert [name for _, name in socket.if_nameindex()] == ['lo']
with socket.socket() as client:
    assert client.connect_ex(('192.0.2.1', 443)) == errno.ENETUNREACH
assert os.statvfs('/').f_flag & os.ST_RDONLY
s = os.statvfs('/work')
assert s.f_blocks * s.f_frsize <= 10 * 1024**3
print('Unprivileged emulator envelope: loopback only; outward connect denied; read-only root; capped work disk.', flush=True)
PY
mkdir -p "$ANDROID_AVD_HOME/baseline.avd" "$HOME/.android" "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
cat > "$ANDROID_AVD_HOME/baseline.ini" <<EOF
avd.ini.encoding=UTF-8
path=$ANDROID_AVD_HOME/baseline.avd
target=android-35
EOF
cat > "$ANDROID_AVD_HOME/baseline.avd/config.ini" <<'EOF'
AvdId=baseline
abi.type=x86_64
avd.ini.displayname=baseline
hw.cpu.arch=x86_64
hw.cpu.ncore=2
hw.ramSize=2048
hw.lcd.width=720
hw.lcd.height=1280
hw.lcd.density=320
hw.keyboard=yes
image.sysdir.1=system-images/android-35/default/x86_64/
tag.id=default
tag.display=Default
disk.dataPartition.size=2048M
EOF
adb=/opt/android/platform-tools/adb
emu=/opt/android/emulator/emulator
"$emu" -accel-check
"$emu" @baseline -accel on -port 5554 -no-window -noaudio -no-boot-anim -no-snapshot \
  -gpu swiftshader_indirect -camera-back none -camera-front none -no-metrics > /work/emulator.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
booted=''
for ((i=0; i<150; i++)); do
  if ! kill -0 "$pid" 2>/dev/null; then tail -c 3000 /work/emulator.log; exit 1; fi
  booted=$(timeout 4 "$adb" -s emulator-5554 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') || true
  if [[ "$booted" = 1 ]]; then break; fi
  sleep 2
done
if [[ "$booted" != 1 ]]; then tail -c 3000 /work/emulator.log; exit 1; fi
device=("$adb" -s emulator-5554 shell)
test "$("${device[@]}" getprop ro.build.version.sdk | tr -d '\r')" = 35
test "$("${device[@]}" getprop ro.product.cpu.abi | tr -d '\r')" = x86_64
"${device[@]}" cmd connectivity airplane-mode enable
"${device[@]}" svc wifi disable
"${device[@]}" svc data disable
for ((i=0; i<15; i++)); do
  routes=$("${device[@]}" ip route show table all)
  routes6=$("${device[@]}" ip -6 route show table all)
  if ! grep -qE '^default via |^default dev ' <<< "$routes"$'\n'"$routes6"; then break; fi
  sleep 1
done
if grep -qE '^default via |^default dev ' <<< "$routes"$'\n'"$routes6"; then echo 'Guest still has a default route'; exit 1; fi
test "$("${device[@]}" settings get global airplane_mode_on | tr -d '\r')" = 1
# Prove the guest shell works and reject a missing tool as a denial.
"${device[@]}" 'toybox nc --help >/dev/null 2>&1'
if timeout 6 "${device[@]}" 'toybox nc -w 2 192.0.2.1 443 </dev/null'; then
  echo 'Unexpected off-device connection'; exit 1
else
  rc=$?; test "$rc" -eq 1
fi
marker=/data/local/tmp/permission-baseline-marker
"${device[@]}" "test ! -e $marker"
if [[ "$phase" = seed ]]; then
  "${device[@]}" "echo '$nonce' > $marker"
  test "$("${device[@]}" cat "$marker" | tr -d '\r')" = "$nonce"
else
  test "$phase" = fresh
fi
echo "$phase: Android 35 x86_64 booted; offline checks and synthetic marker check passed."
"$adb" -s emulator-5554 emu kill >/dev/null
wait "$pid"
trap - EXIT
