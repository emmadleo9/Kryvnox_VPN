# KRYVNOX VPN — PROJECT WIKI

**Free. Private. We Never Watch You.**

---

## 1. Project Overview

Kryvnox VPN is an Android VPN application that lets you connect to VPN tunnels using public configuration pools or your own manually supplied configs. It runs a **local sing-box daemon (Go)** on the device to handle all protocol chaining — Flutter only builds the UI and sends JSON commands over stdin/stdout.

- **Display name:** Kryvnox VPN
- **Package name:** `kryvnox_vpn`
- **App ID:** `dev.kryvnox.vpn`
- **Version:** 1.0.1+4
- **License:** GNU GPL v3+
- **Min SDK:** 23
- **Target SDK:** 36

---

## 2. Core Architecture

```
Flutter (Dart UI)
    │ sends JSON commands
    ▼
Local sing-box daemon (Go)  ← stdin/stdout JSON IPC
    │ runs all protocol chaining on the device
    ▼
Android VpnService TUN interface
```

Flutter does **not** implement any VPN protocol itself. It only builds the UI, plans gateways, and sends JSON configuration to the local Go daemon which drives sing-box (v1.14.7).

---

## 3. Codebase Layout

```
D:\Kryvnox VPN\
├── README.md                 # Project README
├── PLAN_V2.md                # Full 20-day project plan
├── BUILD_GUIDE.md            # Build steps + Day 1 test procedure
├── LICENSE                   # GNU GPL v3+
├── WIKI.md                   # This file
├── .gitignore
├── daemon/
│   └── go/                   # Go sing-box daemon (stdin/stdout JSON IPC)
│       ├── main.go           # Daemon entry, message router, TUN/WFP control
│       ├── config.go         # sing-box JSON config builder
│       ├── go.mod            # Go module (sing-box v1.14.7)
│       ├── go.sum
│       ├── wfp_windows.go    # Windows Filtering Platform kill switch
│       ├── wfp_android.go    # Android kill switch
│       ├── is_elevated_*.go  # Privilege checks
│       ├── run_vulncheck.ps1
│       ├── vulncheck_result.txt
│       ├── kryvnox_daemon.exe # Built Windows daemon binary
│       └── wintun.dll        # Windows TUN driver
├── kryvnox_vpn/              # Flutter application
│   ├── pubspec.yaml          # Dependencies
│   ├── analysis_options.yaml
│   ├── lib/
│   │   ├── main.dart         # ConnectScreen, 3 connection modes, rotation, watchdog
│   │   ├── theme.dart        # Accent palettes, light/dark themes, i18n strings
│   │   ├── native/
│   │   │   ├── vpn_daemon_bridge.dart   # Dart ↔ Go daemon JSON bridge
│   │   │   └── kryvnox_core_ffi.dart    # FFI bindings (Rust native core)
│   │   ├── models/
│   │   │   ├── vpn_config.dart          # Server config + reputation score
│   │   │   ├── hop_config.dart          # Single hop in a gateway
│   │   │   ├── gateway.dart             # 3-hop gateway + hops
│   │   │   └── app_profile.dart         # Saved connection profile + split tunnel rules
│   │   ├── services/
│   │   │   ├── storage_service.dart     # Local JSON + secure vault storage
│   │   │   ├── app_settings.dart        # Persisted UI preferences
│   │   │   ├── ip_service.dart          # IP / country / city lookup + leak tests
│   │   │   ├── free_pool_manager.dart   # Public config pool lifecycle
│   │   │   ├── free_pool_scraper.dart   # Scrapes VPNGate / GitHub feeds
│   │   │   ├── sources.dart             # Feed definitions
│   │   │   ├── gateway_planner.dart     # 3-hop route planner (3 rules)
│   │   │   ├── singbox_config_builder.dart # Builds sing-box JSON from hops
│   │   │   ├── traffic_stats_store.dart # RX/TX byte counters
│   │   │   ├── crypto_service.dart      # Crypto helpers (vault keys, sealing)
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
│   └── kryvnox_core/         # Rust native core (Cargo) — latency probing, vault
│       ├── Cargo.toml
│       ├── Cargo.lock
│       └── src/
├── scripts/
│   └── build-libbox-android.ps1   # Rebuild sing-box Android AAR
└── .github/                  # CI / cloud build workflow
```

---

## 4. Technology Stack

| Layer | Implementation |
|-------|---------------|
| App UI & route logic | Flutter / Dart (`sdk: '>=3.3.0 <4.0.0'`) |
| VPN engine | Go sing-box daemon (`sing-box v1.14.7`) |
| Flutter ↔ daemon bridge | stdin/stdout JSON (`VpnDaemonBridge`, `MethodChannel`) |
| Android tunnel | Android `VpnService` + Java `KryvnoxVpnService` (`BIND_VPN_SERVICE`) |
| Local storage | Dart `flutter_secure_storage` + JSON files under app documents |
| HTTP client | `http` package (IP lookups, pool scraping) |
| Crypto | `cryptography`, `pointycastle`, `cipherlib` |
| FFI | `ffi` (native daemon calls) |
| Connectivity | `connectivity_plus` |
| Build | Flutter 3.50.1, Dart 3.14.0, AGP, Kotlin, Go 1.26 |

