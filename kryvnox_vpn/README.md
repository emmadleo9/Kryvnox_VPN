# Kryvnox VPN

> Multi-hop Android VPN with public configuration discovery, three-hop gateway routing, and sing-box v1.14.7 TUN engine integration.

[![Flutter](https://img.shields.io/badge/Flutter-3.50.1-blue?logo=flutter)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-3.x-blue?logo=dart)](https://dart.dev)
[![Android](https://img.shields.io/badge/Android-SDK%2036-green?logo=android)](https://developer.android.com)
[![sing-box](https://img.shields.io/badge/sing--box-v1.14.7-purple?logo=go)](https://github.com/SagerNet/sing-box)
[![License](https://img.shields.io/badge/License-GPL--3.0-lightgray)](LICENSE)

---

## What it is

Kryvnox VPN is a Flutter-based Android VPN client that chains traffic through a **three-hop gateway**: an entry point (WireGuard or VPNGate OpenVPN) → an encrypted middle proxy hop → an encrypted exit proxy hop, all tunneled through a sing-box-powered VpnService TUN interface on Android.

It discovers public configurations, plans multi-protocol three-country routes, compiles them into sing-box v1.14.7 JSON configs, and starts/stops/rotates the Android tunnel engine with rollback-safe gateway rotation.

---

## Tech stack

| Layer | Technology | Purpose |
|-------|-----------|---------|
| **UI** | Flutter 3.50.1 / Dart 3.x | Cross-platform mobile UI |
| **Android tunnel** | Android VpnService (API 36) | TUN interface creation & routing |
| **Proxy engine** | sing-box v1.14.7 (libbox-legacy.aar) | Outbound proxy chain & DNS resolution |
| **Native bindings** | Go (gomobile / gobind) | sing-box Java/Kotlin bindings |
| **WireGuard** | WireGuard Android tunnel 1.0.20260102 | Entry-point VPN tunnel |
| **Config parsing** | Pure Dart | VPNGate, v2rayfree, Shadowsocks, etc. |
| **Storage** | Flutter file-based storage | Config, gateway, and hop persistence |
| **Build** | Gradle AGP 9.1.1 / Kotlin 2.4.10 | Android APK assembly |
| **ABIs** | armeabi-v7a + arm64-v8a | Dual-architecture native libs |

---

## Route topology

```mermaid
flowchart LR
    subgraph Device["Android Device"]
        UI[Flutter UI]
        TUN[sing-box TUN Interface<br/>kryvnox / 172.19.0.1/30]
        VS[VpnService]
    end

    subgraph Hops["Three-Hop Gateway Chain"]
        H1[Hop 1 - Entry<br/>WireGuard / OpenVPN VPNGate]
        H2[Hop 2 - Middle<br/>VLESS / VMess / SS2022 / Hysteria2 / AnyTLS]
        H3[Hop 3 - Exit<br/>Trojan / ShadowTLS]
    end

    UI -->|config| VS
    VS --> TUN
    TUN -->|detour| H3
    H3 -->|detour| H2
    H2 -->|detour| H1
    H1 -->|egress| Internet[(Internet)]
```

**Chain rule:** hop 2 detours through hop 1; hop 3 detours through hop 2; device traffic routes through the TUN into hop 3.

---

## Supported protocols

| Role | Supported | Rejected (not integrated) |
|------|-----------|---------------------------|
| **Hop 1 (entry)** | WireGuard, OpenVPN (constrained VPNGate profile) | IPSec/IKEv1, SoftEther, AmneziaWG, TINC, OpenVPN w/ external cert/key files |
| **Hop 2 (middle)** | VLESS, VMess, Shadowsocks AEAD/2022, Hysteria2, AnyTLS | SOCKS4/5, Shadowsocks plugins |
| **Hop 3 (exit)** | Trojan, ShadowTLS | Trojan-Go |

SOCKS proxies are **never** labeled as encrypted VPN hops. Protocols not integrated and tested are explicitly rejected, never silently pretended.

---

## Key features

- **Three-hop gateway planner** — selects unique protocol + country hops with nearby entry preference
- **Public config discovery** — VPNGate, v2rayfree, and other public source scraping with per-source limits
- **sing-box v1.14.7 Android runtime** — TUN descriptor, socket protection, DNS-over-HTTPS, engine lifecycle, stop/reload
- **Rollback-safe rotation** — replacement validated before route switch; previous route retained; egress IP checked; serialization lock prevents concurrent rotations
- **Traffic stats sheet** — per-session byte counters
- **Settings** — kill-switch, IPv6-block, DoH (labeled where not enforced)
- **WireGuard Day-1 config paste** — manual WireGuard config import

---

## Development

From `kryvnox_vpn`:

```powershell
flutter pub get
flutter test
flutter analyze
```

### Build the sing-box AAR

```powershell
..\scripts\build-libbox-android.ps1
```

Produces `kryvnox_vpn/android/app/libs/libbox-legacy.aar` with both `jni/armeabi-v7a/libbox.so` and `jni/arm64-v8a/libbox.so`.

### Build the Android APK

```powershell
flutter build apk --debug
```

Output: `build/app/outputs/flutter-apk/app-debug.apk`

**ABI verification:** The generated `libbox-legacy.aar` contains both `jni/armeabi-v7a/libbox.so` and `jni/arm64-v8a/libbox.so`.

---

## Security limitations (honest)

- Tunnel startup only proves the engine accepted the config and established its interface. It does **not** prove public peers are reachable, trustworthy, or safe.
- Rotation reloads a replacement profile but does **not** preflight peer reachability. Egress IP change is checked; individual hop health is **not**.
- Kill-switch, IPv6-block, and DoH preferences are **not all enforced** for every connection type. The UI labels them as "not enforced" where applicable.
- Public VPN endpoints are treated as untrusted. **No anonymity or guaranteed privacy is promised.**
- Do not use third-party public configs to access systems without authorization.

---

## License caveats

The sing-box library is licensed under **GPL-3.0**. Review its license and distribution obligations before releasing an app that includes it.

---

*Kryvnox VPN — multi-hop, protocol-honest, limitation-transparent.*
