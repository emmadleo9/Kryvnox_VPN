# KRYVNOX VPN — BUILD & VERIFICATION GUIDE

## *Prerequisites (install first)*

| Tool | Version | Why |
|------|---------|-----|
| Flutter SDK | 3.24+ | Dart UI framework |
| Android Studio | Latest | Android SDK + build tools |
| Go | 1.21+ | sing-box daemon compilation |
| Git | 2.x | Version control |
| Real Android phone | USB debugging on | Day 1 testing |

### Flutter setup
```powershell
# Add Flutter to PATH (adjust path to your install)
$env:PATH += ";C:\src\flutter\bin"

# Verify
flutter --version
flutter doctor
```

### Go setup (for daemon)
```powershell
go version  # should show go1.21+
```

---

## *Project Structure (D:\Kryvnox VPN\*)*

```
D:\Kryvnox VPN\
├── PLAN_V2.md                 # Complete Plan v2
├── daemon\
│   └── go\
│       ├── main.go            # Go daemon (stdin/stdout JSON bridge)
│       └── go.mod             # Go module
└── kryvnox_vpn\               # Flutter project
    ├── pubspec.yaml           # Flutter dependencies
    ├── lib\
    │   ├── main.dart          # CONNECT screen + IP display
    │   ├── native\
    │   │   └── vpn_daemon_bridge.dart   # Dart ↔ Go bridge
    │   ├── services\
    │   │   ├── storage_service.dart     # Hive local storage
    │   │   └── ip_service.dart          # IP/DNS leak check
    │   └── models\
    │       ├── vpn_config.dart          # Hive model
    │       ├── hop_config.dart          # Hive model
    │       └── gateway.dart             # Hive model
    └── android\
        └── app\
            ├── src\
            │   └── main\
            │       ├── AndroidManifest.xml   # VPN permissions + service
            │       ├── java\
            │       │   └── dev\kryvnox\vpn\
            │       │       └── KryvnoxVpnService.java   # Kill switch / TUN
            │       └── res\
            │           ├── values\styles.xml
            │           └── drawable\launch_background.xml
            └── build.gradle       # Java 17, minSdk 23
```

---

## *Build Steps*

### Step 1: Get Flutter SDK (blocked — no internet currently)
Download `flutter_windows_3.24.0-stable.zip` from https://docs.flutter.dev/get-started/install/windows
Extract to `C:\src\flutter` and add `C:\src\flutter\bin` to PATH.

### Step 2: Configure Flutter SDK path
```powershell
cd D:\Kryvnox VPN\kryvnox_vpn
# Create local.properties pointing to your Flutter SDK
echo "flutter.sdk=C:\src\flutter" > android\local.properties
```

### Step 3: Install Flutter dependencies
```powershell
flutter pub get
```

### Step 4: Compile Go daemon
```powershell
cd daemon\go
go mod tidy
go build -o kryvnox_daemon.exe main.go
# Copy binary to flutter assets
cp kryvnox_daemon.exe ..\..\kryvnox_vpn\assets\daemon\
```

### Step 5: Run on real Android phone
```powershell
cd D:\Kryvnox VPN\kryvnox_vpn
flutter devices        # Verify phone is detected
flutter run            # Builds APK, installs, launches
```

### Step 6: Build release APK (for beta)
```powershell
flutter build apk --release
# APK at: build/app/outputs/flutter-apk/app-release.apk
```

---

## *Day 1 Test Procedure (Pass/Fail)*

1. Install APK on real Android phone
2. Before connecting, note your real IP (e.g., Pakistan)
3. Paste a free WireGuard `.conf` into the app
4. Tap CONNECT
5. Grant VPN permission when prompted
6. Wait 3 seconds, check IP + Country on screen
7. **PASS**: IP + Country changed = Day 1 complete
8. **FAIL**: IP unchanged or crash = screenshot error, fix, retest

---

## *Verification Checklist*

- [ ] Flutter SDK installed and `flutter doctor` passes
- [ ] `flutter pub get` succeeds (no dependency errors)
- [ ] Go daemon compiles (`go build` succeeds)
- [ ] App installs on real Android phone
- [ ] CONNECT button toggles state
- [ ] IP + Country display updates before/after connect
- [ ] WireGuard config paste sheet opens
- [ ] VPN permission granted via Android system dialog
- [ ] IP changes after connecting (Day 1 PASS)

---

## *Troubleshooting*

| Problem | Fix |
|---------|-----|
| `flutter` not found | Add Flutter bin to PATH, restart terminal |
| `flutter doctor` shows missing Android licenses | Run `flutter doctor --android-licenses` |
| Go daemon not found | Compile with `go build` and place binary in assets |
| VPN permission not granted | User must tap "Allow" on Android system dialog |
| IP doesn't change after connect | Verify WireGuard config is valid, check daemon stderr logs |

---

## *Next After Day 1*

Day 2: Add OpenVPN manual support (WireGuard OR OpenVPN separately)  
Day 3: Chain 2 hops via local sing-box daemon  
Day 4: Chain 3 hops via local sing-box daemon  

**Do not skip Day 1.** Get 1-hop WireGuard working first.