---

## 5. Core Protocols

| Hop | Role | Supported Protocols |
|-----|------|---------------------|
| Hop 1 — Entry | WireGuard, AmneziaWG, OpenVPN |
| Hop 2 — Middle | Shadowsocks 2022, VLESS+Reality+XHTTP, VMess+WS+TLS, Hysteria2/TUIC (QUIC) |
| Hop 3 — Exit | Trojan+TLS, ShadowTLS |

**Transport mandates:**
- VLESS = Reality + XHTTP (never VLESS on raw TCP)
- VMess = WS + TLS
- Trojan = TLS
- Hysteria2/TUIC = QUIC

---

## 6. The 3 Hard Rules

1. **Never same protocol** in one gateway.
2. **Never same country** twice in one gateway.
3. **Hop 1 always near user** (Pakistan / UAE / Singapore).

---

## 7. Connection Modes

| Mode | What it does |
|------|-------------|
| **Automatic** | Fetches public configs, plans a 3-hop route (entry → middle → exit), verifies egress IP, retries up to 3 routes. |
| **Manual** | Paste your own WireGuard or OpenVPN config and connect (1-hop). |
| **3 Hop** | Always builds a 3-hop chain using BROWSE preset rules (3 different protocols, 3 different countries). |
| **Manual 3-Hop** | You supply Hop 1 (WireGuard/OpenVPN), Hop 2 (VLESS/VMess/SS/Hysteria2/TUIC/AnyTLS), Hop 3 (Trojan/ShadowTLS) configs; the app assembles a real sing-box chain. |

---

## 8. Presets

| Preset | Description |
|--------|-------------|
| **WATCH** | Fast 2-hop chain, speed first. |
| **BROWSE** | Balanced 3-hop chain, default. |
| **GHOST** | 3-hop chain across 3 continents, privacy first. |

---

## 9. Features

- **WireGuard & OpenVPN manual connect** — paste a `.conf` / `.ovpn` profile and connect.
- **sing-box chained routing** — 3-hop (Entry → Middle → Exit) with distinct protocols and countries.
- **Public Free Pool** — scrapes VPNGate, GitHub v2ray collectors, and PublicVPNList; ping-filters (< 500ms), groups by protocol (up to 20 per type), shows up to 100 live configs.
- **Reputation scoring** — 0–100 score per server, auto-drops after 2 failures.
- **7-minute gateway rotation** — hot-swaps to a new gateway with egress IP verification and rollback on failure.
- **Connection watchdog** — detects TUN drops and auto-reconnects with the last known config.
- **Kill switch** — blocks non-TUN traffic when enabled (Android WFP / VpnService level).
- **IPv6 blocking** — optional IPv6 leak block.
- **DNS over HTTPS** — Cloudflare / Quad9 for sing-box tunnels.
- **Split tunneling** — per-app bypass or only-list rules.
- **Traffic statistics** — RX/TX byte counters per session.
- **QR config import** — scan or import WireGuard/OpenVPN configs via QR code.
- **Profile manager** — save, rename, delete, and switch between saved connection profiles.
- **Session timer** — live connected-duration counter.
- **IP / country / city display** — fetched via `ip-api.com`, auto-refreshes every 10 seconds while connected.
- **Auto-connect on boot** — optional restore of the last manual tunnel after reboot.
- **Multi-language UI** — English, Spanish, Russian, German (system default).
- **Accent themes** — Cyan, Violet, Emerald, Amber, Ice (light + dark mode).

---

## 10. Free Pool Sources

| Source | Share | Protocol | URL |
|--------|-------|----------|-----|
| VPNGate | 60% | OpenVPN | `https://www.vpngate.net/api/iphone/` |
| V2ray Collector | 25% | VLESS / SS / Trojan | `raw.githubusercontent.com/MohammadBahemmat/V2ray-Collector/main/all_servers.txt` |
| mfuu FreeProxies | 5% | Backup subscription | `raw.githubusercontent.com/mfuu/FreeProxies/master/sub` |
| SoliSpirit VLESS | 5% | VLESS | `raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/vless.txt` |
| SoliSpirit VMess | 5% | VMess | `raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/vmess.txt` |
| SoliSpirit Trojan | 5% | Trojan | `raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/trojan.txt` |
| SoliSpirit Shadowsocks | 5% | Shadowsocks | `raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/ss.txt` |

**Total: 50,000+ public configs.**

---

## 11. Data Models

### VpnConfig (`lib/models/vpn_config.dart`)
Represents a single VPN server configuration.
- `id` — Stable hash-based ID
- `name` — Human-readable name
- `protocol` — Protocol identifier (wireguard, openvpn, vless, vmess, trojan, shadowsocks, hysteria2, tuic, anytls, shadowtls)
- `country` — Country code
- `rawConfig` — Raw config text (WireGuard conf, OpenVPN profile, or subscription URI)
- `pingMs` — Latency in milliseconds
- `speedMbps` — Measured speed
- `uptimeMinutes` — Uptime tracking
- `failCount` — Consecutive failures (drop after 2)
- `reputationScore` — 0–100 score
- `lastSeen` — Last access timestamp
- `isWarmPool` — Warm pool candidate flag

