// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'native/vpn_daemon_bridge.dart';
import 'models/gateway.dart';
import 'models/vpn_config.dart';
import 'services/app_settings.dart';
import 'services/crash_log_service.dart';
import 'services/free_pool_manager.dart';
import 'services/gateway_planner.dart';
import 'services/singbox_config_builder.dart';
import 'services/storage_service.dart';
import 'services/ip_service.dart';
import 'services/traffic_stats_store.dart';
import 'l10n/app_localizations.dart';
import 'theme.dart';
import 'widgets/qr_import_sheet.dart';
import 'widgets/pool_debug_sheet.dart';
import 'widgets/profile_manager_sheet.dart';
import 'widgets/split_tunnel_sheet.dart';
import 'widgets/traffic_stats_sheet.dart';

const kBrandCyan = Color(0xFF00E5FF);
const kBrandPink = Color(0xFFFF2D95);
const kDark = Color(0xFF0A0E14);

enum _ConnectionMode { automatic, manual, threeHop }

/// UI state machine for Automatic / 3-Hop pool flows.
///
/// Manual WireGuard connect does not use this; it keeps its existing
/// _busy/_statusDetail behaviour untouched.
enum _AutoState { idle, fetching, testing, ready, connecting, connected, error }

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Show UI immediately — heavy init runs after first frame.
  runApp(const KryvnoxApp());
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    await StorageService.instance.init();
    await TrafficStatsStore.instance.init();
    await AppSettings.instance.load();
    await CrashLogService.instance.init();
  });
}

class KryvnoxApp extends StatefulWidget {
  const KryvnoxApp({super.key});

  @override
  State<KryvnoxApp> createState() => _KryvnoxAppState();
}

