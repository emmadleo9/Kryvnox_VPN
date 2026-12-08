# Kryvnox VPN app

This directory contains the Flutter application and its Android VPN integration.
For the project overview, supported route behavior, security limitations, and
full build instructions, see the [repository README](../README.md).

Current release: **v1.4.0** — connection watchdog with auto-reconnect, free pool
fetch fix (tunnel bypass + background isolate save), Rust core FFI (Windows kill
switch via WFP, Tokio concurrent probing), manual 3-hop configuration, protocol
filter chips, copy-to-clipboard on pool configs, encryption at rest, and all 16
Dependabot vulnerabilities resolved.

## Local checks

Run these commands from this directory:

```powershell
flutter pub get
flutter test
flutter analyze
flutter build apk --debug
```

The debug APK is written to
`build/app/outputs/flutter-apk/app-debug.apk`.

The release APK is written to
`build/app/outputs/flutter-apk/app-release.apk`.

## Android compatibility

Targets ARMv7 and ARM64. Supports Android API 26 (Android 8) through current.
`foregroundServiceType="vpn"` is used only on API 34+; on older versions the
service runs as a foreground special-use service with `stopWithTask="false"`.