### HopConfig (`lib/models/hop_config.dart`)
A single hop within a gateway.
- `id`, `hopNumber` (1/2/3), `protocol`, `country`, `configId`, `createdAt`

### Gateway (`lib/models/gateway.dart`)
A complete 3-hop route.
- `id`, `hops` (List<HopConfig>), `createdAt`, `expiresAt` (7 minutes), `isActive`

### AppProfile (`lib/models/app_profile.dart`)
A named, saved tunnel configuration profile.
- `id`, `name`, `protocol` (wireguard\|openvpn), `rawConfig`, `createdAt`, `lastUsed`

### SplitTunnelRules
Per-app routing rules stored in AppProfile.
- `bypass` — Package names excluded from tunnel
- `only` — Package names forced through tunnel

---

## 12. Services

| Service | Responsibility |
|---------|---------------|
| `storage_service.dart` | Encrypted local storage (JSON files or native vault via FFI) |
| `app_settings.dart` | Persisted UI preferences (theme, language, split tunnel, auto-connect) |
| `ip_service.dart` | IP/geolocation lookup, DNS leak test, WebRTC leak test |
| `free_pool_manager.dart` | Pool lifecycle: scrape, probe, deduplicate, store |
| `free_pool_scraper.dart` | Fetch and parse public VPN config feeds |
| `gateway_planner.dart` | 3-hop route planning with the 3 hard rules |
| `singbox_config_builder.dart` | Builds sing-box JSON config from hop configs |
| `traffic_stats_store.dart` | RX/TX byte counters per session |
| `crypto_service.dart` | Vault key derivation, sealing/opening, key rotation |
| `qr_config_import.dart` | QR config parsing |
| `vpn_daemon_bridge.dart` | Dart ↔ Go daemon JSON IPC bridge |
| `kryvnox_core_ffi.dart` | FFI bindings to Rust native core (latency probing, vault) |

---

## 13. Build & Test

### Prerequisites

| Tool | Version | Purpose |
|------|---------|---------|
| Flutter SDK | 3.50.1 | Dart UI framework |
| Dart | 3.14.0 | Language |
| Android SDK | API 36 | Android build tools |
| Go | 1.26+ | sing-box daemon compilation |
| Git | 2.x | Version control |
| Real Android phone | API 23+, USB debugging | Testing |

### From the `kryvnox_vpn` directory

```powershell
cd "D:\Kryvnox VPN\kryvnox_vpn"
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

The debug APK is written to:
```
kryvnox_vpn/build/app/outputs/flutter-apk/app-debug.apk
```

### Release APK

```powershell
flutter build apk --release
```

The release APK is written to:
```
kryvnox_vpn/build/app/outputs/flutter-apk/app-release.apk
```

### Rebuild the sing-box Android library (AAR)

```powershell
.\scripts\build-libbox-android.ps1
```

### Build the Go daemon (Windows)

```powershell
cd "D:\Kryvnox VPN\daemon\go"
go mod tidy
go build -o kryvnox_daemon.exe main.go
```

### Day 1 Test Procedure

1. Install the debug APK on a real Android phone (API 23+).
2. Note your real IP before connecting.
3. Paste a WireGuard `.conf` into the app (Manual mode) or tap Connect in Automatic mode.
4. Grant the VPN permission when prompted by the system.
5. Wait ~3 seconds — IP + Country should change from your real values.
6. **PASS** = IP + Country changed.  
   **FAIL** = IP unchanged or crash — fix, retest before Day 2.

---

## 14. Development Roadmap (20-Day Plan)

See [`PLAN_V2.md`](./PLAN_V2.md) for the full schedule.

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

## 15. Security & Limitations

- **Public servers are untrusted.** Their operators may observe or manipulate traffic. Do not treat a public config as a privacy or security guarantee.
- **Egress checks are limited.** Automatic mode retries routes and requires the public IP lookup to succeed before saving a route. This does not verify each peer independently or establish that a server is trustworthy.
- **Rotation validation is limited.** Rotation reloads a replacement sing-box config and checks egress IP. It does not confirm the IP changed or that every hop is healthy.
- **DNS behavior varies.** DoH applies to sing-box only; WireGuard DNS remains controlled by its supplied profile.
- **External services receive requests.** The app uses `ip-api.com` for IP/location lookups and contacts third-party hosts to fetch public config lists. Those services can receive device network request metadata.
- **Traffic counters are session-level only.** They do not capture payload contents or establish that a route is private.
- **For Android lockdown**, configure **Always-on VPN** and **Block connections without VPN** in system settings; do not assume the app kill-switch toggle implements full lockdown.

---

## 16. License

Copyright (C) 2026. The original Kryvnox project code is licensed under the GNU General Public License, version 3 or (at your option) any later version. See [`LICENSE`](./LICENSE) for the complete terms.

Third-party components (sing-box, wireguard-go, Flutter, Dart packages) remain under their respective licenses and retain their own copyright notices; this project license does not transfer their ownership.

---

*End of wiki.*