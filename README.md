# KRYVNOX VPN

**Free. Private. We Never Watch You.**

A minimal-to-advanced Android + Windows VPN client built with Flutter (Dart UI) + a local Go sing-box daemon. Supports WireGuard, OpenVPN, and sing-box chained routing (WireGuard → Shadowsocks/VLESS/VMess/Hysteria2/TUIC → Trojan/ShadowTLS), public free-pool scraping, 7-minute gateway rotation, kill switch, split tunneling, DoH, traffic stats, and QR config import.

<br />

![Flutter](https://img.shields.io/badge/Flutter-Dart%203.x-02569B?logo=flutter&logoColor=white)
![Android](https://img.shields.io/badge/Android-3DDC84?logo=android&logoColor=white)
![Windows](https://img.shields.io/badge/Windows-0078D6?logo=windows&logoColor=white)
![Go](https://img.shields.io/badge/Go-1.26-00ADD8?logo=go&logoColor=white)
![sing-box](https://img.shields.io/badge/sing--box-1.14.7-00ADD8)
![Version](https://img.shields.io/badge/Version-1.6.0-7C4DFF)
![Min SDK](https://img.shields.io/badge/Min%20SDK-23-00A8A8)
![Target SDK](https://img.shields.io/badge/Target%20SDK-36-00A8A8)

---

## What is Kryvnox?

Kryvnox VPN is an Android + Windows VPN application that lets you connect to VPN tunnels using public configuration pools or your own manually supplied configs. It runs a **local sing-box daemon (Go)** on the device to handle all protocol chaining — Flutter only builds the UI and sends JSON commands to the daemon (stdin/stdout, or authenticated localhost TCP when the daemon runs as the Windows service).

### Core design principles

- **No login, no account, no payment, no backend server.** The app opens and you tap Connect.
- **Never trust a free server.** Every public config is ping-scored, reputation-tracked, and dropped after 2 failures.
- **Never watch the user.** No analytics, no tracking, no ads SDK, no Firebase, no API keys.

### Connection modes

| Mode | What it does |
|------|-------------|
| **Automatic** | Fetches public configs, plans a 3-hop route (entry → middle → exit), verifies egress IP, retries up to 3 routes. |
| **Manual** | Paste your own WireGuard or OpenVPN config and connect (1-hop). |
| **3 Hop** | Always builds a 3-hop chain using BROWSE preset rules (3 different protocols, 3 different countries). |
| **Manual 3-Hop** | You supply Hop 1 (WireGuard/OpenVPN), Hop 2 (VLESS/VMess/SS/Hysteria2/TUIC/AnyTLS), Hop 3 (Trojan/ShadowTLS) configs; the app assembles a real sing-box chain. |

### Presets

- **WATCH** — Fast 2-hop chain, speed first.
- **BROWSE** — Balanced 3-hop chain, default.
- **GHOST** — 3-hop chain across 3 continents, privacy first.

---

## Features

- **WireGuard & OpenVPN manual connect** — paste a `.conf` / `.ovpn` profile and connect.
- **sing-box chained routing** — 3-hop (Entry → Middle → Exit) with distinct protocols and countries.
- **Public Free Pool** — scrapes VPNGate, GitHub v2ray collectors, and PublicVPNList; ping-filters (< 500ms), groups by protocol (up to 20 per type), shows up to 100 live configs.
- **Reputation scoring** — 0–100 score per server, auto-drops after 2 failures.
- **7-minute gateway rotation** — hot-swaps to a new gateway with egress IP verification and rollback on failure.
- **Connection watchdog** — detects TUN drops and auto-reconnects with the last known config.
- **Kill switch** — blocks non-TUN traffic when enabled (Android VpnService lockdown via `setLockdownEnabled`); enforced on WireGuard path. IPv6 optional block.
- **Sticky IP** — pins the egress IP for 30 minutes so banking/WhatsApp sessions survive rotation.
- **Force HTTPS + Warning Banner** — warns before leaving encrypted tunnels; banner shown on pool/automatic connect.
- **Trusted Apps** — per-app allow-list separate from split-tunnel bypass/only rules; trusted apps always route outside the VPN.
- **IPv6 blocking** — optional IPv6 leak block.
- **DNS over HTTPS** — Cloudflare / Quad9 for sing-box tunnels.
- **Split tunneling** — per-app bypass or only-list rules.
- **Traffic statistics** — RX/TX byte counters per session.
- **QR config import** — scan or import WireGuard/OpenVPN configs via QR code.
- **Profile manager** — save, rename, delete, and switch between saved connection profiles.
- **Session timer** — live connected-duration counter.
- **IP / country / city display** — fetched via `ip-api.com` (with fallback endpoints), auto-refreshes every 10 seconds while connected.
- **Auto-connect on boot** — optional restore of the last manual tunnel after reboot.
- **Multi-language UI** — English, Spanish, Russian, German (system default).
- **Accent themes** — Cyan, Violet, Emerald, Amber, Ice (light + dark mode).

---

## Technology

| Layer | Implementation |
|-------|---------------|
| App UI & route logic | Flutter / Dart (`sdk: '>=3.3.0 <4.0.0'`) |
| VPN engine | Go sing-box daemon (`sing-box v1.14.7`) |
| Flutter ↔ daemon bridge | JSON IPC — stdio, or authenticated localhost TCP to the Windows service (`VpnDaemonBridge`) |
| Android tunnel | Android `VpnService` + Java `KryvnoxVpnService` (`BIND_VPN_SERVICE`) |
| WireGuard on Windows TUN | `wireguard/windows`, `wintun` |
| Local storage | Dart `flutter_secure_storage` + encrypted JSON files under app documents |
| HTTP client | `http` package (IP lookups, pool scraping) |
| Crypto | `cryptography`, `pointycastle`, `cipherlib` |
| FFI | `ffi` (native daemon calls) |
| Build | Flutter 3.50.1, Dart 3.14.0, AGP, Kotlin, Go 1.26 |

### Core 9 protocols

- **Hop 1 — Entry:** WireGuard, OpenVPN
- **Hop 2 — Middle:** Shadowsocks 2022, VLESS+Reality+XHTTP, VMess+WS+TLS, Hysteria2/TUIC (QUIC)
- **Hop 3 — Exit:** Trojan+TLS, ShadowTLS

*Transports mandatory: VLESS = Reality + XHTTP, VMess = WS + TLS, Trojan = TLS, Hysteria2/TUIC = QUIC. Never VLESS on raw TCP.*

### The 3 hard rules

1. Never same protocol in one gateway.
2. Never same country twice in one gateway.
3. Hop 1 always near user (Pakistan / UAE / Singapore).

---

## Repository layout

```text
D:\Kryvnox VPN\
├── README.md                 # This file
├── PLAN_V2.md                # Full 20-day project plan
├── BUILD_GUIDE.md            # Build steps + Day 1 test procedure
├── LICENSE                   # GPL v3+
├── .gitignore
├── daemon/
│   └── go/                   # Go sing-box daemon (stdin/stdout JSON IPC)
│       ├── main.go           # Daemon entry, message router, TUN/WFP control
│       ├── config.go         # sing-box JSON config builder
│       ├── go.mod            # Go module (sing-box v1.14.7)
│       ├── go.sum
│       ├── wfp_windows.go    # Windows Filtering Platform kill switch
│       ├── wintun.dll        # Windows TUN driver
│       ├── kryvnox_daemon.exe# Built Windows daemon binary
│       ├── run_vulncheck.ps1
│       └── vulncheck_result.txt
├── kryvnox_vpn/              # Flutter application
│   ├── pubspec.yaml          # Dependencies (flutter, http, ffi, path_provider,
│   │                        # flutter_secure_storage, cryptography, pointycastle,
│   │                        # cipherlib, cupertino_icons)
│   ├── lib/
│   │   ├── main.dart         # ConnectScreen, 3 connection modes, rotation, watchdog
│   │   ├── theme.dart        # Accent palettes, light/dark themes, i18n strings
│   │   ├── native/
│   │   │   ├── vpn_daemon_bridge.dart   # Dart ↔ Go daemon JSON bridge
│   │   │   └── kryvnox_core_ffi.dart    # FFI bindings
│   │   ├── models/
│   │   │   ├── vpn_config.dart          # Server config + reputation score
│   │   │   ├── hop_config.dart          # Single hop in a gateway
│   │   │   ├── gateway.dart             # 3-hop gateway + hops
│   │   │   └── app_profile.dart         # Saved connection profile
│   │   ├── services/
│   │   │   ├── storage_service.dart     # Local JSON + secure storage
│   │   │   ├── ip_service.dart          # IP / country / city lookup (ipapi.co)
│   │   │   ├── free_pool_manager.dart   # Public config pool lifecycle
│   │   │   ├── free_pool_scraper.dart   # Scrapes VPNGate / GitHub feeds
│   │   │   ├── sources.dart             # Feed definitions
│   │   │   ├── gateway_planner.dart     # 3-hop route planner (3 rules)
│   │   │   ├── singbox_config_builder.dart # Builds sing-box JSON from hops
│   │   │   ├── app_settings.dart        # Persisted UI preferences
│   │   │   ├── traffic_stats_store.dart # RX/TX byte counters
│   │   │   ├── crypto_service.dart      # Crypto helpers
│   │   │   └── qr_config_import.dart    # QR config parsing
│   │   └── widgets/
│   │       ├── qr_import_sheet.dart
│   │       ├── profile_manager_sheet.dart
│   │       ├── split_tunnel_sheet.dart
│   │       └── traffic_stats_sheet.dart
│   ├── test/                 # Planner, parser, and config tests
│   ├── android/
│   │   └── app/
│   │       ├── src/main/
│   │       │   ├── AndroidManifest.xml      # VPN permissions + service
│   │       │   ├── java/dev/kryvnox/vpn/
│   │       │   │   └── KryvnoxVpnService.java  # Kill switch / TUN routing
│   │       │   ├── kotlin/.../MainActivity.kt  # Flutter entry + shortcut channel
│   │       │   └── res/                   # Themes, splash, icons
│   │       └── build.gradle
│   ├── windows/              # Windows runner (if building for desktop)
│   └── .dart_tool/
├── native/
│   └── kryvnox_core/         # Rust native core (Cargo)
│       ├── Cargo.toml
│       ├── Cargo.lock
│       └── src/
├── scripts/
│   └── build-libbox-android.ps1   # Rebuild sing-box Android AAR
└── .github/                  # CI / cloud build workflow
```

---

## Install on Windows

1. Download **`KryvnoxSetup.exe`** and run it — click **Yes** once on the Windows admin prompt (the only admin step, ever).
2. Open **Kryvnox VPN** from the Desktop or Start Menu.
3. Tap **Connect**. No admin prompts afterwards.

The installer registers the `KryvnoxDaemon` Windows service (runs as SYSTEM) and the app talks to it over authenticated localhost IPC, so the UI itself never needs admin rights. To remove: **Settings → Apps → Kryvnox VPN → Uninstall** — it stops the service and cleans up the tunnel adapter, WFP filters, and service data.

> The installer is currently unsigned, so SmartScreen may show a “Windows protected your PC” prompt on first run — choose **More info → Run anyway**.

---

## Build & test

### Prerequisites

| Tool | Version | Purpose |
|------|---------|---------|
| Flutter SDK | 3.50.1 | Dart UI framework |
| Dart | 3.14.0 | Language |
| Android SDK | API 36 | Android build tools |
| Go | 1.26+ | sing-box daemon compilation |
| Git | 2.x | Version control |
| Real Android phone | API 23+, USB debugging | Day 1+ testing |

Flutter is confirmed installed: `Flutter 3.50.1, Dart 3.14.0`.

### From the `kryvnox_vpn` directory

```powershell
cd "D:\Kryvnox VPN\kryvnox_vpn"
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

The debug APK is written to:

```text
kryvnox_vpn/build/app/outputs/flutter-apk/app-debug.apk
```

### Release APK

```powershell
flutter build apk --release
```

The release APK is written to:

```text
kryvnox_vpn/build/app/outputs/flutter-apk/app-release.apk
```

> **Release signing:** The Android release build currently uses the debug signing configuration. Set up a proper release keystore and signing config before distributing a release APK.

### Rebuild the sing-box Android library (AAR)

```powershell
.\scripts\build-libbox-android.ps1
```

This builds the pinned sing-box v1.14.7 library for ARMv7 and ARM64. Requires Android SDK licenses accepted and Go configured.

### Build the Go daemon (Windows)

```powershell
cd "D:\Kryvnox VPN\daemon\go"
go mod tidy
go build -o kryvnox_daemon.exe main.go
```

---

## Day 1 test procedure

1. Install the debug APK on a real Android phone (API 23+).
2. Note your real IP before connecting.
3. Paste a WireGuard `.conf` into the app (Manual mode) or tap Connect in Automatic mode.
4. Grant the VPN permission when prompted by the system.
5. Wait ~3 seconds — IP + Country should change from your real values.
6. **PASS** = IP + Country changed.  
   **FAIL** = IP unchanged or crash — fix, retest before Day 2.

---

## Security & limitations

- **Public servers are untrusted.** Their operators may observe or manipulate traffic. Do not treat a public config as a privacy or security guarantee.
- **Egress checks are limited.** Automatic mode retries routes and requires the public IP lookup to succeed before saving a route. This does not verify each peer independently or establish that a server is trustworthy.
- **Rotation validation is limited.** Rotation reloads a replacement sing-box config and checks egress IP. It does not confirm the IP changed or that every hop is healthy.
- **DNS behavior varies.** DoH applies to sing-box only; WireGuard DNS remains controlled by its supplied profile.
- **External services receive requests.** The app uses `ipapi.co` for IP/location lookups and contacts third-party hosts to fetch public config lists. Those services can receive device network request metadata.
- **Traffic counters are session-level only.** They do not capture payload contents or establish that a route is private.
- **For Android lockdown**, configure **Always-on VPN** and **Block connections without VPN** in system settings; do not assume the app kill-switch toggle implements full lockdown.

---

## Development roadmap (20-day plan)

See [`PLAN_V2.md`](./PLAN_V2.md) for the full schedule. Summary:

| Day | Focus |
|-----|-------|
| 1 | Flutter + Go daemon + 1-hop WireGuard + IP change |
| 2 | OpenVPN manual |
| 3 | 2-hop chain |
| 4 | 3-hop chain |
| 5 | Kill switch + Leak block + DoH |
| 6 | 3 Presets (WATCH / BROWSE / GHOST) |
| 7 | Rest + bug list |
| 8–9 | Auto Free Pool Scraper |
| 10 | Reputation Score + Warm Pool |
| 11 | Hot-Swap + 7-Min Rotation |
| 12 | Hop 1 Pinning + 3 Different Countries |
| 13 | Sticky IP + Split Tunneling |
| 14 | Polish UI + Logo + Warning Banner |
| 15–19 | Fix leaks/speed, final APK v0.1 Beta |
| 20 | Beta to 5 friends |

---

## License

Copyright (C) 2026. The original Kryvnox project code is licensed under the GNU General Public License, version 3 or (at your option) any later version. See [LICENSE](./LICENSE) for the complete terms.

Third-party components (sing-box, wireguard-go, Flutter, Dart packages) remain under their respective licenses and retain their own copyright notices; this project license does not transfer their ownership.
