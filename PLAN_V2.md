# KRYVNOX VPN — COMPLETE PLAN v2

*Project Name:* Kryvnox VPN
*Tagline:* Free. Private. We Never Watch You.
*Logo:* Neon K, cyan + pink, dark background
*Display Name:* Kryvnox VPN
*Package:* `kryvnox_vpn`
*App ID:* `dev.kryvnox.vpn`

---

## *1. CORE ARCHITECTURE (FIXED)*

Flutter (Dart UI) → controls → **Local sing-box daemon (Go)** → 3 hops

*NOT* Dart sockets. *NOT* `flutter_singbox_client` copy-paste.  
Flutter only builds UI and sends commands to the local Go daemon via FFI / platform channel. sing-box does all protocol chaining on the device.

---

## *2. CORE IDEA*

Free + 3 Hops + 3 Different Protocols + 7-Min Rotation + No Watching.

User only installs app. No Docker. No other apps. No login.

We own no private servers. Only public pool. Because we own nothing, we can't see data, we're not responsible for it.

Every 7 minutes: destroy old gateway, build NEW gateway with 3 NEW locations + NEW random combo.

Example:
- Gateway 1: OpenVPN → Shadowsocks → Trojan
- Gateway 2: WireGuard → VLESS+Reality → ShadowTLS
- Gateway 3: WireGuard → Shadowsocks → Trojan+TLS

---

## *3. THE 2 CODES (LOCKED)*

*Code 1:* We never watch the user to protect the user.  
*Code 2:* We never trust a free server. Test it, score it, drop it if it fails.

---

## *4. LANGUAGES - LOCKED*

| Layer | Language | Purpose |
|-------|----------|---------|
| UI | **Dart** (Flutter) | UI, CONNECT button, presets, settings, leak test screen |
| VPN Engine | **Go** | sing-box library, all 9 protocols, local daemon |
| Daemon glue | **Go** + FFI | Connects Dart UI to sing-box engine |
| Storage | **Dart** (Hive / SQLite) | Server configs, reputation scores, sticky IP timers |
| Background | **Dart** (isolate / workmanager) | Auto-scraper, pinging, rotation |

*NOT:* Kotlin, Java, Python for the VPN itself. Android `VpnService` used only for kill switch / TUN routing.

---

## *5. FREE POOL - WHERE SERVERS COME FROM*

| Source | Share | Protocol | Detail |
|--------|-------|----------|--------|
| VPNGate | 60% | OpenVPN | 4000-7000 servers, Tsukuba University, Public CSV API |
| GitHub v2rayfree | 25% | VLESS / SS / Trojan | ~130 nodes/day, daily subscription link |
| GitHub v2ray-sub | 10% | Mixed | 1153 subs, 112 repos, backup |
| PublicVPNList | 5% | Mixed | Speed-tested, emergency backup |

**Total pool: 50,000+ public configs.**

---

## *6. CORE 9 PROTOCOLS ONLY*

**Hop 1 — Entry, Near + Fast:**  
WireGuard, AmneziaWG, OpenVPN

**Hop 2 — Middle, Fast + Different Protocol:**  
IKEv2, Shadowsocks 2022, VLESS + Reality + XHTTP, VMess + WS, Hysteria2 / TUIC

**Hop 3 — Exit, Stealthy, Looks Like HTTPS:**  
Trojan + TLS, ShadowTLS

*Transports are mandatory:*
- VLESS = Reality + XHTTP (best stealth for Pakistan)
- VMess = WebSocket + TLS
- Trojan = TLS (already looks like HTTPS)
- Hysteria2 / TUIC = QUIC
- **Never** build VLESS on raw TCP — blocked in 1 day.

---

## *7. THE 3 HARD RULES*

1. **Never same protocol** in one gateway.
2. **Never same country twice** in one gateway.
3. **Hop 1 always near user:** Pakistan / UAE / Singapore.

**Ghost Mode:** 3 hops, 3 continents.

---

## *8. 8 ADD-ONS (ALL IMPLEMENTED IN v2)*

1. **Kill Switch + Leak Block** — Native Android `VpnService.Builder` + block all non-TUN traffic. Not a Dart toggle.
2. **Reputation Score** — Score 0-100 per server (ping + speed + uptime). Drop if fails 2 times. Stored locally.
3. **Presets** — Only 3 buttons: WATCH (fast 2 hops), BROWSE (balanced 3 hops), GHOST (max 3 hops, 3 continents).
4. **DoH + Cache** — DNS over HTTPS (Cloudflare / Quad9). Never ISP DNS.
5. **Hop 1 Pinning** — Hop 1 always near user.
6. **Force HTTPS + Warning Banner** — If site is HTTP, show warning.
7. **User-Chosen Split Tunneling** — User picks which app bypasses VPN. NO auto-detection.
8. **Sticky IP for Trusted Apps** — Bank, WhatsApp keep same IP for 30 min, no rotation. No CAPTCHA hell.

