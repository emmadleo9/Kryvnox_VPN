<div align="center">

# KRYVNOX VPN

### An experimental Android VPN client with configurable, chained routes.

Built with Flutter, Android `VpnService`, WireGuard, and sing-box.

<br />

![Flutter](https://img.shields.io/badge/Flutter-Dart%203.x-02569B?logo=flutter&logoColor=white)
![Android](https://img.shields.io/badge/Platform-Android-3DDC84?logo=android&logoColor=white)
![Version](https://img.shields.io/badge/Version-1.4.0-7C4DFF)
![ABIs](https://img.shields.io/badge/Android%20ABIs-ARMv7%20%7C%20ARM64-00A8A8)

</div>

---

## What is Kryvnox?

Kryvnox is an Android VPN client project for connecting a manually supplied
WireGuard profile or building a three-hop route from public VPN and proxy
configurations. Its Flutter interface talks to Android's VPN service, while the
native tunnel layer uses WireGuard or the sing-box Android runtime.

The project is experimental. A tunnel starting successfully does **not** prove
that a remote endpoint is reachable, trustworthy, or suitable for sensitive
traffic. Read [Security and limitations](#security-and-limitations) before
using public configurations.

## What's New in v1.4.0

- **Copy-to-clipboard on every pool config** — tap the clipboard icon on any
  Free Pool entry to copy its raw config text to the clipboard.
- **Manual 3-hop configuration** — paste three configs yourself (Hop 1 entry,
  Hop 2 middle, Hop 3 exit) in a dedicated bottom sheet and connect.
- **Protocol filter chips** — filter the Free Pool by protocol type: All,
  OpenVPN, VLESS, VMess, Shadowsocks, Trojan, Hysteria2, TUIC, ShadowTLS,
  AnyTLS. Up to 20 configs shown per protocol.
- **Ping-filtered pool** — only configs with ping under 500ms (or unknown ping)
  are displayed; dead 9999ms entries are removed.
- **Auto-mode crash fix** — defensive empty-pool checks, no late variables, and
  a 1-hop WireGuard fallback when a 3-hop route cannot be built.
- **3-hop diagnostics** — protocol and country counts are shown before
  connection, with up to 5 route attempts and detailed error messages.

## Route design

The planner builds a distinct-protocol, distinct-country chain:

```mermaid
flowchart LR
    Device[Android device] --> TUN[Android VPN TUN]
    TUN -->     Entry[Entry hop<br/>WireGuard or OpenVPN]
    Entry --> Middle[Middle hop<br/>VLESS, VMess, Shadowsocks,<br/>Hysteria2, AnyTLS, or TUIC]
    Middle --> Exit[Exit hop<br/>Trojan or ShadowTLS]
    Exit --> Internet[Internet]
```

For a planned gateway, the app requires three configs with known, different
countries and three different protocols. The entry hop prefers Pakistan, UAE, or
Singapore when a suitable config is available, then falls back to another
available country. These are selection rules—not a guarantee that every chosen
server works or that a route is anonymous.

**Connection modes:**
- **Automatic** — refreshes public config sources, chooses a compatible
  three-hop route, and retries source discovery if needed. Tries up to five
  distinct routes and keeps one only after an egress IP lookup succeeds.
- **Manual** — paste and save your own WireGuard profile.
- **3 Hop** — manual three-hop configuration: paste Hop 1 (entry),
  Hop 2 (middle), and Hop 3 (exit) configs and connect.

**Presets:** WATCH (2-hop, speed first), BROWSE (3-hop balanced, default), and
GHOST (3-hop, 3 continents, privacy first) are applied when building routes in
Automatic mode.

## Features

- **Automatic, Manual, and 3 Hop connection modes** — saved on the device.
- **Public config discovery** — fetch and locally store configs from seven
  enabled feeds, with per-source status reporting and copy-to-clipboard on every
  pool entry.
- **Three-hop route planning** — choose compatible entry, middle, and exit
  configs and assemble a sing-box configuration.
- **Periodic route rotation** — attempts a sing-box gateway rotation every
  seven minutes while connected. The user can pause or resume attempts.
- **Connection diagnostics** — display the current public IP and location,
  auto-fetched 3 seconds after connect and every 10 seconds while connected;
  run an IP/DNS lookup; view traffic counters.
- **Local config persistence** — app configs and gateway state are stored in
  files in the app's documents directory.

The connection mode is saved on the device. Automatic mode can only connect if
the public pool contains configs compatible with the supported route planner;
it does not guarantee that any route will be available.

## Protocol support

| Route role | Supported by the three-hop planner |
|---|---|
| Entry | WireGuard; supported OpenVPN profiles (including VPNGate profiles with required material inline) |
| Middle | VLESS, VMess, Shadowsocks, Shadowsocks 2022, Hysteria2, AnyTLS, TUIC |
| Exit | Trojan, ShadowTLS |

Other formats are not part of the three-hop planner. For example, SOCKS proxies,
AmneziaWG, IPSec/IKE, SoftEther, and external-file OpenVPN profiles are not
supported as gateway hops.

## Public configuration sources

The app fetches enabled sources when the user requests a pool refresh. They
currently include [VPNGate](https://www.vpngate.net/),
[V2ray Collector](https://github.com/MohammadBahemmat/V2ray-Collector),
[mfuu FreeProxies](https://github.com/mfuu/FreeProxies), and
[SoliSpirit/v2ray-configs](https://github.com/SoliSpirit/v2ray-configs), with
separate VLESS, VMess, Trojan, and Shadowsocks feeds. A VPNGate backup source
is present but disabled by default.

These are third-party lists of public configurations, not Kryvnox-operated
servers. Entries are parsed and stored; pool refresh is **not** a reliability,
security, or reachability audit.

## Technology

| Component | Implementation |
|---|---|
| App UI and route logic | Flutter / Dart |
| Android VPN integration | Android `VpnService`, Java, and Kotlin |
| WireGuard tunnel | WireGuard Android tunnel library |
| Chained proxy engine | sing-box v1.14.7 Android `libbox` runtime |
| Native libraries | `armeabi-v7a` (32-bit ARM) and `arm64-v8a` |
| Local persistence | JSON files under app-private documents storage |

The Android APK targets ARMv7 and ARM64. The repository also contains a Go
daemon under `daemon/go`; Android tunnel operation uses the native Android VPN
service and does not require that desktop daemon.

## Build and test

### Prerequisites

- Flutter SDK and Dart (the package requires Dart `>=3.3.0 <4.0.0`)
- Android SDK / Android build tools for API 36
- Android SDK licenses accepted
- Go 1.26 or newer only if rebuilding the sing-box AAR

### Run the checks and build a debug APK

From the repository root in PowerShell:

```powershell
Set-Location .\kryvnox_vpn
flutter pub get
flutter test
flutter analyze
flutter build apk --debug
```

The APK is written to:

```text
kryvnox_vpn/build/app/outputs/flutter-apk/app-debug.apk
```

### Build a release APK

```powershell
Set-Location .\kryvnox_vpn
flutter build apk --release
```

The release APK is written to:

```text
kryvnox_vpn/build/app/outputs/flutter-apk/app-release.apk
```

### Rebuild the sing-box Android library

The repository includes `kryvnox_vpn/android/app/libs/libbox-legacy.aar`.
To regenerate it, configure the Android SDK and Go, accept the Android SDK
licenses, then run this script from the repository root:

```powershell
.\scripts\build-libbox-android.ps1
```

The script builds the pinned sing-box v1.14.7 library for ARMv7 and ARM64.

> **Release signing:** The Android release build currently uses the debug
> signing configuration. Set up a proper release keystore and signing config
> before distributing a release APK.

## Security and limitations

- **Public servers are untrusted.** Their operators may observe or manipulate
  traffic that reaches them. Do not treat a public config as a privacy or
  security guarantee.
- **Egress checks are limited.** Automatic mode retries up to five candidate
  routes and requires the public IP lookup to succeed before saving a route.
  This does not verify each peer independently or establish that a server is
  trustworthy. Manual mode does not perform this route check.
- **Rotation has limited validation.** Rotation reloads a replacement sing-box
  config and checks whether an egress IP lookup succeeds. It does not confirm
  that the IP changed or that every hop is healthy.
- **Kill switch and IPv6 blocking are not enforced.** The settings screen says
  so. For Android lockdown, configure **Always-on VPN** and **Block
  connections without VPN** in system settings; do not assume the app toggle
  implements it.
- **DNS behavior varies by connection type.** The DoH setting is labeled
  sing-box-only; manual WireGuard DNS is controlled by its supplied profile.
- **External services receive requests.** The app uses `ipapi.co` for public
  IP/location lookups and `dnsleaktest.com` for the DNS lookup, and contacts
  third-party hosts to fetch public config lists. Those services can receive
  the device's network request metadata.
- **Traffic counters are not per-hop telemetry.** They do not capture payload
  contents or establish that a route is private.

## Repository layout

```text
.
├── kryvnox_vpn/
│   ├── lib/                         # Flutter UI, models, and services
│   ├── android/app/src/main/         # Android VPN service and native bridge
│   ├── android/app/libs/             # sing-box Android AAR
│   └── test/                         # Planner, parser, and config tests
├── daemon/go/                        # Go daemon implementation
└── scripts/build-libbox-android.ps1  # Rebuild the pinned Android AAR
```

## License

Copyright (C) 2026 emmadleo9. The original Kryvnox project code is licensed
under the GNU General Public License, version 3 or (at your option) any later
version. See [LICENSE](./LICENSE) for the complete terms.

Third-party components remain under their respective licenses and retain their
own copyright notices; this project license does not transfer their ownership.
