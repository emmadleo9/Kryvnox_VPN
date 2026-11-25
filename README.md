# `Kryvnox` VPN

**Free. Private. We Never Watch You.**

`Kryvnox` VPN is a free Android VPN built on **3 hops, 3 different protocols, 3 different countries**, with **7-minute automatic rotation**. No login. No account. No payment. No tracking.

---

## Architecture

| Layer             | Technology         | Purpose                                             |
| ----------------- | ------------------ | --------------------------------------------------- |
| UI                | Flutter (Dart)     | CONNECT button, presets, settings, leak test        |
| VPN Engine        | Go + sing-box      | Local daemon, all protocol chaining                 |
| TUN / Kill Switch | Android VpnService | Routes all traffic through tunnel, blocks leaks     |
| Storage           | Hive (Dart)        | Server configs, reputation scores, sticky IP timers |

---

## Core 9 Protocols

**Hop 1 — Entry (Near + Fast):** `WireGuard`, `AmneziaWG`, `OpenVPN`  
**Hop 2 — Middle (Fast + Different):** `Shadowsocks 2022`, `VLESS + Reality + XHTTP`, `VMess + WS`, `Hysteria2` / `TUIC`  
**Hop 3 — Exit (Stealthy, HTTPS-like):** `Trojan + TLS`, `ShadowTLS`

**3 Hard Rules:**
1. Never same protocol in one gateway
2. Never same country twice in one gateway
3. Hop 1 always near user (Pakistan / UAE / Singapore)

---

## Presets (3 buttons only)

- **WATCH** — Fast 2 hops. YouTube / 4K. Speed first.
- **BROWSE** — Balanced 3 hops. Default. Speed + privacy.
- **GHOST** — 3 hops, 3 continents. Privacy first.

---

## Privacy (Locked)

- No login. No account. No signup. No payment. No backend server.
- No analytics, no tracking, no ads SDK, no Firebase.
- DNS over HTTPS (Cloudflare / Quad9). Never ISP DNS.
- Kill switch: if VPN drops, internet is blocked (no leak).
- App opens, user taps CONNECT. That's it.

---

## Free Pool Sources

| Source           | Share | Protocol                     |
| ---------------- | ----- | ---------------------------- |
| VPNGate          | 60%   | OpenVPN (4000-7000 servers)  |
| GitHub v2rayfree | 25%   | VLESS / `Shadowsocks` / Trojan |
| GitHub v2ray-sub | 10%   | Backup list                  |
| PublicVPNList    | 5%    | Emergency backup             |

**Total pool: 50,000+ public configs.**

---

## Build Instructions

```powershell
# Install Flutter SDK first: https://docs.flutter.dev/get-started/install/windows
# Add Flutter to PATH, then:

cd D:\Kryvnox VPN\kryvnox_vpn
flutter pub get
flutter run        # Day 1: test on real Android phone

# Release APK for beta:
flutter build apk --release
```