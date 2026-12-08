#!/usr/bin/env bash
set -euo pipefail
# Only this fresh runner's two disposable filesystems are used.
root=$(mktemp -d "${RUNNER_TEMP:?}/android-baseline.XXXXXXXX")
mountpoint="$root/work"
mkdir "$mountpoint"
name="android-baseline-${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}"
disk="$root/guest.ext4"
cleanup() {
  docker rm -f "$name" >/dev/null 2>&1 || true
  if mountpoint -q "$mountpoint"; then sudo umount "$mountpoint" || return 1; fi
  rm -f "$disk"
}
trap cleanup EXIT
nonce=$(cat /proc/sys/kernel/random/uuid)
old_uuid=''
for phase in seed fresh; do
  test ! -e "$disk"
  truncate -s 10G "$disk"
  mkfs.ext4 -q -F -m 0 "$disk"
  uuid=$(blkid -s UUID -o value "$disk")
  test -n "$uuid" && test "$old_uuid" != "$uuid"
  old_uuid="$uuid"
  sudo mount -o loop,nodev,nosuid "$disk" "$mountpoint"
  sudo chown 65534:65534 "$mountpoint"
  # The container gets Android tools and its OS image read-only. No checkout,
  # user home, API token, USB, Git credentials, or host service socket.
  docker create --name "$name" --network none --read-only --cap-drop ALL \
    --security-opt no-new-privileges --user 65534:65534 \
    --device /dev/kvm --group-add "$(stat -c %g /dev/kvm)" \
    --pids-limit 768 --memory 6g --memory-swap 6g --cpus 3 \
    --log-driver json-file --log-opt max-size=2m --log-opt max-file=1 \
    --shm-size=128m --tmpfs /tmp:rw,nosuid,nodev,size=256m \
    --mount "type=bind,src=$mountpoint,dst=/work" \
    --mount "type=bind,src=$ANDROID_SDK_ROOT/emulator,dst=/opt/android/emulator,readonly" \
    --mount "type=bind,src=$ANDROID_SDK_ROOT/platform-tools,dst=/opt/android/platform-tools,readonly" \
    --mount "type=bind,src=$ANDROID_SDK_ROOT/system-images/android-35/default/x86_64,dst=/opt/android/system-images/android-35/default/x86_64,readonly" \
    --env HOME=/work --env ANDROID_SDK_ROOT=/opt/android --env ANDROID_AVD_HOME=/work/avd \
    --env XDG_RUNTIME_DIR=/work/xdg android-baseline:local "$phase" "$nonce" >/dev/null
  test "$(docker inspect -f '{{.HostConfig.NetworkMode}} {{.HostConfig.ReadonlyRootfs}} {{.Config.User}}' "$name")" = 'none true 65534:65534'
  docker start "$name" >/dev/null
  result=$(timeout 9m docker wait "$name") || { docker logs --tail 40 "$name"; exit 1; }
  docker logs --tail 40 "$name"
  test "$result" = 0
  docker rm "$name" >/dev/null
  sudo umount "$mountpoint"
  rm "$disk"
  test ! -e "$disk"
  echo "$phase guest stopped; disposable disk removed."
done
printf '%s\n' 'PASS: two offline Android boots; marker read on first disk and absent on fresh disk.'
