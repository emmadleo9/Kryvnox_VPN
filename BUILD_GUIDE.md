# KRYVNOX VPN — BUILD & VERIFICATION GUIDE

## *Prerequisites*

| Tool               | Version | Purpose                     |
| ------------------ | ------- | --------------------------- |
| Flutter SDK        | 3.50.1  | Dart UI framework           |
| Android SDK        | 36.0.0  | Android build tools         |
| Go                 | 1.21+   | sing-box daemon compilation |
| Git                | 2.x     | Version control             |
| Real Android phone | USB debugging | Day 1 testing         |

Flutter is confirmed installed: `Flutter 3.50.1, Dart 3.14.0`.

---

## *Project Structure (D:\Kryvnox VPN\)*

```
D:\Kryvnox VPN\
├── PLAN_V2.md
├── BUILD_GUIDE.md
├── daemon\
│   └── go\
│       ├── main.go        # Go daemon (stdin/stdout JSON bridge)
│       └── go.mod         # Go module
└── kryvnox_vpn\           # Flutter project
    ├── pubspec.yaml
    ├── lib\
    │   ├── main.dart
    │   ├── native\
    │   │   └── vpn_daemon_bridge.dart
    │   ├── services\
    │   │   ├── storage_service.dart
    │   │   └── ip_service.dart
    │   └── models\
    │       ├── vpn_config.dart
    │       ├── hop_config.dart
    │       └── gateway.dart
    └── android\
        └── app\
            ├── src\
            │   └── main\
            │       ├── AndroidManifest.xml
            │       ├── java\dev\kryvnox\vpn\KryvnoxVpnService.java
            │       └── res\
            │           ├── values\styles.xml
            │           └── drawable\launch_background.xml
            └── build.gradle
```

---

## *Build Steps*

### Step 1: Configure Flutter SDK path
```powershell
cd "D:\Kryvnox VPN\kryvnox_vpn"
echo "flutter.sdk=C:\src\flutter" > android\local.properties
```
*(Adjust `C:\src\flutter` to your actual Flutter install path)*

### Step 2: Install Flutter dependencies
```powershell
flutter pub get
```

### Step 3: Compile Go daemon
```powershell
cd "D:\Kryvnox VPN\daemon\go"
go mod tidy
go build -o kryvnox_daemon.exe main.go
copy kryvnox_daemon.exe "..\..\kryvnox_vpn\assets\daemon\kryvnox_daemon"
```

### Step 4: Run on real Android phone
```powershell
cd "D:\Kryvnox VPN\kryvnox_vpn"
flutter devices
flutter run
```

### Step 5: Build release APK
```powershell
flutter build apk --release
```
APK at: `build/app/outputs/flutter-apk/app-release.apk`

---

## *Day 1 Test (Pass/Fail)*

1. Install APK on real Android phone
2. Note your real IP before connecting
3. Paste a free WireGuard `.conf` into the app
4. Tap CONNECT, grant VPN permission
5. Wait 3 seconds — IP + Country should change
6. **PASS** = Day 1 complete  
   **FAIL** = IP unchanged or crash → fix, retest

---

## *Verification Checklist*

- [ ] `flutter pub get` succeeds
- [ ] `flutter doctor` shows Android toolchain ✓
- [ ] Go daemon compiles (`go build` succeeds)
- [ ] App installs on real Android phone
- [ ] CONNECT button toggles state
- [ ] IP + Country display updates
- [ ] WireGuard paste sheet opens
- [ ] VPN permission granted
- [ ] IP changes after connect (Day 1 PASS)

---

## *Troubleshooting*

| Problem                    | Fix                                             |
| -------------------------- | ----------------------------------------------- |
| `flutter` not found        | Add Flutter bin to PATH                         |
| `No pubspec.yaml`          | Run from `D:\Kryvnox VPN\kryvnox_vpn\`          |
| Go daemon not found        | Compile with `go build`, place binary in assets |
| VPN permission not granted | User taps "Allow" on Android dialog             |
| IP doesn't change          | Verify WireGuard config, check daemon stderr    |

---

## *Next After Day 1*

Day 2: OpenVPN manual  
Day 3: 2-hop chain  
Day 4: 3-hop chain  
**Do not skip Day 1.** Get 1-hop WireGuard working first.