class _KryvnoxAppState extends State<KryvnoxApp> {
  @override
  void initState() {
    super.initState();
    AppSettings.instance.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettings.instance;
    final locale = settings.languageCode == 'system'
        ? null
        : Locale(settings.languageCode);
    return MaterialApp(
      title: 'KRYVNOX VPN',
      debugShowCheckedModeBanner: false,
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.light(settings.accentIndex),
      darkTheme: AppTheme.dark(settings.accentIndex),
      themeMode: settings.darkMode ? ThemeMode.dark : ThemeMode.light,
      home: const ConnectScreen(),
    );
  }
}

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final VpnDaemonBridge _daemon = VpnDaemonBridge();

  // Connection duration timer (tick every second while connected).
  Timer? _durationTimer;
  // Deferred shortcut-poll timer (fires once after attach).
  Timer? _shortcutPollTimer;
  Duration _connectedDuration = Duration.zero;

  String get _durationText {
    final d = _connectedDuration;
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    return h > 0
        ? '${h}h ${m.toString().padLeft(2, '0')}m '
            '${s.toString().padLeft(2, '0')}s'
        : '${m}m ${s.toString().padLeft(2, '0')}s';
  }

  /// Human-readable byte size for the dashboard traffic row.
  String _fmtBytes(int bytes) {
    if (bytes < 1024) return '${bytes}B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)}KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)}MB';
    return '${(mb / 1024).toStringAsFixed(2)}GB';
  }

  void _startDurationTimer() {
    _connectedDuration = Duration.zero;
    _durationTimer?.cancel();
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_connected) return;
      setState(() => _connectedDuration += const Duration(seconds: 1));
    });
  }

  void _stopDurationTimer() {
    _durationTimer?.cancel();
    _durationTimer = null;
    if (mounted) setState(() => _connectedDuration = Duration.zero);
  }

  String _stateText = 'Disconnected';
  bool _connected = false;
  bool _busy = true;
  _ConnectionMode _connectionMode = _ConnectionMode.automatic;
  _AutoState _autoState = _AutoState.idle;
  String _statusDetail = 'Starting…';
  String _ip = 'Checking...';
  String _country = '-';
  String _city = '-';
  String _poolStatus = '';

  /// Per-config connect attempt log (real encode/tunnel errors), shown
  /// under the status text. Cleared on new attempts, disconnect, and
  /// mode switches.
  final List<String> _attemptLog = [];
  String _preset = 'BROWSE';
  bool _killSwitch = true;
  bool _doh = true;
  bool _ipv6Block = true;
  bool _rotationPaused = false;
  Timer? _rotationTimer;
  Timer? _ipTimer;
  StreamSubscription? _poolSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  bool _rotationInProgress = false;
  int _ipFetchFailures = 0;
  VpnConfig? _selectedPoolConfig;
  List<VpnConfig> _poolConfigs = [];
  Map<String, List<VpnConfig>> _poolProtocolGroups = {};
  String? _selectedPoolProtocol;
  final TextEditingController _wgController = TextEditingController();
  final TextEditingController _ovpnController = TextEditingController();
  final TextEditingController _hop1Controller = TextEditingController();
  final TextEditingController _hop2Controller = TextEditingController();
  final TextEditingController _hop3Controller = TextEditingController();
  final FreePoolManager _pool = FreePoolManager.instance;
  final GatewayPlanner _gatewayPlanner = GatewayPlanner();
  final SingBoxConfigBuilder _singBoxConfigBuilder = SingBoxConfigBuilder();
  String _manualProtocol = 'wireguard';
  bool _captivePortalDetected = false;
  bool _forceHttps = false;
  final Connectivity _connectivity = Connectivity();

  // Trusted Apps — per-app allow-list that always routes outside the VPN
  // (bypass), tracked separately from split-tunnel bypass/only rules.
  List<String> _trustedApps = [];
  final TextEditingController _trustedAppController = TextEditingController();

  // Sticky IP — pins the egress IP for 30 minutes so banking/WhatsApp
  // sessions survive rotation and reconnect.
  bool _stickyIp = false;
  String? _stickyIpLastIp;
  DateTime? _stickyIpExpiry;
  static const Duration _stickyIpTtl = Duration(minutes: 30);

  // Traffic graph samples: up to 60 samples (one per second while connected).
  final List<int> _rxSamples = [];
  final List<int> _txSamples = [];
  int _lastRx = 0;
  int _lastTx = 0;
  Timer? _graphTimer;

  // Connection watchdog — keeps VPN alive across system service kills
  Timer? _watchdogTimer;
  String? _lastConnectProtocol;
  String? _lastConnectConfig;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _init();
      _consumeShortcutAction();
    });
  }

  Future<void> _init() async {
    _daemon.onConnectionChanged = (connected) {
      if (!mounted) return;
      IpService.tunnelUp = connected;
      setState(() {
        _connected = connected;
        _stateText = connected ? 'Connected' : 'Disconnected';
        _busy = false;
        if (connected) {
          if (_connectionMode != _ConnectionMode.manual) {
            _autoState = _AutoState.connected;
          }
          _ipFetchFailures = 0;
          _startIpTimer();
          _startDurationTimer();
          _startWatchdog();
          _startGraphTimer();
          // Fetch IP automatically 3 seconds after connect
          Future.delayed(const Duration(seconds: 3), () {
            if (mounted && _connected) _fetchCurrentIp();
          });
        } else {
          _ipTimer?.cancel();
          _stopGraphTimer();
          _stopDurationTimer();
          _stopWatchdog();
          setState(() {
            _ip = 'Offline';
            _country = '--';
            _city = '--';
            // Reset stale connecting/status text on disconnect — unless an
            // Automatic gateway loop is actively driving attempts (it
            // overwrites status itself and must keep its connecting state).
            if (_autoState != _AutoState.connecting) {
              _statusDetail = '';
              _autoState = _poolReadyState;
            }
          });
          // Show the real IP again now that the tunnel is down.
          unawaited(_fetchCurrentIp());
        }
      });
    };
    _daemon.onStatusUpdate = (status) {
      if (!mounted) return;
      // Drop stale daemon progress text (e.g. a previous session's
      // "Connecting (Hop 1 · WIREGUARD)...") once nothing is connecting.
      // Manual connect sets _busy first, so its live status still passes.
      if (!_connected &&
          !_busy &&
          _autoState != _AutoState.connecting &&
          status.toLowerCase().startsWith('connecting')) {
        return;
      }
      setState(() => _statusDetail = status);
    };
    _daemon.onError = (error) {
      if (!mounted) return;
      setState(() {
        _statusDetail = error;
        _busy = false;
        if (!_connected && _connectionMode == _ConnectionMode.automatic) {
          _autoState = _AutoState.error;
        }
      });
    };
    _poolSub = _pool.progress.listen((msg) {
      if (!mounted) return;
      setState(() {
        _poolStatus = msg;
        if (_connectionMode != _ConnectionMode.manual) {
          if (_pool.phase == PoolFetchPhase.testing) {
            _autoState = _AutoState.testing;
          } else if (_pool.phase == PoolFetchPhase.fetching &&
              _autoState != _AutoState.connecting) {
            _autoState = _AutoState.fetching;
          } else if (_pool.phase == PoolFetchPhase.idle &&
              (_autoState == _AutoState.fetching ||
                  _autoState == _AutoState.testing)) {
            _autoState = _poolReadyState;
          }
        }
      });
    });

    var storageReady = false;
    String? storageError;
    try {
      await StorageService.instance.init().timeout(const Duration(seconds: 10));
      storageReady = true;
    } catch (error) {
      storageError = 'Storage initialization failed: $error';
    }

    if (storageReady && mounted) {
      final savedMode = StorageService.instance.getPreference('connection_mode',
          defaultValue: _ConnectionMode.automatic.name);
      setState(() {
        _connectionMode = _ConnectionMode.values.firstWhere(
          (mode) => mode.name == savedMode,
          orElse: () => _ConnectionMode.automatic,
        );
        _preset = StorageService.instance
            .getPreference('preset', defaultValue: 'BROWSE');
        _killSwitch = StorageService.instance
            .getBoolPreference('kill_switch', defaultValue: false);
        _doh = StorageService.instance
            .getBoolPreference('doh', defaultValue: true);
        _ipv6Block = StorageService.instance
            .getBoolPreference('ipv6_block', defaultValue: true);
        _rotationPaused =
            StorageService.instance.getBoolPreference('rotation_paused');
        _manualProtocol = StorageService.instance
            .getPreference('manual_protocol', defaultValue: 'wireguard');
        _forceHttps = StorageService.instance
            .getBoolPreference('force_https', defaultValue: false);
        final savedConfig =
            StorageService.instance.getConfig('manual_${_manualProtocol}');
        if (savedConfig != null) {
          if (_manualProtocol == 'openvpn') {
            _ovpnController.text = savedConfig.rawConfig;
          } else {
            _wgController.text = savedConfig.rawConfig;
          }
        }

        // Sticky IP state.
        _stickyIp = StorageService.instance
            .getBoolPreference('sticky_ip', defaultValue: false);
        final stickyExpiry =
            StorageService.instance.getPreference('sticky_ip_expiry');
        if (stickyExpiry.isNotEmpty) {
          _stickyIpExpiry = DateTime.tryParse(stickyExpiry);
        }
        _stickyIpLastIp =
            StorageService.instance.getPreference('sticky_ip_last_ip');
        if (_stickyIpLastIp?.isEmpty == true) {
          _stickyIpLastIp = null;
        }
        if (_stickyIpExpiry != null &&
            _stickyIpExpiry!.isBefore(DateTime.now())) {
          // Sticky IP expired — clear it.
          _stickyIpLastIp = null;
          _stickyIpExpiry = null;
          unawaited(
              StorageService.instance.setPreference('sticky_ip_last_ip', ''));
          unawaited(
              StorageService.instance.setPreference('sticky_ip_expiry', ''));
        }

        // Trusted Apps — per-app bypass list, separate from split tunnel.
        final trustedJson =
            StorageService.instance.getPreference('trusted_apps');
        if (trustedJson.isNotEmpty) {
          try {
            final decoded = jsonDecode(trustedJson) as List<dynamic>;
            _trustedApps = decoded.cast<String>();
          } catch (_) {
            _trustedApps = [];
          }
        }
      });

      // Push split-tunnel rules so a tunnel started on boot or before the
      // sheet is opened still honours the saved per-app list.
      final rules = AppSettings.instance.splitTunnel;
      if (!rules.isEmpty || _trustedApps.isNotEmpty) {
        unawaited(_daemon
            .setSplitTunnel(bypass: _effectiveBypass, only: rules.only)
            .catchError((_) {}));
      }

      // Load the last good pool from the single-file disk cache so
      // Automatic mode is ready instantly; refresh runs in background
      // when the cache is stale. Cache JSON is decoded off the main
      // isolate inside FreePoolManager.loadCache().
      await _pool.loadCache();
      await _loadPoolConfigs();
      if (mounted) {
        setState(() => _autoState = _poolReadyState);
      }
      // Seed the IP card with the last fetched result so it never shows
      // "Checking…/Offline" while the fresh lookup runs.
      final cachedIp = StorageService.instance.getPreference('ip_cache_ip');
      if (cachedIp.isNotEmpty && mounted) {
        final cachedCountry =
            StorageService.instance.getPreference('ip_cache_country');
        final cachedCity =
            StorageService.instance.getPreference('ip_cache_city');
        setState(() {
          _ip = cachedIp;
          if (cachedCountry.isNotEmpty) _country = cachedCountry;
          if (cachedCity.isNotEmpty) _city = cachedCity;
        });
      }
      if (_connectionMode == _ConnectionMode.automatic && _pool.isStale) {
        unawaited(_fetchFreePool(background: true));
      }
    }

    try {
      await _daemon.startDaemon();
    } catch (e) {
      if (mounted) {
        setState(() => _statusDetail = 'Daemon failed: $e');
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (storageError != null) {
        _statusDetail = storageError;
      } else if (_statusDetail == 'Starting…') {
        _statusDetail = '';
      }
    });
    await _fetchCurrentIp();
    _ipTimer =
        Timer.periodic(const Duration(seconds: 10), (_) => _fetchCurrentIp());
    _rotationTimer = Timer.periodic(
        Duration(minutes: AppSettings.instance.rotationIntervalMinutes),
        (_) => _hotRotate());
    _syncBootBundle();
    _startConnectivityMonitor();
    AppSettings.instance.addListener(() {
      if (mounted) {
        setState(() {});
        _restartRotationTimer();
      }
    });
  }

  /// Monitors network connectivity to detect captive portals and no-internet
  /// conditions. When the tunnel is up but the egress IP check fails, the
  /// watchdog will attempt an automatic reconnect.
  void _startConnectivityMonitor() {
    _connectivitySub?.cancel();
    _connectivitySub = _connectivity.onConnectivityChanged.listen((result) {
      if (!mounted) return;
      final hasInternet =
          result.isNotEmpty && result.any((r) => r != ConnectivityResult.none);
      if (!hasInternet && _connected) {
        setState(() => _captivePortalDetected = true);
        _statusDetail =
            'No internet detected — tunnel may be behind a captive portal';
      } else if (hasInternet && _captivePortalDetected) {
        setState(() => _captivePortalDetected = false);
        if (_connected) {
          _statusDetail = 'Internet restored';
        }
      }
    });
  }

  /// Keeps the Java-readable auto-connect mirror in sync with the saved
  /// settings and the last-used manual config, so BootReceiver can restore
  /// the tunnel after reboot without launching Flutter.
  Future<void> _syncBootBundle() async {
    try {
      final enabled = AppSettings.instance.autoConnectOnBoot;
      if (!enabled) {
        await _daemon.saveBootBundle(enabled: false, bundleJson: '');
        return;
      }
      final manual =
          StorageService.instance.getConfig('manual_$_manualProtocol');
      if (manual == null || manual.rawConfig.trim().isEmpty) {
        // Nothing to auto-connect to yet.
        await _daemon.saveBootBundle(enabled: false, bundleJson: '');
        return;
      }
      await _daemon.saveBootBundle(
        enabled: true,
        bundleJson: jsonEncode({
          'config': manual.rawConfig,
          'engine': 'wireguard',
          'killSwitch': _killSwitch,
          'ipv6Block': _ipv6Block,
          'doh': _doh,
        }),
      );
    } catch (_) {
      // Boot mirror is best-effort; manual connect still works.
    }
  }

  /// Combined bypass list: split-tunnel bypass rules plus trusted apps
  /// (trusted apps always route outside the VPN).
  List<String> get _effectiveBypass {
    final rules = AppSettings.instance.splitTunnel.bypass;
    final combined = <String>{...rules, ..._trustedApps};
    return combined.toList();
  }

  /// Consumes a pending home-screen shortcut action (connect/disconnect).
  void _consumeShortcutAction() {
    // The Kotlin side exposes takeShortcutAction via the channel; poll once
    // shortly after the first frame so the engine is attached. Cancellable
    // so tests / fast dispose do not leave a pending timer behind.
    _shortcutPollTimer = Timer(const Duration(milliseconds: 600), () async {
      if (!mounted) return;
      try {
        final action = await _channelForShortcuts
            .invokeMethod<String>('takeShortcutAction');
        if (action == 'connect' && !_connected && !_busy) {
          await _connectSelectedPoolConfig();
        } else if (action == 'disconnect' && _connected) {
          await _disconnect();
        }
      } catch (_) {
        // Not Android, or the method is not implemented — ignore.
      }
    });
  }

  static const _channelForShortcuts = MethodChannel('dev.kryvnox.vpn/vpn');

  void _startIpTimer() {
    _ipTimer?.cancel();
    _ipTimer =
        Timer.periodic(const Duration(seconds: 10), (_) => _fetchCurrentIp());
  }

  /// Connection watchdog — periodically verifies the tunnel is still up and
  /// reconnects automatically if the Android VpnService was killed by the
  /// system (memory pressure, battery optimization, etc.).
  void _startWatchdog() {
    _stopWatchdog();
    _watchdogTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted || !_connected || _busy) return;
      _watchdogCheck();
    });
  }

  void _stopWatchdog() {
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
  }

  void _startGraphTimer() {
    _graphTimer?.cancel();
    _rxSamples.clear();
    _txSamples.clear();
    _lastRx = 0;
    _lastTx = 0;
    _graphTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_connected) return;
      _sampleTraffic();
    });
    _sampleTraffic(); // immediate first sample
  }

  void _stopGraphTimer() {
    _graphTimer?.cancel();
    _graphTimer = null;
  }

  void _restartRotationTimer() {
    _rotationTimer?.cancel();
    _rotationTimer = Timer.periodic(
        Duration(minutes: AppSettings.instance.rotationIntervalMinutes),
        (_) => _hotRotate());
  }

  Future<void> _sampleTraffic() async {
    try {
      final stats =
          await _daemon.getTrafficStats().timeout(const Duration(seconds: 3));
      final rx = stats['rxBytes'] ?? 0;
      final tx = stats['txBytes'] ?? 0;
      if (!mounted) return;
      setState(() {
        final dRx = _lastRx == 0 ? 0 : rx - _lastRx;
        final dTx = _lastTx == 0 ? 0 : tx - _lastTx;
        _lastRx = rx;
        _lastTx = tx;
        if (_rxSamples.length >= 60) {
          _rxSamples.removeAt(0);
          _txSamples.removeAt(0);
        }
        _rxSamples.add(dRx.clamp(0, 10_000_000));
        _txSamples.add(dTx.clamp(0, 10_000_000));
      });
    } catch (_) {}
  }

  Future<void> _watchdogCheck() async {
    // Verify the tunnel is still alive by checking sing-box status or traffic stats
    bool stillConnected = false;
    try {
      if (_daemon.currentProtocol == 'singbox') {
        stillConnected =
            await _daemon.checkSingBoxStatus(wait: const Duration(seconds: 2));
      } else {
        // For WireGuard, check if the daemon still reports connected
        stillConnected = _daemon.isConnected;
      }
    } catch (_) {
      stillConnected = false;
    }

    // Detect captive portal / no-internet: tunnel is up but egress IP check fails.
    if (_connected && !stillConnected && _captivePortalDetected) {
      // Don't reconnect yet — wait for internet to return.
      _statusDetail = 'Waiting for internet — captive portal detected';
      if (!mounted) return;
      setState(() => _statusDetail = _statusDetail);
      return;
    }

    if (stillConnected) return;

    // Tunnel is down — attempt to reconnect with the last known config
    _statusDetail = 'Tunnel dropped — reconnecting…';
    if (!mounted) return;
    setState(() => _statusDetail = 'Tunnel dropped — reconnecting…');

    if (_lastConnectProtocol == null || _lastConnectConfig == null) {
      setState(
          () => _statusDetail = 'Connection lost — tap Connect to restore');
      _connected = false;
      _stateText = 'Disconnected';
      _ip = 'Offline';
      _country = '--';
      _city = '--';
      unawaited(_fetchCurrentIp());
      return;
    }

    try {
      final ok =
          await _daemon.connect(_lastConnectProtocol!, _lastConnectConfig!);
      if (ok && mounted) {
        await Future.delayed(const Duration(seconds: 3));
        await _fetchCurrentIp();
        if (!mounted) return;
        setState(() {
          _statusDetail = 'Reconnected after tunnel drop';
          _ip = 'Connected';
        });
      } else {
        if (!mounted) return;
        setState(() {
          _connected = false;
          _stateText = 'Disconnected';
          _statusDetail = 'Reconnection failed — tap Connect to restore';
          _ip = 'Offline';
          _country = '--';
          _city = '--';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _connected = false;
        _stateText = 'Disconnected';
        _statusDetail = 'Reconnection error: $e';
        _ip = 'Offline';
        _country = '--';
        _city = '--';
      });
    }
    // Show the real IP on the card if reconnect did not happen.
    if (!_connected) unawaited(_fetchCurrentIp());
  }

  /// Refreshes the IP card. Works connected (shows tunnel egress) and
  /// disconnected (shows the real IP — the card is user-visible, so the
  /// explicit allowWhenDisconnected opt-in applies). Successful results
  /// are cached to preferences and survive restarts; failures keep the
  /// last known/cached values instead of blanking to Offline.
  Future<void> _fetchCurrentIp() async {
    try {
      final data = await IpService.fetchCurrentIP(allowWhenDisconnected: true);
      if (!mounted) return;
      final ip = (data['ip'] ?? '').trim();
      if (ip.isEmpty || ip == 'Offline' || ip == 'Unknown') {
        _ipFetchFailures++;
        if (_ip == 'Checking…' && _ipFetchFailures >= 2) {
          setState(() {
            _ip = 'Unknown';
            _country = '--';
            _city = '--';
          });
        }
        return;
      }
      _ipFetchFailures = 0;
      final country = data['country'] ?? '-';
      final city = data['city'] ?? '-';
      unawaited(StorageService.instance.setPreference('ip_cache_ip', ip));
      if (country != '-' && country.isNotEmpty) {
        unawaited(
            StorageService.instance.setPreference('ip_cache_country', country));
      }
      if (city != '-' && city.isNotEmpty) {
        unawaited(StorageService.instance.setPreference('ip_cache_city', city));
      }
      setState(() {
        _ip = ip;
        _country = country;
        _city = city;
      });
      // Sticky IP: remember the egress IP and its 30-minute expiry so the
      // same IP/gateway is reused on rotation/reconnect while active.
      if (_stickyIp && _connected) {
        final expiry = DateTime.now().add(_stickyIpTtl);
        _stickyIpLastIp = ip;
        _stickyIpExpiry = expiry;
        unawaited(
            StorageService.instance.setPreference('sticky_ip_last_ip', ip));
        unawaited(StorageService.instance
            .setPreference('sticky_ip_expiry', expiry.toIso8601String()));
      }
    } catch (_) {
      _ipFetchFailures++;
      if (!mounted) return;
      if (_ip == 'Checking…' && _ipFetchFailures >= 2) {
        setState(() {
          _ip = 'Unknown';
          _country = '--';
          _city = '--';
        });
      }
    }
  }

  /// Load pool configs filtered for ping < 500ms or unknown ping (0).
  /// Groups by protocol type with up to 20 configs per type.
  Future<void> _loadPoolConfigs() async {
    final allConfigs = _pool.getAllConfigs();
    // Show all configs regardless of ping status.
    final liveConfigs = allConfigs.toList();
    // Untested configs (pingMs == 0) sort last, not first.
    int pingRank(int p) => p == 0 ? 1 << 30 : p;
    int byRepThenPing(VpnConfig a, VpnConfig b) {
      final byScore = b.reputationScore.compareTo(a.reputationScore);
      if (byScore != 0) return byScore;
      return pingRank(a.pingMs).compareTo(pingRank(b.pingMs));
    }

    liveConfigs.sort(byRepThenPing);

    // Group by protocol (normalized so 'Trojan'/'trojan' share one chip).
    final byProtocol = <String, List<VpnConfig>>{};
    for (final c in liveConfigs) {
      byProtocol.putIfAbsent(c.protocol.toLowerCase(), () => []).add(c);
    }

    final selected = <VpnConfig>[];
    for (final entries in byProtocol.entries) {
      selected.addAll(entries.value.take(50));
    }
    selected.sort(byRepThenPing);

    // Deterministic chip order: largest groups first, then name.
    final groupEntries = byProtocol.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.length.compareTo(a.value.length);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });

    if (!mounted) return;
    setState(() {
      _poolConfigs = selected.take(200).toList();
      _poolProtocolGroups = Map.fromEntries(
        groupEntries.map((e) => MapEntry(e.key, e.value.take(50).toList())),
      );
      // A refresh may have removed the filtered protocol entirely.
      if (_selectedPoolProtocol != null &&
          (_poolProtocolGroups[_selectedPoolProtocol] ?? const []).isEmpty) {
        _selectedPoolProtocol = null;
      }
    });
  }

  _AutoState get _poolReadyState =>
      _poolConfigs.isNotEmpty ? _AutoState.ready : _AutoState.idle;

  /// Clears stale connecting/status/IP text. Called on disconnect and on
  /// every mode switch so a previous session's text can never leak into
  /// the next one (the v1.5.0 repro). Manual connect flow is untouched.
  void _resetConnectionUi({String status = ''}) {
    _statusDetail = status;
    _attemptLog.clear();
    _ip = 'Offline';
    _country = '--';
    _city = '--';
    _stateText = _connected ? 'Connected' : 'Disconnected';
    _busy = false;
    _autoState = _connected ? _AutoState.connected : _poolReadyState;
  }

  /// Applies an [_AutoState] transition. Callers wrap in setState and own
  /// _busy explicitly (background fetches must not block the UI).
  void _setAutoState(_AutoState state, {String? status}) {
    _autoState = state;
    if (status != null) _statusDetail = status;
    switch (state) {
      case _AutoState.connecting:
        _stateText = 'Connecting';
      case _AutoState.connected:
        _stateText = 'Connected';
      case _AutoState.idle:
      case _AutoState.ready:
      case _AutoState.error:
        if (!_connected) _stateText = 'Disconnected';
      case _AutoState.fetching:
      case _AutoState.testing:
        break;
    }
  }

  void _showPoolErrorSnackBar(String message, {required VoidCallback retry}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 6),
      action: SnackBarAction(label: 'Retry', onPressed: retry),
    ));
  }

  void _showPoolDebug() => PoolDebugSheet.show(context, _pool);

  /// Map technical status/error strings to one plain sentence for the
  /// main screen. Full technical detail stays in the attempt log
  /// (behind "View details") and Settings > Diagnostics.
  String _plainStatus(String raw) {
    if (raw.trim().isEmpty) return '';
    if (raw.contains('Refresh cancelled')) return '';
    if (raw.contains('Administrator')) {
      return 'Connection failed. Please allow the permission prompt and try again.';
    }
    if (raw.contains('not found next to')) {
      return 'Connection failed. The app files are incomplete — please reinstall Kryvnox.';
    }
    if (raw.startsWith('Connecting')) return 'Connecting…';
    if (raw.startsWith('Refreshing public configs')) {
      return 'Finding the fastest server…';
    }
    if (raw.startsWith('Connected')) return 'Connected';
    if (raw.contains('timed out') || raw.contains('Timed out')) {
      return 'Connection failed. Check your internet and try again.';
    }
    if (raw.startsWith('Daemon failed') ||
        raw.contains('encode failed') ||
        raw.contains('Config error') ||
        raw.startsWith('Failed to start daemon')) {
      return 'Connection failed. Please try again.';
    }
    if (raw.contains('WireGuard not supported in this build') ||
        (raw.contains('WireGuard') &&
            raw.contains('not included in this build'))) {
      return 'WireGuard isn\'t supported in this build.';
    }
    if (raw.contains('not included in this build') ||
        raw.contains('rebuild with -tags')) {
      return 'A VPN feature is missing in this build — please reinstall Kryvnox.';
    }
    return raw;
  }

  void _logAttempt(String line) {
    if (!mounted) return;
    setState(() {
      _attemptLog.add(line);
      if (_attemptLog.length > 40) _attemptLog.removeAt(0);
    });
  }

  /// Split-tunnel bypass for sing-box builders, minus our own package:
  /// the app's own IP-verification lookups must travel through the TUN
  /// or the egress-IP check can never pass.
  List<String> get _singBoxBypass => [
        for (final pkg in _effectiveBypass)
          if (pkg != 'dev.kryvnox.vpn') pkg,
      ];

  String _encodeSingleHopFor(VpnConfig config) {
    _singBoxConfigBuilder.splitTunnelBypass = _singBoxBypass;
    _singBoxConfigBuilder.splitTunnelOnly =
        AppSettings.instance.splitTunnel.only;
    return _singBoxConfigBuilder.encodeSingleHop(config);
  }

  static const _singleHopProtocols = {
    'wireguard',
    'amneziawg',
    'trojan',
    'shadowsocks',
    'shadowsocks2022',
    'shadowsocks_2022',
    'vless',
    'vmess',
    'hysteria2',
    'hy2',
    'tuic',
    'anytls',
    'shadowtls',
    'openvpn',
  };

  static bool _isWireGuardProtocol(String protocol) {
    final p = protocol.toLowerCase().trim();
    return p == 'wireguard' || p == 'amneziawg';
  }

  static int _singleHopProtocolRank(String protocol) {
    switch (protocol.toLowerCase()) {
      case 'trojan':
        return 0;
      case 'shadowsocks':
      case 'shadowsocks2022':
      case 'shadowsocks_2022':
        return 1;
      case 'vless':
        return 2;
      case 'vmess':
        return 3;
      case 'hysteria2':
      case 'hy2':
        return 4;
      default:
        return 5;
    }
  }

  /// Automatic single-hop candidates in priority buckets:
  /// 1. WireGuard/AmneziaWG — native engine, proven on device. UDP configs
  ///    are never TCP-probed, so their pingMs stays 0 and a pure ping sort
  ///    buried them below every tested proxy (they never got tried).
  /// 2. Latency-tested sing-box proxies, lowest ping first.
  /// 3. OpenVPN (VPNGate) — sing-box endpoint; source-reported ping only.
  /// 4. Untested sing-box proxies by protocol rank, then reputation.
  List<VpnConfig> _singleHopCandidates() {
    int byReputation(VpnConfig a, VpnConfig b) =>
        b.reputationScore.compareTo(a.reputationScore);
    int byPing(VpnConfig a, VpnConfig b) => (a.pingMs == 0 ? 1 << 30 : a.pingMs)
        .compareTo(b.pingMs == 0 ? 1 << 30 : b.pingMs);
    int byRankThenReputation(VpnConfig a, VpnConfig b) {
      final byRank = _singleHopProtocolRank(a.protocol)
          .compareTo(_singleHopProtocolRank(b.protocol));
      return byRank != 0 ? byRank : byReputation(a, b);
    }

    bool isWireGuard(VpnConfig c) {
      final p = c.protocol.toLowerCase();
      return p == 'wireguard' || p == 'amneziawg';
    }

    final all = _pool
        .getAllConfigs()
        .where((c) => _singleHopProtocols.contains(c.protocol.toLowerCase()))
        .toList();

    final wireGuards = all.where(isWireGuard).toList()
      ..sort((a, b) {
        final byRep = byReputation(a, b);
        return byRep != 0 ? byRep : byPing(a, b);
      });
    final testedSingBox = all
        .where((c) =>
            !isWireGuard(c) &&
            c.protocol.toLowerCase() != 'openvpn' &&
            c.pingMs > 0)
        .toList()
      ..sort((a, b) {
        final byPingResult = byPing(a, b);
        return byPingResult != 0 ? byPingResult : byRankThenReputation(a, b);
      });
    final openVpns =
        all.where((c) => c.protocol.toLowerCase() == 'openvpn').toList()
          ..sort((a, b) {
            final byRep = byReputation(a, b);
            return byRep != 0 ? byRep : byPing(a, b);
          });
    final untestedSingBox = all
        .where((c) =>
            !isWireGuard(c) &&
            c.protocol.toLowerCase() != 'openvpn' &&
            c.pingMs == 0)
        .toList()
      ..sort(byRankThenReputation);

    // Front-load a guaranteed mix (WireGuard + tested proxies + OpenVPN)
    // so the buckets behind a large tested-proxy list are still tried
    // within the first round; remainders follow in bucket order and are
    // reached by the refresh-retry round.
    final front = [
      ...wireGuards.take(4),
      ...testedSingBox.take(5),
      ...openVpns.take(3),
    ];
    final rest = [
      ...wireGuards.skip(4),
      ...testedSingBox.skip(5),
      ...openVpns.skip(3),
      ...untestedSingBox,
    ];
    return [...front, ...rest];
  }

  /// Tries up to [maxCandidates] single-hop configs in order:
  /// WireGuard/AmneziaWG via the native engine, everything else encoded
  /// as a sing-box outbound -> start TUN via libbox -> bridge verifies
  /// the egress IP changes within 12s. Failures are logged per config.
  /// Returns true once connected.
  Future<bool> _trySingleHopConnects(
      {int maxCandidates = 12, bool allowPoolRefreshRetry = true}) async {
    return _trySingleHopCandidates(
      maxCandidates: maxCandidates,
      allowPoolRefreshRetry: allowPoolRefreshRetry,
      attemptedIds: <String>{},
    );
  }

  Future<bool> _trySingleHopCandidates({
    required int maxCandidates,
    required bool allowPoolRefreshRetry,
    required Set<String> attemptedIds,
  }) async {
    final candidates = _singleHopCandidates()
        .where((c) => !attemptedIds.contains(c.id))
        // If the daemon already reported missing WireGuard support,
        // don't waste attempts on WireGuard configs this round.
        .where((c) =>
            !_daemon.wireGuardUnsupported ||
            !_isWireGuardProtocol(c.protocol))
        .take(maxCandidates)
        .toList();
    if (candidates.isEmpty) {
      _logAttempt(
          'No single-hop candidates in pool (need WireGuard/OpenVPN/Trojan/VLESS/VMess/Shadowsocks/Hysteria2…).');
    }
    var index = 0;
    for (final config in candidates) {
      index++;
      attemptedIds.add(config.id);
      if (!mounted) return false;
      // The flag can flip mid-loop (first WireGuard attempt surfaces the
      // build error): skip remaining WireGuard candidates and fall back
      // to the next non-WireGuard config instead of failing each in turn.
      if (_daemon.wireGuardUnsupported &&
          _isWireGuardProtocol(config.protocol)) {
        _logAttempt(
            '${config.protocol.toUpperCase()} ${config.country}: skipped — '
            'WireGuard not supported in this build');
        continue;
      }
      final label = '${config.protocol.toUpperCase()} ${config.country}'
          '${config.pingMs > 0 ? ' · ${config.pingMs}ms' : ''} ($index/${candidates.length})';
      setState(() => _statusDetail = 'Connecting single-hop via $label…');

      final String connectProtocol;
      final String connectConfig;
      try {
        connectConfig = _encodeSingleHopFor(config);
      } catch (error) {
        _logAttempt('$label: encode failed: $error');
        continue;
      }
      connectProtocol = 'singbox';

      _lastConnectProtocol = connectProtocol;
      _lastConnectConfig = connectConfig;
      bool success;
      try {
        success = await _daemon.connect(connectProtocol, connectConfig);
      } catch (error) {
        _logAttempt('$label: $error');
        continue;
      }
      if (!mounted) return false;
      if (success) {
        await _fetchCurrentIp();
        if (!mounted) return true;
        setState(() {
          _autoState = _AutoState.connected;
          _stateText = 'Connected';
          if (_ip == 'Offline' || _ip == 'Checking…' || _ip.isEmpty) {
            _ip = 'Connected';
          }
          if (_country == '--' || _country == '-') {
            _country = config.country;
          }
          _statusDetail =
              '${config.protocol.toUpperCase()} 1-hop connected via ${connectProtocol == 'wireguard' ? 'WireGuard' : 'sing-box'}';
        });
        _logAttempt('Connected: $label');
        IpService.tunnelUp = true;
        return true;
      }
      _logAttempt(
          '$label: ${_daemon.statusDetail.isNotEmpty ? _daemon.statusDetail : 'tunnel failed'}');
    }
    if (!mounted) return false;
    // Free-pool servers churn fast: a cached candidate that TCP-probed
    // alive an hour ago is often dead now. Refresh once and try the next
    // fresh batch instead of giving up on a stale cache.
    if (allowPoolRefreshRetry) {
      _logAttempt(
          'All single-hop candidates failed — refreshing pool and retrying with fresh configs…');
      setState(() => _statusDetail = 'Refreshing public configs and retrying…');
      await _fetchFreePool(background: true);
      if (!mounted) return false;
      return _trySingleHopCandidates(
        maxCandidates: maxCandidates,
        allowPoolRefreshRetry: false,
        attemptedIds: attemptedIds,
      );
    }
    return false;
  }

  String _countryFlag(String country) {
    const flags = {
      'pk': '🇵🇰',
      'ae': '🇦🇪',
      'sg': '🇸🇬',
      'us': '🇺🇸',
      'gb': '🇬🇧',
      'de': '🇩🇪',
      'fr': '🇫🇷',
      'jp': '🇯🇵',
      'kr': '🇰🇷',
      'hk': '🇭🇰',
      'nl': '🇳🇱',
      'ca': '🇨🇦',
      'in': '🇮🇳',
      'ru': '🇷🇺',
      'br': '🇧🇷',
      'au': '🇦🇺',
      'tr': '🇹🇷',
      'vn': '🇻🇳',
      'id': '🇮🇩',
      'th': '🇹🇭',
    };
    final code = country.trim().toLowerCase();
    return flags[code] ?? '🌐';
  }

  Future<void> _connectSelectedPoolConfig() async {
    if (_selectedPoolConfig == null) {
      setState(() => _statusDetail = 'Select a VPN from the pool first.');
      return;
    }
    if (_busy || _connected) return;

    final config = _selectedPoolConfig!;
    setState(() {
      _busy = true;
      _attemptLog.clear();
      _statusDetail = 'Connecting via ${config.protocol.toUpperCase()}…';
    });
    try {
      final String protocol;
      final String connectConfig;
      // sing-box single-hop through libbox for every pool protocol
      // (WireGuard included, as a sing-box endpoint); the bridge
      // verifies the egress IP changes within 12s before reporting
      // success. The native WireGuard engine is reserved for Manual
      // configs: starting it after libbox has run in this process
      // crashes libwg-go.so.
      try {
        connectConfig = _encodeSingleHopFor(config);
      } catch (error) {
        _logAttempt(
            'Encode failed for ${config.protocol.toUpperCase()} ${config.country}: $error');
        if (mounted) {
          setState(
              () => _statusDetail = 'Config error: $error (see log below)');
        }
        return;
      }
      protocol = 'singbox';
      _lastConnectProtocol = protocol;
      _lastConnectConfig = connectConfig;
      final success = await _daemon.connect(protocol, connectConfig);
      if (success && mounted) {
        await Future.delayed(const Duration(seconds: 3));
        await _fetchCurrentIp();
        if (!mounted) return;
        setState(() {
          _autoState = _AutoState.connected;
          _stateText = 'Connected';
          if (_ip == 'Offline' || _ip == 'Checking…' || _ip.isEmpty) {
            _ip = 'Connected';
          }
          if (_country == '--' || _country == '-') {
            _country = config.country;
          }
          _statusDetail = '${config.protocol.toUpperCase()} connected';
        });
        IpService.tunnelUp = true;
      } else {
        _logAttempt(
            '${config.protocol.toUpperCase()} ${config.country}: ${_daemon.statusDetail.isNotEmpty ? _daemon.statusDetail : 'tunnel failed'}');
        if (mounted) {
          setState(() => _statusDetail =
              'Connect failed: ${_daemon.statusDetail} (see log below)');
        }
      }
    } catch (e) {
      _logAttempt('${config.protocol.toUpperCase()} ${config.country}: $e');
      if (!mounted) return;
      setState(() => _statusDetail = 'Connect failed: $e');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (!_connected) unawaited(_fetchCurrentIp());
      }
    }
  }

  Future<void> _hotRotate() async {
    if (!_connected || _rotationPaused) return;
    if (_stickyIp &&
        _stickyIpExpiry != null &&
        _stickyIpExpiry!.isAfter(DateTime.now()) &&
        _stickyIpLastIp != null) {
      setState(() {
        _statusDetail =
            'Rotation paused — Sticky IP active until $_stickyIpExpiry.';
      });
      return;
    }
    if (_daemon.currentProtocol != 'singbox') {
      setState(() {
        _statusDetail =
            'Automatic rotation is available for sing-box gateways, not manual WireGuard.';
      });
      return;
    }
    if (_rotationInProgress) {
      setState(
          () => _statusDetail = 'A gateway rotation is already in progress.');
      return;
    }

    setState(() {
      _rotationInProgress = true;
      _busy = true;
      _statusDetail = 'Selecting and validating a replacement gateway…';
    });

    try {
      final replacement = await _createValidatedGatewayConfig();
      await _daemon.rotateGateway(replacement.value);
      final egress = await IpService.fetchCurrentIP();
      if (egress['ip'] == null ||
          egress['ip']!.isEmpty ||
          egress['ip'] == 'Offline' ||
          egress['ip'] == 'Unknown') {
        try {
          await _daemon.rotateGateway(replacement.previousConfig);
        } catch (rollbackError) {
          throw StateError(
            'Replacement egress check failed and rollback failed: $rollbackError',
          );
        }
        throw StateError(
          'Replacement gateway failed its egress check; previous route restored.',
        );
      }
      replacement.key.isActive = true;
      await StorageService.instance.saveGateway(replacement.key);
      if (!mounted) return;
      setState(() {
        _ip = egress['ip'] ?? 'Unknown';
        _country = egress['country'] ?? '-';
        _city = egress['city'] ?? '-';
        _statusDetail =
            'Replacement egress check passed; individual hop health is unverified.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _statusDetail = 'Gateway rotation failed: $error';
      });
    } finally {
      if (mounted) {
        setState(() {
          _rotationInProgress = false;
          _busy = false;
        });
      }
    }
  }

  MapEntry<Gateway, String> _createGatewayConfig({
    Set<String> excludedConfigIds = const {},
    bool watchPreset = false,
    bool ghostPreset = false,
  }) {
    final storedConfigs = _pool.getAllConfigs();
    final candidates = storedConfigs
        .where((config) => !excludedConfigIds.contains(config.id))
        .toList();
    final gateway = _gatewayPlanner.plan(
      candidates,
      now: DateTime.now(),
      watchPreset: watchPreset,
      ghostPreset: ghostPreset,
    );
    final configsById = {for (final config in candidates) config.id: config};
    final hops = gateway.hops.map((hop) {
      final config = configsById[hop.configId];
      if (config == null) {
        throw StateError(
            'Selected gateway config ${hop.configId} disappeared.');
      }
      return config;
    }).toList();
    final rules = AppSettings.instance.splitTunnel;
    try {
      return MapEntry(
        gateway,
        _singBoxConfigBuilder.encodeGateway(
          hops,
          splitTunnelBypass: _effectiveBypass,
          splitTunnelOnly: rules.only,
        ),
      );
    } on SingBoxConfigException catch (error) {
      throw GatewayPlanningException(
          'Route config could not be encoded: $error');
    }
  }

  Future<_ValidatedGateway> _createValidatedGatewayConfig() async {
    final currentGateway = StorageService.instance.getActiveGateway();
    if (currentGateway == null) {
      throw StateError('No saved active gateway is available for rollback.');
    }
    final configs = _pool.getAllConfigs();
    final configsById = {for (final config in configs) config.id: config};
    final previousHops = currentGateway.hops.map((hop) {
      final config = configsById[hop.configId];
      if (config == null) {
        throw StateError(
            'Active gateway config ${hop.configId} is unavailable.');
      }
      return config;
    }).toList();
    final previousConfig = _singBoxConfigBuilder.encodeGateway(
      previousHops,
      splitTunnelBypass: _effectiveBypass,
      splitTunnelOnly: AppSettings.instance.splitTunnel.only,
    );
    final replacement = _createGatewayConfig(
      excludedConfigIds: currentGateway.hops.map((hop) => hop.configId).toSet(),
    );
    return _ValidatedGateway(
      key: replacement.key,
      value: replacement.value,
      previousConfig: previousConfig,
    );
  }

  Future<void> _connectGateway() async {
    // Never fail silently (the v1.5.0 repro): every early exit below sets
    // a visible status. Manual WireGuard connect is a separate path.
    if (_connected) {
      setState(() => _statusDetail = 'Already connected.');
      return;
    }
    if (_autoState == _AutoState.connecting) return; // spinner already up
    final stopwatch = Stopwatch()..start();
    setState(() {
      _busy = true;
      _attemptLog.clear();
      _ip = 'Offline';
      _country = '--';
      _city = '--';
      _setAutoState(_AutoState.connecting,
          status: _pool.isRefreshing || _pool.getAllConfigs().isEmpty
              ? 'Fetching public configs...'
              : 'Preparing a supported route…');
    });
    try {
      // Auto-fetch first when there is nothing cached to connect with.
      // An in-flight (background) refresh is awaited/cancelled-and-restarted
      // by the manager instead of silently doing nothing here.
      var refreshed = false;
      if (_pool.getAllConfigs().isEmpty || _pool.isStale) {
        setState(() => _statusDetail = 'Fetching public configs...');
        PoolStats? stats;
        try {
          stats = await _pool.refresh(connected: _connected).timeout(
            const Duration(seconds: 15),
            onTimeout: () {
              _pool.cancelRefresh(reason: 'Fetch timed out after 15s');
              throw TimeoutException(
                  'Public config fetch timed out after 15s.');
            },
          );
          refreshed = true;
        } catch (error) {
          if (!mounted) return;
          if (_pool.getAllConfigs().isNotEmpty) {
            setState(
                () => _statusDetail = 'Refresh failed — using cached configs.');
          } else {
            setState(() => _setAutoState(_AutoState.error,
                status: 'Could not fetch public configs: $error'));
            _showPoolErrorSnackBar('Could not fetch public configs: $error',
                retry: () => _connectGateway());
            return;
          }
        }
        await _loadPoolConfigs();
        if (!mounted) return;
        if (stats?.cancelled == true && _pool.getAllConfigs().isEmpty) {
          setState(() => _setAutoState(_AutoState.error,
              status: 'Fetch cancelled. Tap Connect to retry.'));
          return;
        }
        if (_pool.getAllConfigs().isEmpty) {
          setState(() => _setAutoState(_AutoState.error,
              status:
                  'No public configs available. Check your connection and try again.'));
          _showPoolErrorSnackBar('No public configs available right now.',
              retry: () => _connectGateway());
          return;
        }
      }

      // Defensive: pool must be usable before planning a route.
      final configsAfterRefresh = _pool.getAllConfigs();
      if (configsAfterRefresh.isEmpty) {
        setState(() => _setAutoState(_AutoState.error,
            status:
                'No public configs available. Check your connection and try again.'));
        _showPoolErrorSnackBar('No public configs available right now.',
            retry: () => _connectGateway());
        return;
      }

      // Try WireGuard (1-hop) first if no 3-hop possible
      final useWatch = _preset == 'WATCH';
      final useGhost = _preset == 'GHOST';
      bool threeHopPossible = false;
      try {
        _createGatewayConfig(watchPreset: useWatch, ghostPreset: useGhost);
        threeHopPossible = true;
      } on GatewayPlanningException {
        threeHopPossible = false;
      }

      if (!threeHopPossible && _preset != 'WATCH') {
        // No 3-hop route can be planned (e.g. pool has no WireGuard/
        // OpenVPN entry). Automatic mode still connects: sing-box
        // single-hop over the best Trojan/VLESS/VMess/Shadowsocks config.
        if (mounted) {
          setState(() => _statusDetail =
              'No 3-hop route available — connecting single-hop via sing-box…');
        }
        if (await _trySingleHopConnects()) return;

        // Native WireGuard 1-hop as a last resort when the pool has any.
        final wgConfigs = configsAfterRefresh
            .where((c) => c.protocol == 'wireguard')
            .toList();
        if (wgConfigs.isNotEmpty) {
          final wgConfig = wgConfigs.first;
          if (mounted) {
            setState(() => _statusDetail = 'Connecting via WireGuard (1-hop)…');
          }
          final success =
              await _daemon.connect('singbox', _encodeSingleHopFor(wgConfig));
          if (success && mounted) {
            await Future.delayed(const Duration(seconds: 3));
            await _fetchCurrentIp();
            if (!mounted) return;
            setState(() {
              _ip = 'Connected';
              _country = wgConfig.country;
              _statusDetail = 'WireGuard 1-hop connected';
              _autoState = _AutoState.connected;
              _stateText = 'Connected';
            });
            return;
          }
          _logAttempt('WireGuard ${wgConfig.country}: ${_daemon.statusDetail}');
        }
        if (mounted) {
          setState(() => _setAutoState(_AutoState.error,
              status:
                  'Could not connect — no single-hop sing-box config worked. See log below.'));
        }
        return;
      }

      MapEntry<Gateway, String>? firstCandidate;
      try {
        firstCandidate = _createGatewayConfig(watchPreset: useWatch);
      } on GatewayPlanningException {
        if (refreshed) {
          if (mounted) {
            setState(
                () => _statusDetail = 'Connecting single-hop via sing-box…');
          }
          if (await _trySingleHopConnects()) return;
          final wgConfigs = configsAfterRefresh
              .where((c) => c.protocol == 'wireguard')
              .toList();
          if (wgConfigs.isNotEmpty) {
            final wgConfig = wgConfigs.first;
            if (mounted) {
              setState(
                  () => _statusDetail = 'Connecting via WireGuard (1-hop)…');
            }
            final success =
                await _daemon.connect('singbox', _encodeSingleHopFor(wgConfig));
            if (success && mounted) {
              await Future.delayed(const Duration(seconds: 3));
              await _fetchCurrentIp();
              if (!mounted) return;
              setState(() {
                _ip = 'Connected';
                _country = wgConfig.country;
                _statusDetail = 'WireGuard 1-hop connected';
                _autoState = _AutoState.connected;
                _stateText = 'Connected';
              });
              return;
            }
            _logAttempt(
                'WireGuard ${wgConfig.country}: ${_daemon.statusDetail}');
          }
          if (mounted) {
            setState(() => _setAutoState(_AutoState.error,
                status:
                    'Could not connect — no single-hop sing-box config worked. See log below.'));
          }
          return;
        }
        if (mounted) {
          setState(() => _statusDetail = 'Looking for compatible VPN configs…');
        }
        await _pool.refresh(connected: _connected);
        refreshed = true;
        try {
          firstCandidate = _createGatewayConfig(watchPreset: useWatch);
        } on GatewayPlanningException {
          if (mounted) {
            setState(
                () => _statusDetail = 'Connecting single-hop via sing-box…');
          }
          if (await _trySingleHopConnects()) return;
          final wgConfigs = _pool
              .getAllConfigs()
              .where((c) => c.protocol == 'wireguard')
              .toList();
          if (wgConfigs.isNotEmpty) {
            final wgConfig = wgConfigs.first;
            if (mounted) {
              setState(
                  () => _statusDetail = 'Connecting via WireGuard (1-hop)…');
            }
            final success =
                await _daemon.connect('singbox', _encodeSingleHopFor(wgConfig));
            if (success && mounted) {
              await Future.delayed(const Duration(seconds: 3));
              await _fetchCurrentIp();
              if (!mounted) return;
              setState(() {
                _ip = 'Connected';
                _country = wgConfig.country;
                _statusDetail = 'WireGuard 1-hop connected';
                _autoState = _AutoState.connected;
                _stateText = 'Connected';
              });
              return;
            }
            _logAttempt(
                'WireGuard ${wgConfig.country}: ${_daemon.statusDetail}');
          }
          if (mounted) {
            setState(() => _setAutoState(_AutoState.error,
                status:
                    'Could not connect — no single-hop sing-box config worked. See log below.'));
          }
          return;
        }
      }

      const maxAttempts = 3;
      final excludedConfigIds = <String>{};
      var lastFailure = 'No route attempt was made.';

      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        if (!mounted) return;
        if (attempt > 1 && stopwatch.elapsed > const Duration(seconds: 20)) {
          lastFailure = 'Timed out after 20s. Last error: $lastFailure';
          break;
        }
        MapEntry<Gateway, String> candidate;
        try {
          candidate = attempt == 1
              ? firstCandidate
              : _createGatewayConfig(
                  excludedConfigIds: excludedConfigIds,
                  watchPreset: useWatch,
                  ghostPreset: useGhost,
                );
        } on GatewayPlanningException catch (error) {
          lastFailure = error.message;
          _logAttempt('Route planning: ${error.message}');
          if (mounted) {
            setState(() => _statusDetail = lastFailure);
          }
          break;
        }

        if (mounted) {
          setState(
              () => _statusDetail = 'Testing route $attempt of $maxAttempts…');
        }
        _lastConnectProtocol = 'singbox';
        _lastConnectConfig = candidate.value;
        final connected = await _daemon.connect('singbox', candidate.value);
        if (!connected) {
          excludedConfigIds.addAll(
            candidate.key.hops.map((hop) => hop.configId),
          );
          lastFailure = _daemon.statusDetail.isEmpty
              ? 'Android did not start the tunnel.'
              : _daemon.statusDetail;
          _logAttempt('Route $attempt: $lastFailure');
          continue;
        }

        // BUG 1 fix: Wait 3 seconds, check real sing-box status
        final singBoxRunning = await _daemon.checkSingBoxStatus();
        if (!singBoxRunning) {
          excludedConfigIds.addAll(
            candidate.key.hops.map((hop) => hop.configId),
          );
          lastFailure = _daemon.statusDetail.isEmpty
              ? 'sing-box failed to start.'
              : _daemon.statusDetail;
          if (mounted) {
            setState(() => _statusDetail = 'Failed - trying next server');
          }
          continue;
        }

        final egress = await IpService.fetchCurrentIP();
        final ip = egress['ip'];
        if (ip != null && ip.isNotEmpty && ip != 'Offline' && ip != 'Unknown') {
          candidate.key.isActive = true;
          await StorageService.instance.saveGateway(candidate.key);
          if (!mounted) return;
          setState(() {
            _ip = ip;
            _country = egress['country'] ?? '-';
            _city = egress['city'] ?? '-';
            _statusDetail =
                'Route established; individual hop health and server trust are unverified.';
            _autoState = _AutoState.connected;
            _stateText = 'Connected';
          });
          return;
        }

        excludedConfigIds.addAll(candidate.key.hops.map((hop) => hop.configId));
        lastFailure =
            'The route started, but its egress IP could not be verified.';
        try {
          await _daemon.disconnect();
        } catch (error) {
          if (mounted) {
            setState(() => _statusDetail =
                '$lastFailure Tunnel cleanup also failed: $error');
          }
          return;
        }
      }

      // Gateway attempts exhausted: fall back to sing-box single-hop
      // (skipped for the explicit multi-hop WATCH/GHOST presets).
      if (_preset != 'WATCH' && _preset != 'GHOST') {
        if (await _trySingleHopConnects()) return;
      }

      if (mounted) {
        setState(() => _setAutoState(_AutoState.error,
            status:
                'No working route found after $maxAttempts attempts: $lastFailure'));
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _setAutoState(_AutoState.error,
            status: _connectionMode == _ConnectionMode.automatic
                ? 'Automatic connection failed: $error. Try again later or choose Manual mode.'
                : 'Unable to start a gateway: $error');
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (_autoState == _AutoState.connecting) {
            _autoState = _connected ? _AutoState.connected : _poolReadyState;
            if (!_connected) _stateText = 'Disconnected';
          }
        });
        // Restore the real IP on the card when not connected.
        if (!_connected) unawaited(_fetchCurrentIp());
      }
    }
  }

  /// Dedicated 3-hop mode: always builds a 3-hop chain (entry -> middle -> exit)
  /// using the BROWSE preset rules (3 different protocols, 3 different countries).
  Future<void> _connectThreeHop() async {
    if (_busy || _connected) return;
    setState(() {
      _busy = true;
      _setAutoState(_AutoState.connecting, status: 'Building 3-hop gateway…');
    });
    try {
      // Ensure pool has configs
      if (_pool.isStale) {
        setState(() => _statusDetail = 'Fetching public configs…');
        await _pool.refresh(connected: _connected);
      }

      // Load live configs (ping < 500ms or unknown)
      await _loadPoolConfigs();
      final allConfigs =
          _poolConfigs.isNotEmpty ? _poolConfigs : _pool.getAllConfigs();

      if (allConfigs.isEmpty) {
        throw StateError(
          'No public configs in pool. Refresh the pool first, then try 3-hop mode.',
        );
      }

      // Diagnostics: show what's available
      final protocols = <String>{};
      final countries = <String>{};
      for (final c in allConfigs) {
        protocols.add(c.protocol.toLowerCase());
        countries.add(c.country.toLowerCase());
      }
      setState(() => _statusDetail =
          'Pool: ${allConfigs.length} configs · Protocols: ${protocols.join(', ')} · Countries: ${countries.join(', ')}');

      // Check if 3-hop is possible
      bool threeHopPossible = false;
      try {
        _createGatewayConfig(watchPreset: false, ghostPreset: false);
        threeHopPossible = true;
      } on GatewayPlanningException {
        threeHopPossible = false;
      }

      if (!threeHopPossible) {
        // Show exactly what's missing
        final entryProtocols = allConfigs
            .where((c) => GatewayPlanner.hopOneProtocols
                .contains(c.protocol.toLowerCase()))
            .length;
        final middleProtocols = allConfigs
            .where((c) => GatewayPlanner.hopTwoProtocols
                .contains(c.protocol.toLowerCase()))
            .length;
        final exitProtocols = allConfigs
            .where((c) => GatewayPlanner.hopThreeProtocols
                .contains(c.protocol.toLowerCase()))
            .length;
        throw StateError(
          '3-hop not possible: Hop1(entry)=$entryProtocols configs, Hop2(middle)=$middleProtocols configs, Hop3(exit)=$exitProtocols configs. '
          'Need at least 1 of each with 3 different countries. Refresh the pool.',
        );
      }

      const maxAttempts = 5;
      final excludedConfigIds = <String>{};
      var lastFailure = 'No route attempt was made.';

      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        if (!mounted) return;
        MapEntry<Gateway, String> candidate;
        try {
          candidate = attempt == 1
              ? _createGatewayConfig(watchPreset: false, ghostPreset: false)
              : _createGatewayConfig(
                  excludedConfigIds: excludedConfigIds,
                  watchPreset: false,
                  ghostPreset: false,
                );
        } on GatewayPlanningException catch (error) {
          lastFailure = error.message;
          if (mounted) {
            setState(() => _statusDetail = 'Route build failed: $lastFailure');
          }
          break;
        }

        if (mounted) {
          setState(() =>
              _statusDetail = 'Testing 3-hop route $attempt of $maxAttempts…');
        }
        _lastConnectProtocol = 'singbox';
        _lastConnectConfig = candidate.value;
        final connected = await _daemon.connect('singbox', candidate.value);
        if (!connected) {
          excludedConfigIds.addAll(
            candidate.key.hops.map((hop) => hop.configId),
          );
          lastFailure = _daemon.statusDetail.isEmpty
              ? 'Android did not start the tunnel.'
              : _daemon.statusDetail;
          if (mounted) {
            setState(() =>
                _statusDetail = 'Attempt $attempt failed - trying next server');
          }
          continue;
        }

        final singBoxRunning = await _daemon.checkSingBoxStatus();
        if (!singBoxRunning) {
          excludedConfigIds.addAll(
            candidate.key.hops.map((hop) => hop.configId),
          );
          lastFailure = _daemon.statusDetail.isEmpty
              ? 'sing-box failed to start.'
              : _daemon.statusDetail;
          if (mounted) {
            setState(() => _statusDetail = 'Failed - trying next server');
          }
          continue;
        }

        final egress = await IpService.fetchCurrentIP();
        final ip = egress['ip'];
        if (ip != null && ip.isNotEmpty && ip != 'Offline' && ip != 'Unknown') {
          candidate.key.isActive = true;
          await StorageService.instance.saveGateway(candidate.key);
          if (!mounted) return;
          setState(() {
            _ip = ip;
            _country = egress['country'] ?? '-';
            _city = egress['city'] ?? '-';
            _statusDetail = '3-hop route established; hop health unverified.';
            _autoState = _AutoState.connected;
            _stateText = 'Connected';
          });
          return;
        }

        excludedConfigIds.addAll(candidate.key.hops.map((hop) => hop.configId));
        lastFailure =
            'The route started, but its egress IP could not be verified.';
        try {
          await _daemon.disconnect();
        } catch (error) {
          if (mounted) {
            setState(() => _statusDetail =
                '$lastFailure Tunnel cleanup also failed: $error');
          }
          return;
        }
      }

      throw StateError(
        'No working 3-hop route found after $maxAttempts attempts: $lastFailure',
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _setAutoState(_AutoState.error,
            status: '3-hop connection failed: $error');
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (_autoState == _AutoState.connecting) {
            _autoState = _connected ? _AutoState.connected : _poolReadyState;
            if (!_connected) _stateText = 'Disconnected';
          }
        });
      }
    }
  }

  /// Manual 3-hop: user provides 3 configs (hop1, hop2, hop3) and we build
  /// a real sing-box chained route (Entry → Middle → Exit).
  Future<void> _connectManualThreeHop() async {
    final h1 = _hop1Controller.text.trim();
    final h2 = _hop2Controller.text.trim();
    final h3 = _hop3Controller.text.trim();
    if (h1.isEmpty || h2.isEmpty || h3.isEmpty) {
      setState(() => _statusDetail = 'Fill all 3 hop configs.');
      return;
    }
    if (_busy || _connected) return;

    // Detect protocol from URI scheme or WireGuard/OpenVPN header
    String detectProtocol(String c) {
      final trimmed = c.trim();
      if (trimmed.startsWith('[Interface]') || trimmed.startsWith('[Peer]')) {
        return 'wireguard';
      }
      if (trimmed.startsWith('client') || trimmed.startsWith('remote ')) {
        return 'openvpn';
      }
      final scheme = trimmed.split('://').first.toLowerCase();
      return scheme;
    }

    const middleProtocols = {
      'shadowsocks',
      'shadowsocks2022',
      'shadowsocks_2022',
      'vless',
      'vmess',
      'hysteria2',
      'hy2',
      'anytls',
      'tuic',
    };
    const exitProtocols = {'trojan', 'shadowtls'};

    final p1 = detectProtocol(h1);
    final p2 = detectProtocol(h2);
    final p3 = detectProtocol(h3);

    // Validate each hop separately with specific error messages
    if (p1 != 'wireguard' && p1 != 'openvpn') {
      setState(() => _statusDetail =
          'Hop 1 Error: Must be WireGuard or OpenVPN (detected: $p1).');
      return;
    }
    if (p1 == 'wireguard') {
      final wgErr = _validateWireGuard(h1);
      if (wgErr != null) {
        setState(() => _statusDetail = 'Hop 1 Error: $wgErr');
        return;
      }
    } else if (p1 == 'openvpn') {
      final ovpnErr = _validateOpenVPN(h1);
      if (ovpnErr != null) {
        setState(() => _statusDetail = 'Hop 1 Error: $ovpnErr');
        return;
      }
    }
    if (!middleProtocols.contains(p2)) {
      setState(() => _statusDetail =
          'Hop 2 Error: Must be VLESS/VMess/Shadowsocks/Hysteria2/TUIC/AnyTLS (detected: $p2).');
      return;
    }
    if (!exitProtocols.contains(p3)) {
      setState(() => _statusDetail =
          'Hop 3 Error: Must be Trojan/ShadowTLS (detected: $p3).');
      return;
    }

    setState(() {
      _busy = true;
      _statusDetail = 'Building manual 3-hop route…';
    });

    String? configText;
    try {
      final hops = [
        VpnConfig(
          id: 'manual_hop1',
          name: 'Manual Hop 1',
          protocol: p1,
          country: '-',
          rawConfig: h1,
          lastSeen: DateTime.now(),
        ),
        VpnConfig(
          id: 'manual_hop2',
          name: 'Manual Hop 2',
          protocol: p2,
          country: '-',
          rawConfig: h2,
          lastSeen: DateTime.now(),
        ),
        VpnConfig(
          id: 'manual_hop3',
          name: 'Manual Hop 3',
          protocol: p3,
          country: '-',
          rawConfig: h3,
          lastSeen: DateTime.now(),
        ),
      ];

      configText = _singBoxConfigBuilder.encodeGateway(
        hops,
        splitTunnelBypass: _effectiveBypass,
        splitTunnelOnly: AppSettings.instance.splitTunnel.only,
      );
      debugPrint('=== MANUAL 3-HOP SING-BOX JSON ===');
      debugPrint(configText);
      debugPrint('=== END SING-BOX JSON ===');
    } on SingBoxConfigException catch (e) {
      if (!mounted) return;
      setState(() => _statusDetail = 'Config Error: ${e.message}');
      return;
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusDetail = 'Config Error: $e');
      return;
    }

    setState(() => _statusDetail = 'Starting sing-box tunnel…');
    try {
      _lastConnectProtocol = 'singbox';
      _lastConnectConfig = configText;
      final connected = await _daemon.connect('singbox', configText);
      if (!connected) {
        if (!mounted) return;
        setState(() =>
            _statusDetail = '3-hop connect failed: ${_daemon.statusDetail}');
        return;
      }

      final singBoxRunning = await _daemon.checkSingBoxStatus();
      if (!singBoxRunning) {
        if (!mounted) return;
        setState(() => _statusDetail =
            'sing-box failed to start: ${_daemon.statusDetail}');
        return;
      }

      final egress = await IpService.fetchCurrentIP();
      final ip = egress['ip'];
      if (ip != null && ip.isNotEmpty && ip != 'Offline' && ip != 'Unknown') {
        if (!mounted) return;
        setState(() {
          _ip = ip;
          _country = egress['country'] ?? '-';
          _city = egress['city'] ?? '-';
          _statusDetail = 'Manual 3-hop connected.';
        });
        return;
      }

      if (!mounted) return;
      setState(() => _statusDetail = '3-hop started but egress IP unverified.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusDetail = 'Manual 3-hop failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _validateWireGuard(String raw) {
    final sections = <String, Map<String, String>>{};
    var section = '';
    var peerCount = 0;
    for (final sourceLine in const LineSplitter().convert(raw)) {
      final line = sourceLine.split('#').first.split(';').first.trim();
      if (line.isEmpty) continue;
      final header = RegExp(r'^\[([^\]]+)\]$').firstMatch(line);
      if (header != null) {
        final name = header.group(1)!.toLowerCase();
        if (name == 'peer') {
          peerCount++;
          section = 'peer-$peerCount';
        } else {
          section = name;
        }
        sections.putIfAbsent(section, () => {});
        continue;
      }
      final separator = line.indexOf('=');
      if (separator <= 0 || section.isEmpty) continue;
      sections[section]![line.substring(0, separator).trim().toLowerCase()] =
          line.substring(separator + 1).trim();
    }
    final interface = sections['interface'];
    final peers = sections.entries
        .where((entry) => entry.key.startsWith('peer-'))
        .map((entry) => entry.value)
        .toList();
    if (interface == null) return 'Missing [Interface] section.';
    if (peers.length != 1) return 'Missing [Peer] section.';
    final privateKey = interface['privatekey'];
    final addresses = _csv(interface['address']);
    final peer = peers.single;
    final endpoint = _splitHostPort(peer['endpoint'] ?? '');
    final publicKey = peer['publickey'];
    final allowedIps = _csv(peer['allowedips']);
    if (privateKey == null || privateKey.isEmpty) return 'Missing PrivateKey.';
    if (privateKey.length != 44) return 'PrivateKey must be 44 chars.';
    if (addresses.isEmpty) return 'Missing Address.';
    if (endpoint == null) return 'Missing Endpoint.';
    if (publicKey == null || publicKey.isEmpty) return 'Missing PublicKey.';
    if (allowedIps.isEmpty) return 'Missing AllowedIPs.';
    return null;
  }

  String? _validateOpenVPN(String raw) {
    if (!raw.contains('remote ')) return 'Missing remote server.';
    if (!raw.contains('<ca>') || !raw.contains('</ca>')) {
      return 'Missing inline CA certificate <ca>.</ca>.';
    }
    return null;
  }

  List<String> _csv(String? value) => (value ?? '')
      .split(',')
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList();

  (String, int)? _splitHostPort(String value) {
    final match = RegExp(r'^\[([^\]]+)\]:(\d+)$').firstMatch(value) ??
        RegExp(r'^([^:]+):(\d+)$').firstMatch(value);
    if (match == null) return null;
    final port = int.tryParse(match.group(2)!);
    if (port == null || port < 1 || port > 65535) return null;
    return (match.group(1)!, port);
  }

  Future<void> _validateManualThreeHop() async {
    final h1 = _hop1Controller.text.trim();
    final h2 = _hop2Controller.text.trim();
    final h3 = _hop3Controller.text.trim();
    if (h1.isEmpty || h2.isEmpty || h3.isEmpty) {
      setState(() => _statusDetail = 'Fill all 3 hop configs.');
      return;
    }

    String detectProtocol(String c) {
      final trimmed = c.trim();
      if (trimmed.startsWith('[Interface]') || trimmed.startsWith('[Peer]')) {
        return 'wireguard';
      }
      if (trimmed.startsWith('client') || trimmed.startsWith('remote ')) {
        return 'openvpn';
      }
      final scheme = trimmed.split('://').first.toLowerCase();
      return scheme;
    }

    final p1 = detectProtocol(h1);
    final p2 = detectProtocol(h2);
    final p3 = detectProtocol(h3);

    List<String> errors = [];
    if (p1 != 'wireguard' && p1 != 'openvpn') {
      errors.add('Hop 1: Must be WireGuard or OpenVPN (got $p1).');
    } else {
      final wgErr =
          p1 == 'wireguard' ? _validateWireGuard(h1) : _validateOpenVPN(h1);
      if (wgErr != null) errors.add('Hop 1: $wgErr');
    }
    const middleProtocols = {
      'shadowsocks',
      'shadowsocks2022',
      'shadowsocks_2022',
      'vless',
      'vmess',
      'hysteria2',
      'hy2',
      'anytls',
      'tuic',
    };
    const exitProtocols = {'trojan', 'shadowtls'};
    if (!middleProtocols.contains(p2)) {
      errors.add(
          'Hop 2: Must be VLESS/VMess/SS/Hysteria2/TUIC/AnyTLS (got $p2).');
    }
    if (!exitProtocols.contains(p3)) {
      errors.add('Hop 3: Must be Trojan/ShadowTLS (got $p3).');
    }

    if (errors.isNotEmpty) {
      setState(() => _statusDetail = errors.join('\n'));
      return;
    }

    try {
      final hops = [
        VpnConfig(
          id: 'manual_hop1',
          name: 'Manual Hop 1',
          protocol: p1,
          country: '-',
          rawConfig: h1,
          lastSeen: DateTime.now(),
        ),
        VpnConfig(
          id: 'manual_hop2',
          name: 'Manual Hop 2',
          protocol: p2,
          country: '-',
          rawConfig: h2,
          lastSeen: DateTime.now(),
        ),
        VpnConfig(
          id: 'manual_hop3',
          name: 'Manual Hop 3',
          protocol: p3,
          country: '-',
          rawConfig: h3,
          lastSeen: DateTime.now(),
        ),
      ];
      final configText = _singBoxConfigBuilder.encodeGateway(
        hops,
        splitTunnelBypass: _effectiveBypass,
        splitTunnelOnly: AppSettings.instance.splitTunnel.only,
      );
      debugPrint('=== VALIDATION SING-BOX JSON ===');
      debugPrint(configText);
      debugPrint('=== END ===');
      setState(
          () => _statusDetail = 'All 3 hops valid. Config built successfully.');
    } on SingBoxConfigException catch (e) {
      setState(() => _statusDetail = 'Config Error: ${e.message}');
    } catch (e) {
      setState(() => _statusDetail = 'Config Error: $e');
    }
  }

  Future<void> _toggleRotation() async {
    // Pause/Resume rotation is only meaningful for a live Automatic
    // session backed by a ready pool.
    if (!_connected ||
        _connectionMode != _ConnectionMode.automatic ||
        _poolConfigs.isEmpty) {
      if (mounted) {
        setState(() => _statusDetail =
            'Rotation is available only when connected in Automatic mode with a ready pool.');
      }
      return;
    }
    final paused = !_rotationPaused;
    setState(() => _rotationPaused = paused);
    await StorageService.instance
        .setPreference('rotation_paused', paused.toString());
  }

  Future<void> _connect() async {
    try {
      final configText = _manualProtocol == 'openvpn'
          ? _ovpnController.text.trim()
          : _wgController.text.trim();
      if (configText.isEmpty) {
        _showPasteSheet();
        return;
      }

      // Save last connection config for watchdog auto-reconnect
      _lastConnectProtocol = _manualProtocol;
      _lastConnectConfig = configText;

      setState(() {
        _busy = true;
        _statusDetail =
            'Connecting (Hop 1 · ${_manualProtocol.toUpperCase()})...';
      });

      final success = await _daemon.connect(_manualProtocol, configText);
      if (success && mounted) {
        await Future.delayed(const Duration(seconds: 3));
        await _fetchCurrentIp();
      }
    } catch (e) {
      if (mounted) setState(() => _statusDetail = 'Connect failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectSelectedMode() async {
    if (_connectionMode == _ConnectionMode.automatic) {
      await _connectGateway();
    } else if (_connectionMode == _ConnectionMode.threeHop) {
      _showManualThreeHopSheet();
    } else {
      await _connect();
    }
  }

  Future<void> _setConnectionMode(_ConnectionMode mode) async {
    // Switching modes cancels any in-flight pool fetch and clears every
    // trace of the previous session (status text, IP, busy flags).
    if (mode != _connectionMode && _pool.isRefreshing) {
      _pool.cancelRefresh(reason: 'Mode switched');
    }
    setState(() {
      _connectionMode = mode;
      _resetConnectionUi();
    });
    await StorageService.instance.setPreference('connection_mode', mode.name);
    if (mode == _ConnectionMode.automatic) {
      await _loadPoolConfigs();
      if (mounted) {
        setState(() => _autoState = _poolReadyState);
      }
      if (_pool.isStale) {
        unawaited(_fetchFreePool(background: true));
      }
    }
  }

  void _cancelPoolRefresh() {
    _pool.cancelRefresh(reason: 'Cancelled');
    if (!mounted) return;
    setState(() {
      _busy = false;
      _setAutoState(_poolReadyState, status: 'Refresh cancelled.');
      _poolStatus = 'Refresh cancelled.';
    });
  }

  Future<void> _fetchFreePool({bool background = false}) async {
    if (_pool.isRefreshing) {
      // Tapping Refresh again cancels the in-flight fetch; the manager
      // kills its isolate so the UI thread is never blocked waiting.
      _cancelPoolRefresh();
      return;
    }
    setState(() {
      _poolStatus = 'Refreshing Free Pool…';
      _autoState = _AutoState.fetching;
      _statusDetail = 'Fetching public configs...';
      if (!background) _busy = true;
    });
    PoolStats stats;
    try {
      stats = await _pool.refresh(connected: _connected);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _setAutoState(_poolReadyState,
            status: 'Free Pool refresh failed: $error');
        _poolStatus = 'Free Pool refresh failed: $error';
      });
      if (!background) {
        _showPoolErrorSnackBar('Free Pool refresh failed: $error',
            retry: () => _fetchFreePool());
      }
      return;
    }
    if (!mounted) return;
    await _loadPoolConfigs();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (stats.cancelled) {
        _setAutoState(
            _poolConfigs.isNotEmpty ? _AutoState.ready : _AutoState.idle,
            status: 'Refresh cancelled.');
        _poolStatus = 'Refresh cancelled.';
      } else if (stats.newConfigs == 0 && stats.sourcesFailed > 0) {
        if (_poolConfigs.isEmpty) {
          _setAutoState(_AutoState.error,
              status: 'Refresh failed — no configs fetched. See Pool debug.');
        } else {
          _setAutoState(_AutoState.ready,
              status:
                  'All sources failed — using cached configs. See Pool debug.');
        }
        _poolStatus = stats.toString();
      } else if (stats.error != null) {
        _setAutoState(_AutoState.error,
            status: 'Refresh failed: ${stats.error}');
        _poolStatus = stats.toString();
      } else {
        _setAutoState(_AutoState.ready, status: '');
        _poolStatus = stats.toString();
      }
    });
    if (!background && !stats.cancelled && _autoState == _AutoState.error) {
      _showPoolErrorSnackBar('Free Pool refresh failed. See Pool debug.',
          retry: () => _fetchFreePool());
    }
  }

  Future<void> _setPreset(String preset) async {
    setState(() => _preset = preset);
    await StorageService.instance.setPreference('preset', preset);
  }

  void _showSettingsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: kDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (_, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.85,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Settings',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: kBrandCyan)),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Kill switch (enforced)',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'Blocks all network traffic if the VPN disconnects',
                          style: TextStyle(color: Colors.white38)),
                      value: _killSwitch,
                      onChanged: (value) async {
                        setSheetState(() => _killSwitch = value);
                        setState(() => _killSwitch = value);
                        await _daemon.setKillSwitch(value);
                        await StorageService.instance
                            .setPreference('kill_switch', value.toString());
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('DNS over HTTPS (sing-box only)',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'WireGuard DNS remains controlled by its config',
                          style: TextStyle(color: Colors.white38)),
                      value: _doh,
                      onChanged: (value) async {
                        setSheetState(() => _doh = value);
                        setState(() => _doh = value);
                        await StorageService.instance
                            .setPreference('doh', value.toString());
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Block IPv6 (enforced)',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'IPv6 traffic is blocked when the VPN is active',
                          style: TextStyle(color: Colors.white38)),
                      value: _ipv6Block,
                      onChanged: (value) async {
                        setSheetState(() => _ipv6Block = value);
                        setState(() => _ipv6Block = value);
                        await StorageService.instance
                            .setPreference('ipv6_block', value.toString());
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Sticky IP (30 min)',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'Keep the same egress IP for 30 minutes so banking '
                          'and WhatsApp sessions survive rotation.',
                          style: TextStyle(color: Colors.white38)),
                      value: _stickyIp,
                      onChanged: (value) async {
                        setSheetState(() => _stickyIp = value);
                        setState(() => _stickyIp = value);
                        await StorageService.instance
                            .setPreference('sticky_ip', value.toString());
                        if (!value) {
                          _stickyIpLastIp = null;
                          _stickyIpExpiry = null;
                          unawaited(StorageService.instance
                              .setPreference('sticky_ip_last_ip', ''));
                          unawaited(StorageService.instance
                              .setPreference('sticky_ip_expiry', ''));
                        }
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Force HTTPS',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'Fetch public pool configs only over HTTPS sources.',
                          style: TextStyle(color: Colors.white38)),
                      value: _forceHttps,
                      onChanged: (value) async {
                        setSheetState(() => _forceHttps = value);
                        setState(() => _forceHttps = value);
                        await StorageService.instance
                            .setPreference('force_https', value.toString());
                      },
                    ),
                    const SizedBox(height: 12),
                    const Text('Trusted Apps (always bypass VPN)',
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: kBrandCyan)),
                    const SizedBox(height: 8),
                    Text(
                        'Package names that always route outside the VPN, '
                        'separate from split-tunnel bypass/only rules.',
                        style: TextStyle(fontSize: 12, color: Colors.white38)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _trustedAppController,
                            style: const TextStyle(color: Colors.white),
                            decoration: InputDecoration(
                              hintText: 'com.example.app',
                              hintStyle: const TextStyle(
                                  color: Colors.white24, fontSize: 12),
                              filled: true,
                              fillColor: Colors.white.withValues(alpha: 0.04),
                              border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8)),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 12),
                            ),
                            onSubmitted: (val) async {
                              final pkg = val.trim();
                              if (pkg.isEmpty || _trustedApps.contains(pkg)) {
                                _trustedAppController.clear();
                                return;
                              }
                              setState(() {
                                _trustedApps = [..._trustedApps, pkg];
                              });
                              await StorageService.instance.setPreference(
                                  'trusted_apps', jsonEncode(_trustedApps));
                              _trustedAppController.clear();
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.add,
                              color: kBrandCyan, size: 20),
                          onPressed: () async {
                            final pkg = _trustedAppController.text.trim();
                            if (pkg.isEmpty || _trustedApps.contains(pkg))
                              return;
                            setState(() {
                              _trustedApps = [..._trustedApps, pkg];
                            });
                            await StorageService.instance.setPreference(
                                'trusted_apps', jsonEncode(_trustedApps));
                            _trustedAppController.clear();
                          },
                        ),
                      ],
                    ),
                    if (_trustedApps.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final pkg in _trustedApps)
                            Chip(
                              label: Text(pkg,
                                  style: const TextStyle(fontSize: 11)),
                              deleteIcon: const Icon(Icons.close, size: 16),
                              onDeleted: () async {
                                setState(() {
                                  _trustedApps = _trustedApps
                                      .where((p) => p != pkg)
                                      .toList();
                                });
                                await StorageService.instance.setPreference(
                                    'trusted_apps', jsonEncode(_trustedApps));
                              },
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Auto-connect on boot',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'Restore the last manual tunnel after device restart',
                          style: TextStyle(color: Colors.white38)),
                      value: AppSettings.instance.autoConnectOnBoot,
                      onChanged: (value) async {
                        await AppSettings.instance.setAutoConnectOnBoot(value);
                        setSheetState(() {});
                        await _syncBootBundle();
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Dark mode',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'Light theme available for daylight reading',
                          style: TextStyle(color: Colors.white38)),
                      value: AppSettings.instance.darkMode,
                      onChanged: (value) async {
                        await AppSettings.instance.setDarkMode(value);
                        setSheetState(() {});
                      },
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Accent color',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text(
                          'Personalize the interface color scheme',
                          style: TextStyle(color: Colors.white38)),
                      trailing: SizedBox(
                        width: 140,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            for (var i = 0; i < AppTheme.accents.length; i++)
                              GestureDetector(
                                onTap: () async {
                                  await AppSettings.instance.setAccent(i);
                                  setSheetState(() {});
                                },
                                child: Container(
                                  width: 22,
                                  height: 22,
                                  margin: const EdgeInsets.only(left: 4),
                                  decoration: BoxDecoration(
                                    color: AppTheme.accents[i].primary,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color:
                                          AppSettings.instance.accentIndex == i
                                              ? Colors.white
                                              : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Language',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text('Interface language',
                          style: TextStyle(color: Colors.white38)),
                      trailing: DropdownButton<String>(
                        value: AppSettings.instance.languageCode,
                        dropdownColor: kDark,
                        style: const TextStyle(color: Colors.white),
                        items: AppStrings.supportedLanguages
                            .map((l) => DropdownMenuItem(
                                  value: l.code,
                                  child: Text(l.label),
                                ))
                            .toList(),
                        onChanged: (value) async {
                          if (value == null) return;
                          await AppSettings.instance.setLanguage(value);
                          setSheetState(() {});
                        },
                      ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Split tunneling',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text('Choose which apps bypass the VPN',
                          style: TextStyle(color: Colors.white38)),
                      trailing:
                          const Icon(Icons.apps, color: kBrandCyan, size: 20),
                      onTap: () => showSplitTunnel(context),
                    ),
                    const SizedBox(height: 12),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Memory clean',
                          style: TextStyle(color: Colors.white)),
                      subtitle: const Text('Clear app cache and free memory',
                          style: TextStyle(color: Colors.white38)),
                      trailing: const Icon(Icons.cleaning_services,
                          color: kBrandCyan, size: 20),
                      onTap: _cleanMemory,
                    ),
                    const SizedBox(height: 12),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Rotate encryption keys',
                          style: TextStyle(color: kBrandCyan)),
                      subtitle: const Text(
                          'Re-seal all stored data under a fresh master key',
                          style: TextStyle(color: Colors.white38)),
                      trailing: const Icon(Icons.sync_lock,
                          color: kBrandCyan, size: 20),
                      onTap: _confirmRotateKeys,
                    ),
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Clear all data',
                          style: TextStyle(color: Colors.redAccent)),
                      subtitle: const Text(
                          'Delete all configs, gateways, and settings',
                          style: TextStyle(color: Colors.white38)),
                      trailing: const Icon(Icons.delete_forever,
                          color: Colors.redAccent, size: 20),
                      onTap: _confirmClearData,
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _runLeakTest,
                      icon: const Icon(Icons.science),
                      label: const Text('Run leak test'),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: _exportCrashLogs,
                      icon: const Icon(Icons.bug_report),
                      label: const Text('Export crash logs'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.orange.shade800,
                      ),
                    ),
                  ],
                ), // Column
              ), // SingleChildScrollView
            ), // SizedBox
          ), // Padding
        ), // SafeArea
      ), // StatefulBuilder
    ); // showModalBottomSheet
  }

  /// Runs a combined DNS + WebRTC leak test and shows the results in a
  /// dedicated leak-test sheet.
  Future<void> _runLeakTest() async {
    if (!_connected) {
      setState(() => _statusDetail =
          'Connect the tunnel first — a leak test while disconnected '
              'would expose your real IP.');
      return;
    }
    setState(() => _statusDetail = 'Running leak test…');

    final dns = await IpService.getDnsLeak();
    final webrtc = await IpService.getWebRTCLeak();
    // Fresh egress IP through the tunnel, so the sheet can tell whether
    // the DNS-test egress actually travelled through the tunnel (and
    // changed versus the real IP captured before connect).
    Map<String, String> fresh = const {};
    try {
      fresh = await IpService.fetchCurrentIP();
    } catch (_) {}
    final freshIp = fresh['ip'] ?? '';
    const badIps = {'Offline', 'Unknown', 'Blocked', '-', ''};
    final tunnelIp = !badIps.contains(freshIp)
        ? freshIp
        : !badIps.contains(_ip)
            ? _ip
            : _daemon.verifiedEgressIp;

    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => LeakTestSheet(
        dnsIp: dns['dns_ip'] ?? 'Unknown',
        dnsCountry: dns['dns_country'] ?? 'Unknown',
        tunnelIp: tunnelIp,
        preConnectIp: _daemon.preConnectIp,
        webrtcAvailable: webrtc['webrtc_available'] as bool? ?? false,
        webrtcIps: (webrtc['webrtc_ips'] as List? ?? const []).cast<String>(),
        webrtcLeak: webrtc['webrtc_leak'] as bool? ?? false,
      ),
    );
    if (!mounted) return;
    setState(() => _statusDetail = 'Leak test complete.');
  }

  /// Export crash logs to a shareable JSON file.
  Future<void> _exportCrashLogs() async {
    setState(() => _statusDetail = 'Exporting crash logs…');
    try {
      final file = await CrashLogService.instance.exportLogs();
      await Share.shareXFiles([XFile(file.path)],
          text: 'Kryvnox VPN Crash Logs Export');
      if (!mounted) return;
      setState(() => _statusDetail = 'Crash logs exported.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusDetail = 'Export failed: $e');
    }
  }

  /// Clear app cache and free memory.
  Future<void> _cleanMemory() async {
    setState(() => _statusDetail = 'Cleaning memory…');
    try {
      await _daemon.clearMemoryCache();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _statusDetail = 'Memory cleaned.');
  }

  /// Show confirmation dialog before rotating the master encryption key.
  void _confirmRotateKeys() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kDark,
        title: const Text('Rotate encryption keys?',
            style: TextStyle(color: kBrandCyan)),
        content: const Text(
            'Every stored value is decrypted and re-sealed under a fresh '
            'master key. Old key material is destroyed. Corrupted or '
            'tampered files are dropped.',
            style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel', style: TextStyle(color: Colors.white)),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              _rotateKeys();
            },
            child: const Text('Rotate', style: TextStyle(color: kBrandCyan)),
          ),
        ],
      ),
    );
  }

  /// Rotate the master encryption key, re-sealing everything stored.
  Future<void> _rotateKeys() async {
    setState(() => _statusDetail = 'Rotating encryption keys…');
    try {
      final count = await StorageService.instance.rotateKeys();
      if (!mounted) return;
      setState(
          () => _statusDetail = 'Keys rotated — $count value(s) re-sealed.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusDetail = 'Key rotation failed: $e');
    }
  }

  /// Show confirmation dialog before clearing all app data.
  void _confirmClearData() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kDark,
        title: const Text('Clear all data?',
            style: TextStyle(color: Colors.redAccent)),
        content: const Text(
            'This will delete all VPN configs, gateways, saved settings, '
            'and pool data. This cannot be undone.',
            style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel', style: TextStyle(color: Colors.white)),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              _clearData();
            },
            child: const Text('Clear All',
                style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
  }

  /// Clear all app data via Android platform channel, plus the Dart-side
  /// storage directory and master key (panic wipe) so no envelope or key
  /// material survives on any platform.
  Future<void> _clearData() async {
    setState(() => _statusDetail = 'Clearing all data…');
    try {
      await _daemon.clearAppData();
    } catch (_) {}
    try {
      await StorageService.instance.wipeAll();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _statusDetail = 'All data cleared.');

    // Reset local state after clearing
    _pool.invalidateCache();
    setState(() {
      _ip = 'Offline';
      _country = '--';
      _city = '--';
      _autoState = _AutoState.idle;
      _poolConfigs = [];
      _poolProtocolGroups = {};
      _selectedPoolConfig = null;
      _poolStatus = '';
      _selectedPoolProtocol = null;
      _connected = false;
      _stateText = 'Disconnected';
      _wgController.clear();
      _ovpnController.clear();
      _hop1Controller.clear();
      _hop2Controller.clear();
      _hop3Controller.clear();
    });
  }

  void _showTrafficStats() {
    if (!_connected) {
      setState(() => _statusDetail = 'Connect first to see traffic.');
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kDark,
      builder: (_) => TrafficStatsSheet(loadStats: _daemon.getTrafficStats),
    );
  }

  Future<void> _disconnect() async {
    try {
      setState(() => _busy = true);
      await _daemon.disconnect();
      await StorageService.instance.rotateGateway();
      IpService.tunnelUp = false; // block third-party lookups immediately
    } catch (e) {
      if (mounted) setState(() => _statusDetail = 'Disconnect failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          // Always land on a clean Disconnected state: no stale
          // "Connecting…" text or IP from the finished session.
          if (!_connected) _resetConnectionUi();
        });
        // Show the real (non-tunnel) IP on the card again.
        if (!_connected) unawaited(_fetchCurrentIp());
      }
    }
  }

  Future<void> _saveWireGuardConfig() async {
    final configText = _manualProtocol == 'openvpn'
        ? _ovpnController.text.trim()
        : _wgController.text.trim();
    if (configText.isEmpty) return;

    await StorageService.instance.saveConfig(
      VpnConfig(
        id: 'manual_${_manualProtocol}',
        name: 'Manual ${_manualProtocol.toUpperCase()}',
        protocol: _manualProtocol,
        country: '-',
        rawConfig: configText,
        lastSeen: DateTime.now(),
      ),
    );
    if (mounted) setState(() {});
  }

  void _showPasteSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: kDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => StatefulBuilder(
        builder: (_, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: MediaQuery.of(context).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Paste VPN Config',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: kBrandCyan)),
              const SizedBox(height: 8),
              const Text('Paste the full config from your VPN provider.',
                  style: TextStyle(color: Colors.white54, fontSize: 12)),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Text('Protocol: ',
                      style: TextStyle(fontSize: 11, color: Colors.white38)),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: _manualProtocol,
                    dropdownColor: Colors.white.withValues(alpha: 0.05),
                    style: const TextStyle(color: Colors.white),
                    items: const [
                      DropdownMenuItem(
                          value: 'wireguard', child: Text('WireGuard')),
                      DropdownMenuItem(
                          value: 'openvpn', child: Text('OpenVPN')),
                    ],
                    onChanged: (val) async {
                      setSheetState(() => _manualProtocol = val!);
                      await StorageService.instance
                          .setPreference('manual_protocol', _manualProtocol);
                      final savedConfig = StorageService.instance
                          .getConfig('manual_$_manualProtocol');
                      if (savedConfig != null) {
                        if (_manualProtocol == 'openvpn') {
                          _ovpnController.text = savedConfig.rawConfig;
                          _wgController.clear();
                        } else {
                          _wgController.text = savedConfig.rawConfig;
                          _ovpnController.clear();
                        }
                      } else {
                        if (_manualProtocol == 'openvpn') {
                          _ovpnController.clear();
                          _wgController.clear();
                        } else {
                          _wgController.clear();
                          _ovpnController.clear();
                        }
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => showQrImport(context, (config) {
                        setSheetState(() {
                          _manualProtocol = config.protocol;
                          if (config.protocol == 'openvpn') {
                            _ovpnController.text = config.rawConfig;
                          } else {
                            _wgController.text = config.rawConfig;
                          }
                        });
                      }),
                      icon: const Icon(Icons.qr_code_scanner, size: 18),
                      label: const Text('QR / paste import'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => showProfileManager(
                        context,
                        currentProtocol: _manualProtocol,
                        currentRaw: _manualProtocol == 'openvpn'
                            ? _ovpnController.text
                            : _wgController.text,
                        onLoad: (profile) {
                          setSheetState(() {
                            _manualProtocol = profile.protocol;
                            if (profile.protocol == 'openvpn') {
                              _ovpnController.text = profile.rawConfig;
                            } else {
                              _wgController.text = profile.rawConfig;
                            }
                          });
                        },
                      ),
                      icon: const Icon(Icons.bookmark, size: 18),
                      label: const Text('Profiles'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_manualProtocol == 'wireguard') ...[
                const Text('WireGuard Config',
                    style: TextStyle(fontSize: 11, color: Colors.white38)),
                const SizedBox(height: 4),
                TextField(
                  controller: _wgController,
                  maxLines: 12,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    hintText:
                        '[Interface]\nPrivateKey = ...\nAddress = ...\nDNS = ...\n\n[Peer]\nPublicKey = ...\nEndpoint = ...\nAllowedIPs = 0.0.0.0/0',
                    hintStyle:
                        const TextStyle(color: Colors.white24, fontSize: 11),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.04),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ] else ...[
                const Text('OpenVPN Config',
                    style: TextStyle(fontSize: 11, color: Colors.white38)),
                const SizedBox(height: 4),
                TextField(
                  controller: _ovpnController,
                  maxLines: 12,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    hintText: 'client\nremote host 1194 udp\n<ca>...</ca>\n...',
                    hintStyle:
                        const TextStyle(color: Colors.white24, fontSize: 11),
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.04),
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: kBrandCyan),
                  onPressed: () async {
                    await _saveWireGuardConfig();
                    if (!mounted) return;
                    Navigator.pop(context);
                  },
                  child: const Text('Save Config',
                      style: TextStyle(
                          color: Colors.black, fontWeight: FontWeight.bold)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showManualThreeHopSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: kDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Manual 3-Hop Config',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: kBrandCyan)),
            const SizedBox(height: 8),
            const Text(
                'Paste 3 configs: Hop 1 (WireGuard/OpenVPN entry) → Hop 2 (VLESS/VMess/SS/etc middle) → Hop 3 (Trojan/ShadowTLS exit).',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
            const SizedBox(height: 8),
            const Text('Hop 1 · Entry (WireGuard / OpenVPN)',
                style: TextStyle(fontSize: 11, color: Colors.white38)),
            const SizedBox(height: 4),
            TextField(
              controller: _hop1Controller,
              maxLines: 6,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              decoration: InputDecoration(
                hintText:
                    '[Interface]\nPrivateKey = ...\nor\nvless://.../trojan://...',
                hintStyle: const TextStyle(color: Colors.white24, fontSize: 10),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.04),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
            const SizedBox(height: 8),
            const Text('Hop 2 · Middle (VLESS / VMess / Shadowsocks / etc)',
                style: TextStyle(fontSize: 11, color: Colors.white38)),
            const SizedBox(height: 4),
            TextField(
              controller: _hop2Controller,
              maxLines: 4,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              decoration: InputDecoration(
                hintText: 'vless://uuid@host:port?security=tls',
                hintStyle: const TextStyle(color: Colors.white24, fontSize: 10),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.04),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
            const SizedBox(height: 8),
            const Text('Hop 3 · Exit (Trojan / ShadowTLS)',
                style: TextStyle(fontSize: 11, color: Colors.white38)),
            const SizedBox(height: 4),
            TextField(
              controller: _hop3Controller,
              maxLines: 4,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              decoration: InputDecoration(
                hintText: 'trojan://password@host:port?sni=...',
                hintStyle: const TextStyle(color: Colors.white24, fontSize: 10),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.04),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: kBrandPink),
                onPressed: () async {
                  Navigator.pop(context);
                  await _connectManualThreeHop();
                },
                child: const Text('Connect 3-Hop',
                    style: TextStyle(
                        color: Colors.black, fontWeight: FontWeight.bold)),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: kBrandCyan),
                ),
                onPressed: () async {
                  Navigator.pop(context);
                  await _validateManualThreeHop();
                },
                child: const Text('Validate 3-Hop Config',
                    style: TextStyle(
                        color: kBrandCyan, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Align(
                  alignment: Alignment.topRight,
                  child: IconButton(
                    tooltip: 'Settings',
                    onPressed: _showSettingsSheet,
                    icon:
                        const Icon(Icons.settings_outlined, color: kBrandCyan),
                  ),
                ),
                const SizedBox(height: 24),
                Container(
                  width: 110,
                  height: 110,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: kBrandCyan, width: 2),
                    boxShadow: [
                      BoxShadow(
                          color: kBrandCyan.withValues(alpha: 0.4),
                          blurRadius: 30)
                    ],
                  ),
                  alignment: Alignment.center,
                  child: const Text('K',
                      style: TextStyle(
                          fontSize: 56,
                          fontWeight: FontWeight.w900,
                          color: kBrandPink,
                          shadows: [
                            Shadow(color: kBrandPink, blurRadius: 25)
                          ])),
                ),
                const SizedBox(height: 12),
                const Text('KRYVNOX VPN',
                    style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 3)),
                const Text('Free. Private. We Never Watch You.',
                    style: TextStyle(fontSize: 12, color: Colors.white38)),
                if (_connectionMode == _ConnectionMode.automatic) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: Colors.amber.withValues(alpha: 0.5)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.warning_amber_rounded,
                            color: Colors.amber, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('Public pool warning',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.amber)),
                              const SizedBox(height: 4),
                              Text(
                                'Automatic mode uses public, untrusted servers. '
                                'Operators may observe or manipulate traffic. '
                                'Do not use for sensitive systems without authorization.',
                                style: TextStyle(
                                    fontSize: 12, color: Colors.white70),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Text(_stateText,
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: _connected ? kBrandCyan : Colors.white54)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(16),
                    border:
                        Border.all(color: Colors.white.withValues(alpha: 0.1)),
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('IP',
                              style: TextStyle(
                                  fontSize: 11, color: Colors.white38)),
                          Text(_ip,
                              style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                  fontFamily: 'monospace')),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Country',
                              style: TextStyle(
                                  fontSize: 11, color: Colors.white38)),
                          Text('$_country · $_city',
                              style: const TextStyle(
                                  fontSize: 14, color: Colors.white70)),
                        ],
                      ),
                      if (_connected) ...[
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Session',
                                style: TextStyle(
                                    fontSize: 11, color: Colors.white38)),
                            Text(_durationText,
                                style: const TextStyle(
                                    fontSize: 14,
                                    color: kBrandCyan,
                                    fontFamily: 'monospace')),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Today',
                                style: TextStyle(
                                    fontSize: 11, color: Colors.white38)),
                            Text(
                                '${_fmtBytes(TrafficStatsStore.instance.todayCached.rx)} ↓ / ${_fmtBytes(TrafficStatsStore.instance.todayCached.tx)} ↑',
                                style: const TextStyle(
                                    fontSize: 13, color: Colors.white70)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        TrafficGraph(
                            rxSamples: _rxSamples, txSamples: _txSamples),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: ['WATCH', 'BROWSE', 'GHOST'].map((preset) {
                    final selected = preset == _preset;
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            side: BorderSide(
                                color: selected ? kBrandPink : Colors.white24),
                            backgroundColor: selected
                                ? kBrandPink.withValues(alpha: 0.12)
                                : Colors.transparent,
                          ),
                          onPressed: () => _setPreset(preset),
                          child: Text(preset,
                              style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color:
                                      selected ? kBrandPink : Colors.white54)),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                SegmentedButton<_ConnectionMode>(
                  segments: const [
                    ButtonSegment(
                      value: _ConnectionMode.automatic,
                      label: Text('Automatic', style: TextStyle(fontSize: 12)),
                    ),
                    ButtonSegment(
                      value: _ConnectionMode.manual,
                      label: Text('Manual', style: TextStyle(fontSize: 12)),
                    ),
                    ButtonSegment(
                      value: _ConnectionMode.threeHop,
                      label: Text('3 Hop', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                  selected: {_connectionMode},
                  onSelectionChanged: _busy || _connected
                      ? null
                      : (selection) => _setConnectionMode(selection.first),
                  style: ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _connectionMode == _ConnectionMode.automatic
                      ? 'Find public configs and build a supported route for you.'
                      : _connectionMode == _ConnectionMode.threeHop
                          ? 'Build a real 3-hop chain (Entry → Middle → Exit).'
                          : 'Use your own WireGuard configuration.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: Colors.white38),
                ),
                if (_plainStatus(_statusDetail).isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(_plainStatus(_statusDetail),
                      textAlign: TextAlign.center,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white38)),
                ],
                if (_attemptLog.isNotEmpty)
                  TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        backgroundColor: const Color(0xFF0A0E14),
                        title: const Text('Connection details',
                            style: TextStyle(color: Colors.white)),
                        content: SizedBox(
                          width: 420,
                          child: SingleChildScrollView(
                            child: SelectableText(
                              _attemptLog.join('\n'),
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.white70),
                            ),
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext),
                            child: const Text('Close'),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('View details',
                        style: TextStyle(fontSize: 11, color: Colors.white38)),
                  ),
                const SizedBox(height: 24),
                GestureDetector(
                  onTap: _busy
                      ? null
                      : (_connected ? _disconnect : _connectSelectedMode),
                  child: Container(
                    width: 190,
                    height: 190,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: _connected
                          ? const LinearGradient(
                              colors: [kBrandPink, kBrandCyan])
                          : const LinearGradient(
                              colors: [Color(0xFF16202B), Color(0xFF16202B)]),
                      border: Border.all(
                          color: _connected ? Colors.transparent : kBrandCyan,
                          width: 3),
                      boxShadow: [
                        BoxShadow(
                            color: (_connected ? kBrandPink : kBrandCyan)
                                .withValues(alpha: 0.35),
                            blurRadius: 40)
                      ],
                    ),
                    alignment: Alignment.center,
                    child: _busy
                        ? const CircularProgressIndicator(color: kBrandCyan)
                        : Text(_connected ? 'DISCONNECT' : 'CONNECT',
                            style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w900,
                                color: _connected ? Colors.white : kBrandCyan)),
                  ),
                ),
                const SizedBox(height: 24),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _runLeakTest,
                      icon: const Icon(Icons.science, color: kBrandCyan),
                      label: const Text('Leak test'),
                    ),
                    OutlinedButton.icon(
                      // Rotation is only enabled for a live Automatic
                      // session with a ready pool (guarded again inside
                      // _toggleRotation).
                      onPressed: (_connected &&
                              _connectionMode == _ConnectionMode.automatic &&
                              _poolConfigs.isNotEmpty)
                          ? _toggleRotation
                          : null,
                      icon: Icon(
                        _rotationPaused ? Icons.play_arrow : Icons.pause,
                        color: kBrandPink,
                      ),
                      label: Text(_rotationPaused
                          ? 'Resume rotation'
                          : 'Pause rotation'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _showTrafficStats,
                      icon: const Icon(Icons.query_stats, color: kBrandCyan),
                      label: const Text('Traffic stats'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_poolStatus.isNotEmpty) ...[
                  Text(_poolStatus,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 11, color: kBrandCyan)),
                  const SizedBox(height: 8),
                ],
                if (_poolConfigs.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: Colors.white.withValues(alpha: 0.1)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Top VPNs from Free Pool',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                    color: kBrandCyan)),
                            Text('${_poolConfigs.length} configs',
                                style: const TextStyle(
                                    fontSize: 11, color: Colors.white38)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        // Protocol type filter chips
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            FilterChip(
                              label: Text('All (${_poolConfigs.length})',
                                  style: const TextStyle(fontSize: 10)),
                              selected: _selectedPoolProtocol == null,
                              onSelected: (_) =>
                                  setState(() => _selectedPoolProtocol = null),
                            ),
                            ..._poolProtocolGroups.entries.map((entry) {
                              final protocol = entry.key;
                              final isSelected =
                                  _selectedPoolProtocol == protocol;
                              return FilterChip(
                                label: Text(
                                    '${protocol.toUpperCase()} (${entry.value.length})',
                                    style: const TextStyle(fontSize: 10)),
                                selected: isSelected,
                                onSelected: (_) => setState(
                                    () => _selectedPoolProtocol = protocol),
                              );
                            }),
                          ],
                        ),
                        const SizedBox(height: 8),
                        // Show configs filtered by selected protocol
                        ...(_selectedPoolProtocol == null
                                ? _poolConfigs
                                : _poolProtocolGroups[_selectedPoolProtocol!] ??
                                    [])
                            .take(20)
                            .map((config) {
                          final selected = _selectedPoolConfig?.id == config.id;
                          return InkWell(
                            onTap: () async {
                              setState(() => _selectedPoolConfig = config);
                              await StorageService.instance.saveConfig(config);
                            },
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 6),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: selected
                                    ? kBrandCyan.withValues(alpha: 0.2)
                                    : Colors.white.withValues(alpha: 0.03),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: selected
                                      ? kBrandCyan
                                      : Colors.white.withValues(alpha: 0.1),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Text(_countryFlag(config.country),
                                      style: const TextStyle(fontSize: 16)),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Text(
                                              config.name.length > 25
                                                  ? '${config.name.substring(0, 25)}…'
                                                  : config.name,
                                              style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                  color: Colors.white),
                                            ),
                                            if (config.pingMs > 0) ...[
                                              const SizedBox(width: 8),
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 6,
                                                        vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: config.pingMs == 0
                                                      ? Colors.white.withValues(
                                                          alpha: 0.1)
                                                      : config.pingMs < 100
                                                          ? Colors.green
                                                              .withValues(
                                                                  alpha: 0.2)
                                                          : config.pingMs < 300
                                                              ? Colors.orange
                                                                  .withValues(
                                                                      alpha:
                                                                          0.2)
                                                              : Colors.red
                                                                  .withValues(
                                                                      alpha:
                                                                          0.2),
                                                  borderRadius:
                                                      BorderRadius.circular(4),
                                                ),
                                                child: Text(
                                                  config.pingMs == 0
                                                      ? '— ms'
                                                      : '${config.pingMs}ms',
                                                  style: TextStyle(
                                                      fontSize: 10,
                                                      color: config.pingMs == 0
                                                          ? Colors.white54
                                                          : config.pingMs < 100
                                                              ? Colors.green
                                                              : config.pingMs <
                                                                      300
                                                                  ? Colors
                                                                      .orange
                                                                  : Colors.red),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                        Text(
                                          '${config.protocol.toUpperCase()} · ${config.country.toUpperCase()}',
                                          style: const TextStyle(
                                              fontSize: 10,
                                              color: Colors.white38),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (selected)
                                    const Icon(Icons.check_circle,
                                        color: kBrandCyan, size: 20),
                                  IconButton(
                                    tooltip: 'Copy config',
                                    icon: const Icon(Icons.copy,
                                        color: Colors.white54, size: 18),
                                    onPressed: () async {
                                      final buildContext = context;
                                      await Clipboard.setData(ClipboardData(
                                          text: config.rawConfig));
                                      if (!mounted) return;
                                      ScaffoldMessenger.of(buildContext)
                                          .showSnackBar(const SnackBar(
                                        content:
                                            Text('Config copied to clipboard'),
                                        duration: Duration(seconds: 2),
                                      ));
                                    },
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _busy || _selectedPoolConfig == null
                          ? null
                          : _connectSelectedPoolConfig,
                      icon: const Icon(Icons.vpn_key, color: kBrandCyan),
                      label: const Text('Connect Selected VPN'),
                    ),
                  ),
                ],
                if (_connectionMode == _ConnectionMode.automatic ||
                    _connectionMode == _ConnectionMode.threeHop) ...[
                  OutlinedButton.icon(
                    // While fetching, the button becomes Cancel (spinner +
                    // tap-to-cancel kills the pool isolate); otherwise it
                    // is disabled whenever the UI is busy.
                    onPressed: _pool.isRefreshing
                        ? _cancelPoolRefresh
                        : (_busy ? null : () => _fetchFreePool()),
                    icon: _pool.isRefreshing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: kBrandCyan),
                          )
                        : const Icon(Icons.cloud_download, color: kBrandCyan),
                    label: Text(
                        _pool.isRefreshing
                            ? 'Cancel refresh'
                            : 'Refresh public configs',
                        style: const TextStyle(color: Colors.white70)),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed:
                        _busy && !_pool.isRefreshing ? null : _showPoolDebug,
                    icon: const Icon(Icons.bug_report, color: kBrandCyan),
                    label: const Text('Pool debug',
                        style: TextStyle(color: Colors.white70)),
                  ),
                ] else
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _showPasteSheet,
                    icon: const Icon(Icons.edit_note, color: kBrandCyan),
                    label: Text(
                      _manualProtocol == 'openvpn'
                          ? (_ovpnController.text.trim().isEmpty
                              ? 'Add OpenVPN config'
                              : 'Edit OpenVPN config')
                          : (_wgController.text.trim().isEmpty
                              ? 'Add WireGuard config'
                              : 'Edit WireGuard config'),
                    ),
                  ),
                const SizedBox(height: 24),
                const Text('Android: WireGuard or supported sing-box route',
                    style: TextStyle(fontSize: 11, color: Colors.white24)),
                const SizedBox(height: 8),
                const Text(
                    'Entry: WireGuard, OpenVPN (VPNGate). Middle: VLESS, VMess, Shadowsocks 2022, Hysteria2, AnyTLS, TUIC. Exit: Trojan, ShadowTLS.',
                    style: TextStyle(fontSize: 10, color: Colors.white24)),
                const SizedBox(height: 4),
                const Text(
                    'Not supported: AmneziaWG, IPSec/IKEv1, SoftEther, TINC, Trojan-Go, SOCKS.',
                    style: TextStyle(fontSize: 10, color: Colors.white24)),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _poolSub?.cancel();
    _rotationTimer?.cancel();
    _ipTimer?.cancel();
    _watchdogTimer?.cancel();
    _durationTimer?.cancel();
    _shortcutPollTimer?.cancel();
    _connectivitySub?.cancel();
    _stopGraphTimer();
    _daemon.stop();
    _wgController.dispose();
    _hop1Controller.dispose();
    _hop2Controller.dispose();
    _hop3Controller.dispose();
    _ovpnController.dispose();
    super.dispose();
  }
}

