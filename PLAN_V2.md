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

Flutter only builds UI and sends commands to the local Go daemon via stdin/stdout JSON. sing-box does all protocol chaining on the device.

---

## *2. CORE IDEA*

Free + 3 Hops + 3 Different Protocols + 7-Min Rotation + No Watching.

User only installs app. No Docker. No other apps. No login.

We own no private servers. Only public pool. Every 7 minutes: destroy old gateway, build NEW gateway with 3 NEW locations + NEW random combo.

---

## *3. THE 2 CODES (LOCKED)*

*Code 1:* We never watch the user to protect the user.  
*Code 2:* We never trust a free server. Test it, score it, drop it if it fails.

---

## *4. LANGUAGES - LOCKED*

| Layer      | Language       | Purpose                               |
| ---------- | -------------- | ------------------------------------- |
| UI         | Dart (Flutter) | UI, CONNECT button, presets, settings |
| VPN Engine | Go             | sing-box library, all protocols       |
| Storage    | Dart (Hive)    | Configs, reputation scores            |
| Background | Dart (isolate) | Auto-scraper, pinging                 |

*NOT:* Kotlin, Java, Python for the VPN itself.

---

## *5. FREE POOL*

| Source           | Share | Protocol                    |
| ---------------- | ----- | --------------------------- |
| VPNGate          | 60%   | OpenVPN (4000-7000 servers) |
| GitHub v2rayfree | 25%   | VLESS / SS / Trojan         |
| GitHub v2ray-sub | 10%   | Backup                      |
| PublicVPNList    | 5%    | Emergency                   |

**Total: 50,000+ public configs.**

---

## *6. CORE 9 PROTOCOLS*

**Hop 1 — Entry:** WireGuard, AmneziaWG, OpenVPN  
**Hop 2 — Middle:** Shadowsocks 2022, VLESS+Reality+XHTTP, VMess+WS, Hysteria2/TUIC  
**Hop 3 — Exit:** Trojan+TLS, ShadowTLS

*Transports mandatory: VLESS=Reality+XHTTP, VMess=WS+TLS, Trojan=TLS, Hysteria2/TUIC=QUIC. Never VLESS on raw TCP.*

---

## *7. THE 3 HARD RULES*

1. Never same protocol in one gateway.
2. Never same country twice in one gateway.
3. Hop 1 always near user (Pakistan / UAE / Singapore).

---

## *8. 8 ADD-ONS*

1. Kill Switch + Leak Block — Android VpnService, block non-TUN traffic
2. Reputation Score — 0-100 per server, drop after 2 failures
3. Presets — WATCH / BROWSE / GHOST
4. DoH — Cloudflare / Quad9, never ISP DNS
5. Hop 1 Pinning — always near user
6. Force HTTPS + Warning Banner
7. User-Chosen Split Tunneling — NO auto-detection
8. Sticky IP — Bank/WhatsApp keep IP 30 min

*Plus:* Hot-Swap, Warm Pool (3 tested configs before rotation)

---

## *9. PRESETS (v0.1)*

- WATCH — Fast 2 hops, speed first
- BROWSE — Balanced 3 hops, default
- GHOST — 3 hops, 3 continents, privacy first

---

## *10. UI — 2 SCREENS*

**Screen 1:** Logo + CONNECT + IP + Country + Preset selector  
**Screen 2:** Settings — Split Tunneling, Trusted Apps, Kill Switch toggle

Built-in leak test: IP + DNS + WebRTC check inside app.

No onboarding. No login page.

---

## *11. PRIVACY*

- No login, account, signup, payment, backend server, database
- No analytics, tracking, ads SDK, Firebase
- No API keys needed
- App opens, tap CONNECT

---

## *12. STORAGE (Hive)*

- Server configs with reputation score 0-100
- Last-seen, fail count (drop after 2)
- Sticky IP timers (30 min)
- Warm pool candidates

---

## *13. BUILD SCHEDULE (20-DAY)*

**Day 1:** Flutter + Go daemon + 1-hop WireGuard + IP change. STOP.  
**Day 2:** OpenVPN manual  
**Day 3:** 2-hop chain  
**Day 4:** 3-hop chain  
**Day 5:** Kill switch + Leak block + DoH  
**Day 6:** 3 Presets  
**Day 7:** Rest + bug list  
**Day 8-9:** Auto Free Pool Scraper  
**Day 10:** Reputation Score + Warm Pool  
**Day 11:** Hot-Swap + 7-Min Rotation  
**Day 12:** Hop 1 Pinning + 3 Different Countries  
**Day 13:** Sticky IP + Split Tunneling  
**Day 14:** Polish UI + Logo + Warning Banner  
**Day 15-19:** Fix leaks/speed, final APK v0.1 Beta  
**Day 20:** Beta to 5 friends by Dec 9

---

## *14. DAY 1 PASS/FAIL*

**Pass:** IP + Country change after CONNECT with WireGuard config.  
**Fail:** IP unchanged or crash — fix, retest before Day 2.
