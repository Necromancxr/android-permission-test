# Android permission test

A manually started test for a disposable Android 15 emulator on a standard public GitHub Actions runner. Its default mode uses synthetic data and installs no third-party app.

The guest boots twice. The first boot creates and reads a unique marker. The emulator is stopped, its writable disk is removed, and a fresh disk must boot without the marker. Both boots must pass network-denial checks. The emulator runs without a network interface beyond loopback at the container level, with guest radios disabled, a fixed-size work disk and read-only SDK mounts. KVM is the one host virtualization device passed through.

The optional release trial verifies the pinned public DroidBridge 0.5.9 APK, installs it in the offline guest, checks for a foreground launch and verifies removal on reset. The separate tap trial uses a disposable counter app to test Accessibility and revocation with the same authenticated request. Each trial mode requires its own approval. A run that stops during setup leaves tap and revocation unverified.

The runner requires internet to prepare public inputs before the guest starts. The workflow publishes no artifacts. Results apply to the emulator configuration and operations observed in that run.
