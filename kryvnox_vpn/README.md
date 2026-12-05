# Kryvnox VPN app

This directory contains the Flutter application and its Android VPN integration.
For the project overview, supported route behavior, security limitations, and
full build instructions, see the [repository README](../README.md).

Current release: **v1.4.0** — copy-to-clipboard on pool configs, manual 3-hop
configuration, protocol filter chips, ping-filtered pool, auto-mode crash fix,
and 3-hop diagnostics.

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
