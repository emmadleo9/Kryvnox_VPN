# Kryvnox daemon (Windows service + sing-box engine)

`kryvnox_daemon.exe` is a Go program embedding sing-box (version pinned in
`go.mod`). It runs as the `KryvnoxDaemon` Windows service and serves the
Flutter app over authenticated localhost IPC.

## Build (Windows)

From this directory:

```powershell
go build -tags "with_gvisor with_quic with_utls with_acme with_clash_api with_wireguard with_dhcp" -o kryvnox_daemon.exe .
```

Android builds compile sing-box's `libbox` instead (see
`.github/workflows/build.yml`); they do not use this file.

## Build tags — do not drop `with_wireguard`

sing-box features are compile-time opt-ins. A binary built without a tag
fails at runtime with `... is not included in this build, rebuild with
-tags ...` when a config uses that feature.

| Tag | Needed for |
| --- | --- |
| `with_gvisor` | TUN inbound (`gVisor is not included...` otherwise) |
| `with_quic` | Hysteria2 / TUIC outbounds |
| `with_utls` | uTLS fingerprinting (REALITY / Trojan TLS clients) |
| `with_acme` | ACME certificate handling |
| `with_clash_api` | Clash API compatibility |
| `with_wireguard` | **WireGuard / AmneziaWG endpoints — most free-pool configs** |
| `with_dhcp` | DHCP DNS transport |

Deliberately not included: `with_reality_server`, `with_tailscale`,
`with_cloudflarewarp` — Kryvnox is a client; it never serves REALITY,
Tailscale or WARP endpoints.

## Regression check

After every daemon build, verify WireGuard support is actually compiled in:

```powershell
powershell -ExecutionPolicy Bypass -File ..\scripts\check-daemon-wireguard.ps1
```

The script feeds a WireGuard-endpoint config to the daemon over stdio and
fails if sing-box reports a missing build feature. CI
(`.github/workflows/build.yml`, `daemon` job) runs the same build + check
on every push.
