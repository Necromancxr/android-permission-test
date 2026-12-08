# Android permission test

A manually started baseline for a disposable Android 15 emulator on a standard public GitHub Actions runner. It uses synthetic data and installs no third-party app.

The guest boots twice. The first boot creates and reads a unique marker. The emulator is stopped, its writable disk is removed, and a fresh disk must boot without the marker. Both boots must pass network-denial checks. The emulator runs without a network interface beyond loopback at the container level, with guest radios disabled, a fixed-size work disk and read-only SDK mounts. KVM is the one host virtualization device passed through.

The runner requires internet to prepare tooling before the guest starts. A passing baseline describes this configuration and these observations. Application behavior, permission revocation and real-device compatibility need separate tests. The workflow publishes no artifact.
