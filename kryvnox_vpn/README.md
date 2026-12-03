# Kryvnox VPN

Kryvnox has a Flutter UI, public configuration discovery, a three-hop gateway
planner, and Android tunnel services for WireGuard and sing-box. On Android,
the gateway compiler currently accepts WireGuard or a constrained VPNGate
OpenVPN profile for hop 1; VLESS, VMess, Shadowsocks AEAD, Hysteria2, and AnyTLS
for hop 2; and Trojan or ShadowTLS for hop 3. It builds a TUN route whose
outbound detours chain hop 2 through hop 1 and hop 3 through hop 2.

The compiler rejects unsupported protocols and configs that disable TLS
certificate verification rather than constructing a partial route. IPSec,
IKEv1, SoftEther, AmneziaWG, TINC, Trojan-Go, SOCKS4/5, OpenVPN profiles with
external certificate/key files, and Shadowsocks plugins are not supported by
this gateway path.

Android reports tunnel startup only after the selected engine accepts the
config and establishes its interface. That does not prove that public peers
are reachable, trustworthy, or safe to use. Rotation reloads a replacement
profile, but does not preflight peer reachability. Android lockdown/kill-switch
policy is not enabled by the app; the kill-switch, IPv6-block, and DoH
preferences are not all enforced for every connection type. Verify routes,
DNS, IPv6, disconnect behavior, and reconnect behavior on devices before
relying on this prototype.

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
the same build before testing and packaging the debug APK. The final Android
build and on-device route verification are still required.

**ABI verification:** The generated `libbox-legacy.aar` contains both
`jni/armeabi-v7a/libbox.so` and `jni/arm64-v8a/libbox.so`.

## Security limitations (honest)

- Tunnel startup only proves the engine accepted the config and established its
  interface. It does **not** prove public peers are reachable, trustworthy, or safe.
- Rotation reloads a replacement profile but does **not** preflight peer
  reachability. Egress IP change is checked, but individual hop health is not.
- Kill-switch, IPv6-block, and DoH preferences are **not all enforced** for every
  connection type. The UI labels them as "not enforced" where applicable.
- Public VPN endpoints are treated as untrusted. No anonymity or guaranteed
  privacy is promised.
- Do not use third-party public configs to access systems without authorization.

The sing-box library is licensed under GPL-3.0. Review its license and
distribution obligations before releasing an app that includes it.