class _ValidatedGateway {
  final Gateway key;
  final String value;
  final String previousConfig;

  _ValidatedGateway({
    required this.key,
    required this.value,
    required this.previousConfig,
  });
}

/// DNS + WebRTC leak test results sheet, shown while the tunnel is up.
class LeakTestSheet extends StatelessWidget {
  final String dnsIp;
  final String dnsCountry;
  final String tunnelIp;
  final String preConnectIp;
  final bool webrtcAvailable;
  final List<String> webrtcIps;
  final bool webrtcLeak;

  const LeakTestSheet({
    super.key,
    required this.dnsIp,
    required this.dnsCountry,
    required this.tunnelIp,
    required this.preConnectIp,
    required this.webrtcAvailable,
    required this.webrtcIps,
    required this.webrtcLeak,
  });

  @override
  Widget build(BuildContext context) {
    // Verdict rules:
    // - FAILED / tunnel not routing: the DNS-test egress is unavailable,
    //   or it still equals the real IP captured before connect (traffic
    //   never entered the tunnel).
    // - LEAK: DNS egress differs from the tunnel's verified egress IP.
    // - NO LEAKS: DNS egress matches the tunnel IP (and changed vs the
    //   pre-connect IP when that was captured) and no WebRTC leak.
    const badIps = {'Offline', 'Unknown', 'Blocked', '-', ''};
    final dnsBad = badIps.contains(dnsIp);
    final ipUnchanged = !badIps.contains(preConnectIp) && dnsIp == preConnectIp;
    final tunnelNotRouting = dnsBad || ipUnchanged;
    final dnsThroughTunnel =
        !tunnelNotRouting && !badIps.contains(tunnelIp) && dnsIp == tunnelIp;
    final dnsLeak = !tunnelNotRouting && !dnsThroughTunnel;
    final anyLeak = dnsLeak || webrtcLeak;
    final allClear = dnsThroughTunnel && !anyLeak;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Leak Test',
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: kBrandCyan)),
            const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: tunnelNotRouting
                        ? Colors.redAccent.withValues(alpha: 0.2)
                        : anyLeak
                            ? Colors.redAccent.withValues(alpha: 0.2)
                            : kBrandCyan.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: tunnelNotRouting
                          ? Colors.redAccent
                          : anyLeak
                              ? Colors.redAccent
                              : kBrandCyan,
                      width: 1,
                    ),
                  ),
                  child: Text(
                    tunnelNotRouting
                        ? 'FAILED - TUNNEL NOT ROUTING'
                        : allClear
                            ? 'NO LEAKS'
                            : 'LEAK DETECTED',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: tunnelNotRouting
                          ? Colors.redAccent
                          : anyLeak
                              ? Colors.redAccent
                              : kBrandCyan,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _LeakRow(
              label: 'Tunnel',
              value: tunnelIp,
              leaked: tunnelNotRouting,
              detail: 'IP before connect: $preConnectIp',
            ),
            const SizedBox(height: 10),
            _LeakRow(
              label: 'DNS',
              value: '$dnsIp · $dnsCountry',
              leaked: tunnelNotRouting || dnsLeak,
              detail: dnsBad
                  ? (dnsIp == 'Blocked'
                      ? 'DNS lookup refused'
                      : 'Tunnel not routing DNS')
                  : ipUnchanged
                      ? 'Exit IP unchanged ($dnsIp) — tunnel not routing'
                      : dnsLeak
                          ? 'DNS egress differs from tunnel IP ($tunnelIp)'
                          : 'DNS egress matches tunnel IP',
            ),
            const SizedBox(height: 10),
            _LeakRow(
              label: 'WebRTC',
              value: webrtcAvailable
                  ? (webrtcIps.isNotEmpty
                      ? webrtcIps.join(', ')
                      : 'none detected')
                  : 'N/A (mobile)',
              leaked: webrtcLeak,
              detail: webrtcAvailable && webrtcLeak
                  ? 'Public WebRTC IP exposed — tunnel bypassed'
                  : webrtcAvailable
                      ? 'No WebRTC leak detected'
                      : 'Not Tested',
            ),
            const SizedBox(height: 16),
            const Divider(color: Colors.white12),
            const SizedBox(height: 12),
            const Text(
              'A "leak" means a DNS resolver or WebRTC candidate reveals an IP '
              'outside the VPN tunnel. DNS results reflect the resolver the '
              'tunnel uses; WebRTC only applies when a WebView with '
              'RTCPeerConnection is in use.',
              style: TextStyle(fontSize: 11, color: Colors.white38),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => Navigator.pop(context),
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: kBrandCyan)),
                child: const Text('Close'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LeakRow extends StatelessWidget {
  final String label;
  final String value;
  final bool leaked;
  final String? detail;

  const _LeakRow({
    required this.label,
    required this.value,
    required this.leaked,
    this.detail,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 70,
          child: Text(label,
              style: const TextStyle(fontSize: 12, color: Colors.white38)),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: leaked ? Colors.redAccent : kBrandCyan,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(value,
                        style: const TextStyle(
                            fontSize: 13,
                            color: Colors.white,
                            fontFamily: 'monospace')),
                  ),
                ],
              ),
              if (detail != null) ...[
                const SizedBox(height: 2),
                Text(detail!,
                    style:
                        const TextStyle(fontSize: 10, color: Colors.white54)),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Real-time traffic speed graph shown while the tunnel is active.
/// Displays RX/TX bytes-per-second samples collected every second.
class TrafficGraph extends StatelessWidget {
  final List<int> rxSamples;
  final List<int> txSamples;

  const TrafficGraph({
    super.key,
    required this.rxSamples,
    required this.txSamples,
  });

  @override
  Widget build(BuildContext context) {
    if (rxSamples.isEmpty) {
      return const SizedBox.shrink();
    }
    final max =
        <int>[...rxSamples, ...txSamples].reduce((a, b) => a > b ? a : b);
    final scale = max > 0 ? 120.0 / max : 1.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Traffic',
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.bold, color: kBrandCyan)),
        const SizedBox(height: 8),
        SizedBox(
          height: 100,
          child: CustomPaint(
            size: Size(double.infinity, 100),
            painter: _TrafficPainter(rxSamples, txSamples, scale),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('RX: ${_fmtGraph(rxSamples.last)}',
                style: const TextStyle(fontSize: 10, color: Colors.white54)),
            Text('TX: ${_fmtGraph(txSamples.last)}',
                style: const TextStyle(fontSize: 10, color: Colors.white54)),
            Text('Peak: ${_fmtGraph(max)}',
                style: const TextStyle(fontSize: 10, color: Colors.white38)),
          ],
        ),
      ],
    );
  }

  String _fmtGraph(int bytes) {
    if (bytes < 1024) return '$bytes B/s';
    if (bytes < 1_048_576) return '${(bytes / 1024).toStringAsFixed(1)} KB/s';
    return '${(bytes / 1_048_576).toStringAsFixed(2)} MB/s';
  }
}

class _TrafficPainter extends CustomPainter {
  final List<int> rxSamples;
  final List<int> txSamples;
  final double scale;

  _TrafficPainter(this.rxSamples, this.txSamples, this.scale);

  @override
  void paint(Canvas canvas, Size size) {
    final rxPaint = Paint()
      ..color = kBrandCyan
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final txPaint = Paint()
      ..color = kBrandPink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    if (rxSamples.isEmpty) return;
    final step = size.width / (rxSamples.length - 1).clamp(1, double.maxFinite);

    void drawPath(List<int> samples, Paint paint) {
      final path = Path();
      for (var i = 0; i < samples.length; i++) {
        final x = i * step;
        final y = size.height - (samples[i] * scale);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(path, paint);
    }

    drawPath(rxSamples, rxPaint);
    drawPath(txSamples, txPaint);
  }

  @override
  bool shouldRepaint(covariant _TrafficPainter old) =>
      old.rxSamples != rxSamples ||
      old.txSamples != txSamples ||
      old.scale != scale;
}