*Plus:*
- **Hot-Swap** — If one hop dies, replace only that hop, do NOT disconnect all.
- **Warm Pool** — Always keep 3 tested configs ready before 7-min rotation. Pre-ping next 3 candidates.

---

## *9. PRESETS (v0.1 Locked)*

- **WATCH** — Fast 2 hops. YouTube / 4K. Speed first.
- **BROWSE** — Balanced 3 hops. Default. Speed + privacy.
- **GHOST** — Random 3 continents, 3 hops. Privacy first.

*Exit Country Picker:* NOT in v0.1. Comes v0.2.

---

## *10. UI — 2 SCREENS ONLY*

**Screen 1:** Logo + Big CONNECT button + Current IP + Country + Preset selector (Watch / Browse / Ghost)  
**Screen 2:** Settings only — Split Tunneling list, Trusted Apps list, Kill Switch ON/OFF toggle

*Built-in Leak Test Screen:* IP + DNS + WebRTC check inside app (not browserleaks.com).

No onboarding tutorial. No login page.

---

## *11. PRIVACY / NO-LOGIN*

- No login. No account. No signup. No payment. No backend server. No database on server.
- App opens, user taps CONNECT.
- No analytics, tracking, ads SDK, Firebase Analytics, or crashlytics sending user data.
- No API keys needed. VPNGate is public CSV. GitHub v2rayfree is public link. DoH is free, no key.

---

## *12. STORAGE LAYER (NEW IN v2)*

Local database (Hive or `sqflite`) stores:
- Server configs (WireGuard, OpenVPN, VLESS, Trojan, etc.)
- Reputation score 0-100 per server
- Last-seen timestamp
- Fail count (drop after 2 failures)
- Sticky IP timers (30 min for trusted apps)
- Warm pool candidates

---

## *13. BUILD SCHEDULE (20-DAY FAST TRACK)*

**Day 1:** Flutter project + local sing-box Go daemon + CONNECT UI. **1-hop WireGuard ONLY.** Prove sing-box runs on real phone. Manual paste 1 WireGuard config. Show IP change. STOP.

**Day 2:** Add OpenVPN manual (WireGuard OR OpenVPN separately).

**Day 3:** Chain 2 hops via local sing-box daemon.

**Day 4:** Chain 3 hops via local sing-box daemon.

**Day 5:** Kill Switch + Leak Block + DoH. Built-in leak test.

**Day 6:** 3 Presets (Watch / Browse / Ghost).

**Day 7:** REST — test all day, deliver bug list.

**Day 8-9:** Auto Free Pool Scraper (VPNGate CSV + v2rayfree daily, background isolate).

**Day 10:** Reputation Score + warm pool (3 tested configs ready).

**Day 11:** Hot-Swap + 7-Min Rotation (only rotate to tested warm configs).

**Day 12:** Hop 1 Pinning + 3 Different Countries Rule.

**Day 13:** Sticky IP + Split Tunneling (user-chosen only).

**Day 14:** Polish UI + Logo + Warning Banner.

**Day 15-19:** Fix leaks, fix speed, build final APK v0.1 Beta ("For Browsing, Not Life-Or-Death. Free Beta. No logs.").

**Day 20:** Give to 5 friends by Dec 9.

**Rules:** One OS at a time. Android first. One milestone per week. One feature at a time. No new features mid-week.

**Daily Routine — 3.5 hrs:**  
Hour 1 Build → Hour 2 Test on real device → Hour 3 Fix → 30 min Log. Agent 2 Auditor finds leaks only. Sunday = Use only, no build.

---

## *14. WHY NO ONE ELSE DID THIS*

- Tor: 3 hops, same protocol, slow, Tor Browser only.
- Nord / Proton: 2 hops, paid, same company, same protocol.
- Orchid: Different providers but paid + manual.
- VPN-Chainer: 3 hops but WireGuard only + Linux CLI only.
- **Kryvnox:** First to combine Free + 3 hops + 3 different protocols random + 7-min rotation + scoring + local sing-box daemon + no-watch code.

---

## *15. DAY 1 PASS/FAIL CRITERIA*

**Pass:** IP + Country change on screen after tapping CONNECT with a pasted WireGuard config.  
**Fail:** IP does not change or app crashes — screenshot error, fix, retest before Day 2.

---

This is **v2** — everything that was broken in v1 is fixed. Throw v1 away. Hand v2 to your agents.
