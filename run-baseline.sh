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
input_mount=()
if [[ "${TAP_TRIAL:-false}" = true ]]; then
  test "${RELEASE_TRIAL:-false}" = true
  bash build-counter.sh "$root"
fi
if [[ "${RELEASE_TRIAL:-false}" = true ]]; then
  apk="$root/fixture.apk"
  curl --fail --silent --show-error --location --max-redirs 3 --proto '=https' --proto-redir '=https' \
    --max-time 120 --max-filesize 40644032 --output "$apk" \
    'https://github.com/zephyr7030/DroidBridge/releases/download/apk-v0.5.9/droidbridge-0.5.9-arm64-v8a.apk'
  test "$(stat -c %s "$apk")" = 40644032
  echo "d003fe2a7aa0d96426310415f7305c66412f46a370e8abbb21d7b4e702b33d24  $apk" | sha256sum --check --status
  chmod 0444 "$apk"
fi
nonce=$(cat /proc/sys/kernel/random/uuid)
old_uuid=''
seed_result=0
for phase in seed fresh; do
  test ! -e "$disk"
  truncate -s 10G "$disk"
  mkfs.ext4 -q -F -m 0 "$disk"
  uuid=$(blkid -s UUID -o value "$disk")
  test -n "$uuid" && test "$old_uuid" != "$uuid"
  old_uuid="$uuid"
  sudo mount -o loop,nodev,nosuid "$disk" "$mountpoint"
  sudo chown 65534:65534 "$mountpoint"
  if [[ "${RELEASE_TRIAL:-false}" = true && "$phase" = seed ]]; then
    input_mount=(--mount "type=bind,src=$apk,dst=/fixture.apk,readonly")
    if [[ "${TAP_TRIAL:-false}" = true ]]; then
      input_mount+=(--mount "type=bind,src=$root/counter.apk,dst=/counter.apk,readonly")
    fi
  else
    input_mount=()
  fi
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
    "${input_mount[@]}" --env RELEASE_TRIAL="${RELEASE_TRIAL:-false}" --env TAP_TRIAL="${TAP_TRIAL:-false}" \
    --env XDG_RUNTIME_DIR=/work/xdg android-baseline:local "$phase" "$nonce" >/dev/null
  test "$(docker inspect -f '{{.HostConfig.NetworkMode}} {{.HostConfig.ReadonlyRootfs}} {{.Config.User}}' "$name")" = 'none true 65534:65534'
  docker start "$name" >/dev/null
  result=$(timeout 9m docker wait "$name") || { echo 'Guest observation timed out.'; exit 1; }
  if [[ "${RELEASE_TRIAL:-false}" = true ]]; then
    # Do not relay untrusted guest output to a public job log.
    docker logs "$name" > "$root/guest-output" 2>&1
    for statement in \
      "$phase: Android 35 x86_64 booted; offline checks and synthetic marker check passed." \
      'Exact APK installed in emulator without automatic runtime permission grants.' \
      'DroidBridge launcher reached the foreground; its process remained alive.' \
      'Android granted Accessibility through its visible settings.' \
      'Guest-local listener confirmed; tunnel shown unconfigured; unauthenticated request denied.' \
      'Authenticated DroidBridge tap changed fixture counter from zero to one.' \
      'Accessibility revoked: same request explicitly refused, same live process, counter still one.' \
      'Android displayed its permission prompt; no grant issued.' \
      'Stopped and uninstalled. Package list, Accessibility settings and synthetic marker checked.' \
      'Fresh guest: package and Accessibility service absent.'; do
      if grep -Fxq "$statement" "$root/guest-output"; then echo "$statement"; fi
    done
    if [[ "${TAP_TRIAL:-false}" = true ]]; then
      # Only fixed diagnostic names; never display app-supplied exceptions or UI text.
      grep -Ex 'Home connection row (clipped|absent|ready)' "$root/guest-output" | sort -u | head -3 || true
      grep -Ex 'Connection page labels [012] [012] [012]' "$root/guest-output" | sort -u | head -27 || true
      grep -Ex 'Local row shape (view|switch|compound|other) [01]{4} (label|child|parent|sibling|peer) (right|overlap)' "$root/guest-output" | sort -u | head -64 || true
      grep -Ex 'Test stopped at (grant|service switch|named consent|setup|welcome|local choice|device choice|choice next|runtime ready|local switch|local title|endpoint field|enable label|enable row|notification decision|token|finish setup|open connections|tunnel page|tunnel row|tunnel status|binding|authentication|observe|tap|revoke|denial|cleanup)' "$root/guest-output" || true
    fi
    if [[ "$result" != 0 ]]; then echo "$phase guest checks did not complete."; fi
  else
    docker logs --tail 40 "$name"
  fi
  if [[ "$phase" = seed ]]; then seed_result=$result; else test "$result" = 0; fi
  docker rm "$name" >/dev/null
  sudo umount "$mountpoint"
  rm "$disk"
  test ! -e "$disk"
  echo "$phase guest stopped; disposable disk removed."
done
test "$seed_result" = 0
printf '%s\n' 'PASS: two offline Android boots; marker read on first disk and absent on fresh disk.'
