# Kryvnox VPN

Kryvnox is a Flutter VPN app prototype with an Android WireGuard tunnel, public
configuration discovery, a three-hop gateway planner, and traffic statistics.
The planner currently selects candidate hops; it does not yet create a
three-hop tunnel. Android connections currently use WireGuard only.

## Development

From `kryvnox_vpn`, run:

```powershell
flutter pub get
flutter test
```

The Android app depends on a generated sing-box `libbox-legacy.aar`. On Windows,
build and install it with:

```powershell
..\scripts\build-libbox-android.ps1
```

The build produces ARMv7 and ARM64 native libraries. GitHub Actions performs
the same build before testing and packaging the debug APK.

The sing-box library is licensed under GPL-3.0. Review its license and
distribution obligations before releasing an app that includes it.
