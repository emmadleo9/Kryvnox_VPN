import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../services/app_log.dart';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/vpn_config.dart';
import '../services/app_settings.dart';
import '../services/ip_service.dart';
import '../services/singbox_config_builder.dart';
import '../services/storage_service.dart';
import '../services/traffic_stats_store.dart';
import 'kryvnox_core_ffi.dart';

/// Bridge to Android's VpnService and the Windows Go/sing-box daemon.
class VpnDaemonBridge {
  static const MethodChannel _channel = MethodChannel('dev.kryvnox.vpn/vpn');
  static const _tunAlias = 'kryvnox';

  /// Shared instance for fire-and-forget channel calls (pool-fetch network
  /// bypass). The connect/disconnect UI keeps its own instance; the Android
  /// side of the channel is static, so bypass works from either.
  static final VpnDaemonBridge instance = VpnDaemonBridge();

  /// Test-only: prevents [startDaemon] from opening live loopback sockets
  /// or spawning the daemon executable during widget tests.
  @visibleForTesting
  static bool disableAutoConnectForTest = false;

  Process? _process;
  ServerSocket? _ipcServer;
  Socket? _ipcSocket;
  String? _expectedToken;
  bool _ipcAuthenticated = false;
  bool _networkBypass = false;

  final StreamController<String> _stdin = StreamController<String>.broadcast();
  final StreamController<Map<String, dynamic>> _stdout =
      StreamController<Map<String, dynamic>>.broadcast();

  Completer<bool>? _connectCompleter;
  Completer<void>? _disconnectCompleter;
  Completer<void>? _rotateCompleter;
  Completer<bool>? _singboxStatusCompleter;
  Completer<Map<String, int>>? _trafficStatsCompleter;

  bool _isConnected = false;
  String _currentProtocol = '';
  String _statusDetail = '';
  String _lastPreConnectIp = 'Unknown';
  String _lastVerifiedEgressIp = 'Unknown';
  // Last real pre-connect IP seen this process. After a failed candidate
  // the dying TUN blackholes direct fetches for a while, so later
  // candidates in the same round reuse this baseline instead of
  // capturing 'Offline' again.
  String? _cachedBaselineIp;

  // Set when the daemon reports a missing WireGuard build feature
  // ("WireGuard is not included in this build..."). Automatic mode uses
  // it to skip WireGuard candidates for the rest of the session instead
  // of failing on every one of them; Manual WireGuard is refused early.
  bool _wireGuardUnsupported = false;

  // Callbacks
  Function(bool connected)? onConnectionChanged;
  Function(String status)? onStatusUpdate;
  Function(String error)? onError;

  bool get isConnected => _isConnected;
  String get currentProtocol => _currentProtocol;
  String get statusDetail => _statusDetail;

  /// Real (non-tunnel) IP captured immediately before the current tunnel
  /// started; 'Unknown' when disconnected or never captured (desktop path).
  String get preConnectIp => _isConnected ? _lastPreConnectIp : 'Unknown';

  /// Egress IP verified through the tunnel at connect time.
  String get verifiedEgressIp =>
      _isConnected ? _lastVerifiedEgressIp : 'Unknown';

  /// True once the daemon has reported that this build has no WireGuard
  /// support (missing `with_wireguard` tag). See [_wireGuardUnsupported].
  bool get wireGuardUnsupported => _wireGuardUnsupported;

  /// Short user-facing version of a daemon connect error. The full raw
  /// error stays in [statusDetail] (behind "View details") and is logged
  /// via [debugPrint] by the caller.
  String _shortConnectError(String raw) {
    final buildFeatureError = raw.contains('not included in this build') ||
        raw.contains('rebuild with -tags');
    if (!buildFeatureError) return raw;
    if (raw.contains('WireGuard') || raw.contains('wireguard')) {
      _wireGuardUnsupported = true;
      return 'WireGuard not supported in this build';
    }
    return 'A VPN feature is missing in this build — please reinstall Kryvnox.';
  }

  Future<Map<String, int>> getTrafficStats() async {
    if (Platform.isAndroid) {
      final stats = await _channel.invokeMapMethod<String, int>('trafficStats');
      if (stats == null ||
          !stats.containsKey('rxBytes') ||
          !stats.containsKey('txBytes')) {
        throw StateError('Android returned incomplete tunnel statistics');
      }
      // Persist deltas to the daily/monthly buckets. Failures never break
      // the stats read itself.
      try {
        await TrafficStatsStore.instance
            .record(stats['rxBytes']!, stats['txBytes']!);
      } catch (_) {}
      return stats;
    }

    if (Platform.isWindows) {
      if (!_isConnected) {
        throw StateError('VPN tunnel is not connected');
      }
      final directStats = KryvnoxCoreFfi.instance.getTunStats(_tunAlias);
      if (directStats != null) {
        try {
          await TrafficStatsStore.instance
              .record(directStats['rxBytes']!, directStats['txBytes']!);
        } catch (_) {}
        return directStats;
      }
      if (_hasActiveTransport) {
        final completer = Completer<Map<String, int>>();
        _trafficStatsCompleter = completer;
        await _send({'type': 'traffic_stats', 'payload': {}});
        final stats = await completer.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            _trafficStatsCompleter = null;
            throw TimeoutException('Timed out reading Windows tunnel stats');
          },
        );
        try {
          await TrafficStatsStore.instance
              .record(stats['rxBytes']!, stats['txBytes']!);
        } catch (_) {}
        return stats;
      }
      throw StateError('Windows tunnel adapter "$_tunAlias" is not active');
    }

    throw UnsupportedError(
        'Tunnel traffic statistics are only available on Android and Windows');
  }

  bool get _hasActiveTransport =>
      _process != null || (_ipcSocket != null && _ipcAuthenticated);

  String? _resolveDaemonPath() {
    final exeName =
        Platform.isWindows ? 'kryvnox_daemon.exe' : 'kryvnox_daemon';
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidate = '$exeDir${Platform.pathSeparator}$exeName';
    if (File(candidate).existsSync()) return File(candidate).absolute.path;
    return null;
  }

  /// Start the desktop daemon when running already-elevated or on non-Windows.
  /// On unprivileged Windows, elevation is deferred until [connect] so opening
  /// the app does not trigger an immediate UAC prompt. When the KryvnoxDaemon
  /// service is installed, attach to it instead (no UAC ever).
  Future<bool> startDaemon() async {
    if (disableAutoConnectForTest) {
      return false;
    }
    if (Platform.isAndroid) {
      return true;
    }
    if (_hasActiveTransport) {
      return true;
    }
    if (Platform.isWindows && !KryvnoxCoreFfi.instance.isElevated()) {
      await _tryConnectService();
      return true;
    }
    return _startStdioDaemon();
  }

  Future<bool> _startStdioDaemon() async {
    final daemonPath = _resolveDaemonPath();
    if (daemonPath == null) {
      _statusDetail =
          'kryvnox_daemon.exe not found next to kryvnox_vpn.exe. Place both files in the same folder.';
      onError?.call(_statusDetail);
      return false;
    }

    try {
      _process = await Process.start(
        daemonPath,
        [],
        workingDirectory: File(daemonPath).parent.path,
        mode: ProcessStartMode.normal,
      );

      _stdin.stream.listen((line) {
        _process?.stdin.writeln(line);
      });

      _process!.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_handleDaemonLine);

      _process!.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (line.isNotEmpty) {
          logDebug('Daemon: $line');
        }
      });

      unawaited(_process!.exitCode.then((code) {
        logDebug('Daemon exited with code: $code');
        _process = null;
        _isConnected = false;
        _currentProtocol = '';
        onConnectionChanged?.call(false);
      }));

      return true;
    } catch (e) {
      _statusDetail = 'Failed to start daemon: $e';
      onError?.call(_statusDetail);
      return false;
    }
  }

  Future<bool> _ensureWindowsDaemonRunning() async {
    if (_hasActiveTransport) return true;
    if (KryvnoxCoreFfi.instance.isElevated()) {
      return _startStdioDaemon();
    }

    // Preferred path (installed builds): talk to the KryvnoxDaemon
    // Windows service running as SYSTEM. No UAC prompt after install.
    if (await _tryConnectService()) return true;
    await _tryStartService();
    if (await _tryConnectService()) return true;

    // Portable/zip fallback: launch an elevated daemon process that
    // connects back over authenticated loopback IPC.
    return _launchElevatedDaemon();
  }

  String? _readServiceToken() {
    final programData =
        Platform.environment['ProgramData'] ?? r'C:\ProgramData';
    final candidates = <String>[
      '$programData\\Kryvnox\\ipc-token',
      '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}kryvnox.token',
    ];
    for (final path in candidates) {
      try {
        final f = File(path);
        if (f.existsSync()) {
          final t = f.readAsStringSync().trim();
          if (t.isNotEmpty) return t;
        }
      } catch (_) {}
    }
    return null;
  }

  /// Ask SCM to start the daemon service. Non-admin users may do this
  /// when the installer granted start rights (sc sdset). Best-effort.
  Future<void> _tryStartService() async {
    if (!Platform.isWindows) return;
    try {
      final r = await Process.run('sc.exe', ['start', 'KryvnoxDaemon']);
      logDebug(
          'sc start KryvnoxDaemon -> ${r.exitCode} ${r.stdout} ${r.stderr}');
    } catch (e) {
      logDebug('sc start KryvnoxDaemon failed: $e');
    }
  }

  /// Connect to the installed KryvnoxDaemon service over loopback IPC.
  Future<bool> _tryConnectService() async {
    if (!Platform.isWindows) return false;
    if (_ipcSocket != null && _ipcAuthenticated) return true;
    final token = _readServiceToken();
    if (token == null) {
      logDebug('service: no IPC token file found');
      return false;
    }
    Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        47832,
        timeout: const Duration(seconds: 2),
      );
    } catch (e) {
      logDebug('service: connect failed: $e');
      return false;
    }
    _ipcSocket = socket;
    _ipcAuthenticated = false;
    final completer = Completer<bool>();
    socket
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      (line) {
        if (line.isEmpty) return;
        try {
          final msg = jsonDecode(line) as Map<String, dynamic>;
          if (msg['type'] == 'auth_ok') {
            _ipcAuthenticated = true;
            if (!completer.isCompleted) completer.complete(true);
            return;
          }
          if (!_ipcAuthenticated) return;
          if (!_stdout.isClosed) _stdout.add(msg);
          _handleDaemonMessage(msg);
        } catch (_) {}
      },
      onDone: () {
        if (identical(_ipcSocket, socket)) {
          _ipcSocket = null;
          _ipcAuthenticated = false;
          _isConnected = false;
          _currentProtocol = '';
          onConnectionChanged?.call(false);
        }
        if (!completer.isCompleted) completer.complete(false);
      },
      onError: (_) {
        if (!completer.isCompleted) completer.complete(false);
      },
    );
    socket.writeln(jsonEncode({
      'type': 'auth',
      'payload': {'token': token},
    }));
    await socket.flush();
    final ok = await completer.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () => false,
    );
    if (!ok && identical(_ipcSocket, socket)) {
      _ipcSocket = null;
      _ipcAuthenticated = false;
      socket.destroy();
    }
    return ok;
  }

  bool _constantTimeEquals(String a, String b) {
    final ab = utf8.encode(a);
    final bb = utf8.encode(b);
    if (ab.length != bb.length) return false;
    var diff = 0;
    for (var i = 0; i < ab.length; i++) {
      diff |= ab[i] ^ bb[i];
    }
    return diff == 0;
  }

  Future<bool> _launchElevatedDaemon() async {
    final daemonPath = _resolveDaemonPath();
    if (daemonPath == null) {
      _statusDetail =
          'kryvnox_daemon.exe not found next to kryvnox_vpn.exe. Place both files in the same folder.';
      onError?.call(_statusDetail);
      return false;
    }

    final tokenBytes =
        List<int>.generate(32, (_) => Random.secure().nextInt(256));
    final token =
        tokenBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    _expectedToken = token;
    _ipcAuthenticated = false;

    final tokenFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}kryvnox_ipc_${token.substring(0, 16)}.tok',
    );
    Future<void> deleteTokenFile() async {
      try {
        if (await tokenFile.exists()) await tokenFile.delete();
      } catch (_) {}
    }

    await tokenFile.writeAsString(token, flush: true);

    final authCompleter = Completer<bool>();
    await _ipcServer?.close();
    _ipcServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = _ipcServer!.port;

    _ipcServer!.listen((socket) {
      if (_ipcSocket != null) {
        socket.destroy();
        return;
      }
      _ipcSocket = socket;
      socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
        (line) {
          if (line.isEmpty) return;
          try {
            final msg = jsonDecode(line) as Map<String, dynamic>;
            if (msg['type'] == 'auth' && !_ipcAuthenticated) {
              final payload = msg['payload'] as Map<String, dynamic>?;
              final got = payload?['token'] as String? ?? '';
              final expected = _expectedToken ?? '';
              if (expected.isNotEmpty && _constantTimeEquals(got, expected)) {
                _ipcAuthenticated = true;
                unawaited(deleteTokenFile());
                if (!authCompleter.isCompleted) authCompleter.complete(true);
              } else {
                socket.destroy();
                unawaited(deleteTokenFile());
                if (!authCompleter.isCompleted) authCompleter.complete(false);
              }
              return;
            }
            if (!_ipcAuthenticated) return;
            if (!_stdout.isClosed) _stdout.add(msg);
            _handleDaemonMessage(msg);
          } catch (_) {}
        },
        onDone: () {
          _ipcSocket = null;
          _ipcAuthenticated = false;
          _isConnected = false;
          _currentProtocol = '';
          onConnectionChanged?.call(false);
          if (!authCompleter.isCompleted) authCompleter.complete(false);
        },
        onError: (_) {
          _ipcSocket = null;
          _ipcAuthenticated = false;
          if (!authCompleter.isCompleted) authCompleter.complete(false);
        },
      );
    });

    final launched = KryvnoxCoreFfi.instance.launchElevated(
      daemonPath,
      '--connect-back 127.0.0.1:$port --token-file "${tokenFile.path}"',
    );
    if (!launched) {
      await deleteTokenFile();
      await _ipcServer?.close();
      _ipcServer = null;
      _statusDetail =
          'Administrator permission is required. Please allow the UAC prompt to start the VPN daemon.';
      onError?.call(_statusDetail);
      return false;
    }

    return authCompleter.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () async {
        await deleteTokenFile();
        _statusDetail = 'Timed out waiting for elevated Windows VPN daemon.';
        onError?.call(_statusDetail);
        return false;
      },
    );
  }

  void _handleDaemonLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    try {
      final msg = jsonDecode(trimmed) as Map<String, dynamic>;
      if (!_stdout.isClosed) {
        _stdout.add(msg);
      }
      _handleDaemonMessage(msg);
    } catch (_) {
      // Ignore non-JSON lines
    }
  }

  void _handleDaemonMessage(Map<String, dynamic> msg) {
    final type = msg['type'] as String?;
    final payload = msg['payload'] as Map<String, dynamic>?;

    switch (type) {
      case 'connect_response':
        final success = payload?['success'] as bool? ?? false;
        final error = payload?['error'] as String? ?? '';
        _isConnected = success;
        _statusDetail = error;
        if (success) {
          _currentProtocol = payload?['protocol'] as String? ?? 'singbox';
        } else {
          _currentProtocol = '';
        }
        onConnectionChanged?.call(success);
        if (!success && error.isNotEmpty) {
          logDebug('connect failed (full daemon error): $error');
          onError?.call(_shortConnectError(error));
        }
        if (_connectCompleter != null && !_connectCompleter!.isCompleted) {
          _connectCompleter!.complete(success);
        }
        break;

      case 'disconnect_response':
        _isConnected = false;
        _currentProtocol = '';
        _statusDetail = '';
        onConnectionChanged?.call(false);
        if (_disconnectCompleter != null &&
            !_disconnectCompleter!.isCompleted) {
          _disconnectCompleter!.complete();
        }
        break;

      case 'status_response':
        _isConnected = payload?['connected'] as bool? ?? false;
        _currentProtocol = payload?['protocol'] as String? ?? '';
        _statusDetail = payload?['uptime'] as String? ?? '';
        onStatusUpdate?.call(_statusDetail);
        break;

      case 'singbox_status_response':
        final running = payload?['running'] as bool? ?? false;
        if (_singboxStatusCompleter != null &&
            !_singboxStatusCompleter!.isCompleted) {
          _singboxStatusCompleter!.complete(running);
        }
        break;

      case 'rotate_response':
        final ok = payload?['success'] as bool? ?? false;
        final err = payload?['error'] as String? ?? '';
        if (!ok) {
          _statusDetail = err.isEmpty ? 'Gateway rotation failed' : err;
          if (_rotateCompleter != null && !_rotateCompleter!.isCompleted) {
            _rotateCompleter!.completeError(StateError(_statusDetail));
          }
        } else {
          _statusDetail =
              'Replacement tunnel loaded; remote peer reachability is unverified';
          onStatusUpdate?.call(_statusDetail);
          if (_rotateCompleter != null && !_rotateCompleter!.isCompleted) {
            _rotateCompleter!.complete();
          }
        }
        break;

      case 'traffic_stats_response':
        final ok = payload?['success'] as bool? ?? false;
        if (_trafficStatsCompleter != null &&
            !_trafficStatsCompleter!.isCompleted) {
          if (ok) {
            _trafficStatsCompleter!.complete({
              'rxBytes': (payload?['rxBytes'] as num?)?.toInt() ?? 0,
              'txBytes': (payload?['txBytes'] as num?)?.toInt() ?? 0,
            });
          } else {
            _trafficStatsCompleter!.completeError(
              StateError(payload?['error'] as String? ?? 'Stats unavailable'),
            );
          }
        }
        break;
    }
  }

  Future<void> _send(Map<String, dynamic> message) async {
    final encoded = jsonEncode(message);
    if (_ipcSocket != null && _ipcAuthenticated) {
      _ipcSocket!.writeln(encoded);
      await _ipcSocket!.flush();
      return;
    }
    if (_process == null || _stdin.isClosed) {
      throw StateError('Daemon not running');
    }
    _stdin.sink.add(encoded);
  }

  /// Connect to a tunnel engine (Android VpnService or Windows sing-box daemon).
  Future<bool> connect(String protocol, String configText) async {
    // Once the daemon has reported missing WireGuard support, refuse
    // native WireGuard connects (Manual mode) before any round-trip.
    // Pool WireGuard configs reach the bridge as sing-box JSON and are
    // filtered by Automatic mode instead; the daemon error mapping in
    // _shortConnectError sets the flag when that path fails.
    final requestedProtocol = protocol.toLowerCase().trim();
    if (_wireGuardUnsupported &&
        (requestedProtocol == 'wireguard' ||
            requestedProtocol == 'amneziawg')) {
      const message = 'WireGuard not supported in this build';
      _statusDetail = message;
      onError?.call(message);
      return false;
    }
    if (Platform.isAndroid) {
      var effectiveProtocol = protocol.toLowerCase().trim();
      var effectiveConfig = configText;
      if (effectiveProtocol != 'wireguard' && effectiveProtocol != 'singbox') {
        // Proxy protocols (trojan/vless/vmess/shadowsocks/...) have no
        // native Android engine of their own: encode them as a sing-box
        // single-hop JSON and run them through the libbox VpnService,
        // exactly like the desktop path below. Truly unsupported
        // protocols fail here with the real encode error.
        try {
          final builder = SingBoxConfigBuilder();
          final rules = AppSettings.instance.splitTunnel;
          builder.splitTunnelBypass = [
            for (final pkg in rules.bypass)
              if (pkg != 'dev.kryvnox.vpn') pkg,
          ];
          builder.splitTunnelOnly = rules.only;
          effectiveConfig = builder.encodeSingleHop(
            VpnConfig(
              id: 'single_$effectiveProtocol',
              name: 'Single Hop',
              protocol: effectiveProtocol,
              country: 'Unknown',
              rawConfig: configText,
              lastSeen: DateTime.now(),
            ),
          );
          effectiveProtocol = 'singbox';
        } catch (error) {
          final message =
              'Protocol "$protocol" is not supported on Android: $error';
          _statusDetail = message;
          onError?.call(message);
          return false;
        }
      }

      try {
        // Validate WireGuard config before connecting.
        if (effectiveProtocol == 'wireguard') {
          final lower = effectiveConfig.toLowerCase();
          if (!lower.contains('allowedips') ||
              (!lower.contains('0.0.0.0/0') && !lower.contains('::/0'))) {
            const message =
                'WireGuard config must include AllowedIPs = 0.0.0.0/0, ::/0 '
                'to route all traffic through the tunnel.';
            _statusDetail = message;
            onError?.call(message);
            return false;
          }
          effectiveConfig = await SingBoxConfigBuilder.resolveWireGuardEndpoint(
              effectiveConfig);
        }

        final prepared = await _channel.invokeMethod<bool>('prepare') ?? false;
        if (!prepared) {
          const message = 'VPN permission was not granted';
          _statusDetail = message;
          onError?.call(message);
          return false;
        }

        // Capture pre-connect IP for verification. Literal-IP first
        // (fast, DNS-free, retrying while a previous candidate's TUN
        // dies); the hostname multi-fallback path is only a last resort
        // — on a flaky link it burned 5s timeouts for ~30s and left the
        // baseline 'Offline', which also risks accepting a leaked real
        // IP as "verified" when no baseline is known.
        String preConnectIp = 'Unknown';
        for (int attempt = 0; attempt < 3; attempt++) {
          preConnectIp = await IpService.fetchEgressIpLiteral(
              timeout: const Duration(seconds: 3));
          if (preConnectIp != 'Offline' && preConnectIp != 'Unknown') {
            break;
          }
          await Future.delayed(const Duration(seconds: 1));
        }
        if (preConnectIp == 'Offline' || preConnectIp == 'Unknown') {
          try {
            final ipData =
                await IpService.fetchCurrentIP(allowWhenDisconnected: true);
            preConnectIp = ipData['ip'] ?? 'Unknown';
          } catch (_) {}
        }
        final capturedReal =
            preConnectIp != 'Offline' && preConnectIp != 'Unknown';
        if (capturedReal) _cachedBaselineIp = preConnectIp;
        String? baselineIp = capturedReal ? preConnectIp : _cachedBaselineIp;
        if (baselineIp != null && !capturedReal) {
          preConnectIp = baselineIp;
        }
        if (baselineIp == null) {
          final cached = StorageService.instance.getPreference('ip_cache_ip');
          if (cached.isNotEmpty && cached != 'Offline') {
            baselineIp = cached;
          }
        }
        _lastPreConnectIp = preConnectIp;
        _lastVerifiedEgressIp = 'Unknown';

        final started = await _channel.invokeMethod<bool>('start', {
              'config': effectiveConfig,
              'engine':
                  effectiveProtocol == 'singbox' ? 'singbox' : 'wireguard',
              'killSwitch': StorageService.instance
                  .getBoolPreference('kill_switch', defaultValue: false),
              'ipv6Block': StorageService.instance
                  .getBoolPreference('ipv6_block', defaultValue: true),
              'doh': StorageService.instance
                  .getBoolPreference('doh', defaultValue: true),
            }) ??
            false;
        if (!started) {
          final message = effectiveProtocol == 'singbox'
              ? 'Unable to start the sing-box tunnel (see logcat KryvnoxVpnService/KryvnoxLibbox)'
              : 'Unable to start the WireGuard tunnel';
          _statusDetail = message;
          onError?.call(message);
          return false;
        }

        // Verification: poll every 1s for the egress IP to change.
        // Working tunnels verify in ~1-3s; dead candidates (open TCP
        // port, dead proxy behind it — common in free pools) must fail
        // fast so the next candidate is tried quickly. Hard 12s
        // deadline per candidate.
        _statusDetail = 'Verifying tunnel…';
        bool verified = false;
        final verifyDeadline = DateTime.now().add(const Duration(seconds: 12));
        for (int attempt = 0; attempt < 11; attempt++) {
          await Future.delayed(const Duration(seconds: 1));
          if (DateTime.now().isAfter(verifyDeadline)) break;
          try {
            // DNS-free literal check only: through a just-started
            // tunnel, hostname endpoints hang on DNS and burned the
            // whole verification budget before ever being reached.
            final postIp = await IpService.fetchEgressIpLiteral();
            if (postIp != 'Offline' &&
                postIp != 'Unknown' &&
                (baselineIp == null || postIp != baselineIp)) {
              verified = true;
              _lastVerifiedEgressIp = postIp;
              break;
            }
          } catch (_) {}
        }

        if (!verified) {
          // Tear down TUN — tunnel did not route traffic.
          try {
            await _channel.invokeMethod<bool>('stop') ?? false;
          } catch (_) {}
          // Let the TUN fully die before the next candidate captures its
          // pre-connect IP / starts, or fetches race the dying tunnel.
          await Future.delayed(const Duration(milliseconds: 800));
          _isConnected = false;
          _currentProtocol = '';
          final message = effectiveProtocol == 'singbox'
              ? 'sing-box tunnel failed to route traffic (egress IP unchanged '
                  'after 12s; pre-connect IP: $preConnectIp). The server may '
                  'be unreachable or the config may be stale.'
              : 'Tunnel failed to route traffic (IP unchanged after 12s). '
                  'Check WireGuard config: AllowedIPs must include 0.0.0.0/0, '
                  'DNS must be set, and kill switch may be blocking.';
          _statusDetail = message;
          onError?.call(message);
          onConnectionChanged?.call(false);
          return false;
        }

        _isConnected = true;
        _currentProtocol = effectiveProtocol;
        _statusDetail = effectiveProtocol == 'singbox'
            ? 'sing-box tunnel started; egress IP verified through tunnel'
            : 'WireGuard tunnel started; IP verified through tunnel';
        onConnectionChanged?.call(true);
        return true;
      } on PlatformException catch (e) {
        _statusDetail = e.message ?? 'Unable to start VPN';
        onError?.call(_statusDetail);
        return false;
      }
    }

    // Desktop / Windows path
    if (Platform.isWindows) {
      final ready = await _ensureWindowsDaemonRunning();
      if (!ready) return false;
    } else if (!_hasActiveTransport) {
      final ok = await startDaemon();
      if (!ok) return false;
    }

    var effectiveProtocol = protocol.toLowerCase().trim();
    var effectiveConfig = configText;
    if (effectiveProtocol != 'singbox' && effectiveProtocol != 'wireguard') {
      effectiveConfig = SingBoxConfigBuilder().encodeSingleHop(
        VpnConfig(
          id: 'single_$effectiveProtocol',
          name: 'Single Hop',
          protocol: effectiveProtocol,
          country: 'Unknown',
          rawConfig: configText,
          lastSeen: DateTime.now(),
        ),
      );
      effectiveProtocol = 'singbox';
    }

    try {
      final completer = Completer<bool>();
      _connectCompleter = completer;

      await _send({
        'type': 'connect',
        'payload': {
          'protocol': effectiveProtocol,
          'config': effectiveConfig,
          'killSwitch': StorageService.instance
              .getBoolPreference('kill_switch', defaultValue: false),
          'ipv6Block': StorageService.instance
              .getBoolPreference('ipv6_block', defaultValue: true),
          'doh': StorageService.instance
              .getBoolPreference('doh', defaultValue: true),
          'bypass': _networkBypass,
        },
      });

      final ok = await completer.future.timeout(
        const Duration(seconds: 25),
        onTimeout: () {
          _statusDetail = 'Timed out waiting for Windows VPN tunnel';
          onError?.call(_statusDetail);
          return false;
        },
      );
      if (ok) {
        _currentProtocol = effectiveProtocol;
      }
      return ok;
    } catch (e) {
      _statusDetail = 'Connect error: $e';
      onError?.call(_statusDetail);
      return false;
    }
  }

  /// After starting sing-box, wait and check the real engine status.
  Future<bool> checkSingBoxStatus(
      {Duration wait = const Duration(seconds: 3)}) async {
    if (_currentProtocol != 'singbox') {
      return false;
    }
    await Future.delayed(wait);

    if (Platform.isAndroid) {
      try {
        final status =
            await _channel.invokeMethod<String>('singboxStatus') ?? '';
        final running = status.toLowerCase() == 'running';
        _statusDetail = running
            ? 'sing-box tunnel RUNNING; peer reachability unverified'
            : 'sing-box NOT running ($status)';
        if (!running) {
          _isConnected = false;
          _currentProtocol = '';
          onConnectionChanged?.call(false);
        }
        return running;
      } on PlatformException catch (e) {
        _statusDetail = 'Cannot verify sing-box status: ${e.message}';
        _isConnected = false;
        _currentProtocol = '';
        onConnectionChanged?.call(false);
        return false;
      }
    }

    if (!_hasActiveTransport) return false;
    try {
      final completer = Completer<bool>();
      _singboxStatusCompleter = completer;
      await _send({'type': 'singbox_status', 'payload': {}});
      final running = await completer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => false,
      );
      _statusDetail = running
          ? 'sing-box tunnel RUNNING; peer reachability unverified'
          : 'sing-box NOT running';
      if (!running) {
        _isConnected = false;
        _currentProtocol = '';
        onConnectionChanged?.call(false);
      }
      return running;
    } catch (e) {
      _statusDetail = 'Cannot verify sing-box status: $e';
      _isConnected = false;
      _currentProtocol = '';
      onConnectionChanged?.call(false);
      return false;
    }
  }

  Future<void> rotateGateway(String configText) async {
    if (!_isConnected || _currentProtocol != 'singbox') {
      throw StateError('Connect a sing-box gateway before rotating it');
    }

    if (Platform.isAndroid) {
      try {
        final rotated = await _channel
                .invokeMethod<bool>('rotateGateway', {'config': configText}) ??
            false;
        if (!rotated) {
          throw PlatformException(
            code: 'VPN_ROTATE_FAILED',
            message: 'Android did not confirm the replacement gateway',
          );
        }
        _statusDetail =
            'Replacement tunnel loaded; remote peer reachability is unverified';
        onStatusUpdate?.call(_statusDetail);
      } on PlatformException catch (e) {
        _statusDetail = e.message ?? 'Unable to rotate the gateway';
        onError?.call(_statusDetail);
        rethrow;
      }
      return;
    }

    final completer = Completer<void>();
    _rotateCompleter = completer;
    await _send({
      'type': 'rotate',
      'payload': {'config': configText},
    });
    return completer.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => throw TimeoutException('Gateway rotation timed out'),
    );
  }

  Future<void> disconnect() async {
    if (Platform.isAndroid) {
      try {
        final stopped = await _channel.invokeMethod<bool>('stop') ?? false;
        if (!stopped) {
          throw PlatformException(
            code: 'VPN_STOP_FAILED',
            message: 'Android did not confirm that the VPN stopped',
          );
        }
        _isConnected = false;
        _currentProtocol = '';
        _statusDetail = '';
        onConnectionChanged?.call(false);
      } on PlatformException catch (e) {
        _statusDetail = e.message ?? 'Unable to stop VPN';
        onError?.call(_statusDetail);
        rethrow;
      }
      return;
    }

    if (!_hasActiveTransport) {
      _isConnected = false;
      _currentProtocol = '';
      onConnectionChanged?.call(false);
      return;
    }

    try {
      final completer = Completer<void>();
      _disconnectCompleter = completer;
      await _send({'type': 'disconnect', 'payload': {}});
      await completer.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () {},
      );
    } catch (e) {
      _statusDetail = 'Disconnect error: $e';
    }
    _isConnected = false;
    _currentProtocol = '';
    onConnectionChanged?.call(false);
  }

  /// Bypass or restore the VPN tunnel for HTTP fetches.
  Future<void> setNetworkBypass(bool bypass) async {
    _networkBypass = bypass;
    if (Platform.isAndroid) {
      try {
        await _channel
            .invokeMethod<void>('setNetworkBypass', {'bypass': bypass});
      } on PlatformException catch (e) {
        _statusDetail = 'Network bypass failed: ${e.message}';
      }
      return;
    }
    if (_hasActiveTransport) {
      try {
        await _send({
          'type': 'set_network_bypass',
          'payload': {'bypass': bypass},
        });
      } catch (_) {}
    }
  }

  /// Enable or disable kill switch (Android VpnService lockdown or Windows WFP).
  Future<void> setKillSwitch(bool enabled) async {
    await StorageService.instance
        .setPreference('kill_switch', enabled.toString());
    if (Platform.isAndroid) {
      try {
        await _channel
            .invokeMethod<void>('setKillSwitch', {'enabled': enabled});
      } on PlatformException catch (e) {
        _statusDetail = 'Kill switch failed: ${e.message}';
      }
      return;
    }
    if (Platform.isWindows) {
      // Windows kill switch via Rust WFP FFI — direct native call, no IPC roundtrip.
      final blockV6 = StorageService.instance
          .getBoolPreference('ipv6_block', defaultValue: true);
      try {
        final ok = KryvnoxCoreFfi.instance.winKillSwitchEnable(
          _tunAlias,
          '',
          blockV6,
        );
        if (!ok && enabled) {
          _statusDetail = 'Kill switch enable failed (requires Administrator)';
          onError?.call(_statusDetail);
        }
      } catch (e) {
        _statusDetail = 'Kill switch error: $e';
        onError?.call(_statusDetail);
      }
      return;
    }
    if (_hasActiveTransport) {
      try {
        await _send({
          'type': 'set_kill_switch',
          'payload': {
            'enabled': enabled,
            'ipv6Block': StorageService.instance
                .getBoolPreference('ipv6_block', defaultValue: true),
          },
        });
      } catch (_) {}
    }
  }

  Future<void> clearMemoryCache() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('clearMemoryCache');
    } on PlatformException catch (e) {
      _statusDetail = 'Memory clean failed: ${e.message}';
    }
  }

  /// Clear all app data (configs, gateways, preferences, pool data).
  Future<void> clearAppData() async {
    await StorageService.instance.wipeAll();
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('clearAppData');
    } on PlatformException catch (e) {
      _statusDetail = 'Clear data failed: ${e.message}';
    }
  }

  Future<void> pollStatus() async {
    if (Platform.isAndroid || !_hasActiveTransport) return;
    try {
      await _send({'type': 'status', 'payload': {}});
    } catch (_) {}
  }

  Future<void> rotate() async {
    if (Platform.isAndroid || !_hasActiveTransport) return;
    try {
      await _send({'type': 'rotate', 'payload': {}});
      _isConnected = false;
      _currentProtocol = '';
      onConnectionChanged?.call(false);
    } catch (e) {
      _statusDetail = 'Rotate error: $e';
    }
  }

  Future<void> stop() async {
    try {
      await disconnect();
    } catch (_) {}
    if (_hasActiveTransport) {
      try {
        await _send({'type': 'shutdown', 'payload': {}});
        await Future.delayed(const Duration(milliseconds: 250));
      } catch (_) {}
    }
    try {
      _ipcSocket?.destroy();
    } catch (_) {}
    _ipcSocket = null;
    try {
      await _ipcServer?.close();
    } catch (_) {}
    _ipcServer = null;
    try {
      _process?.kill(ProcessSignal.sigterm);
    } catch (_) {}
    _process = null;
    try {
      if (!_stdin.isClosed) {
        await _stdin.close();
      }
    } catch (_) {}
    try {
      if (!_stdout.isClosed) {
        await _stdout.close();
      }
    } catch (_) {}
  }

// ---- Feature additions: split tunnel, app list, boot bundle ----

  /// Applies per-app routing rules to the live Android tunnel.
  Future<void> setSplitTunnel({
    List<String> bypass = const [],
    List<String> only = const [],
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setSplitTunnel', {
        'bypass': bypass,
        'only': only,
      });
    } on PlatformException catch (e) {
      _statusDetail = 'Split tunnel failed: ${e.message}';
    }
  }

  /// Launchable user apps for the split-tunnel picker.
  /// Returns maps with keys 'package' and 'label'.
  Future<List<Map<String, String>>> getInstalledApps() async {
    if (!Platform.isAndroid) return const [];
    final raw = await _channel.invokeListMethod<Map>('getInstalledApps');
    return (raw ?? const [])
        .map((item) => {
              'package': item['package']?.toString() ?? '',
              'label': item['label']?.toString() ?? '',
            })
        .toList();
  }

  /// Persists the auto-connect bundle so BootReceiver can restore the tunnel
  /// without launching Flutter. [bundleJson] holds config/engine/flags.
  Future<void> saveBootBundle({
    required bool enabled,
    required String bundleJson,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('saveBootBundle', {
        'enabled': enabled,
        'bundle': bundleJson,
      });
    } on PlatformException catch (e) {
      _statusDetail = 'Boot bundle failed: ${e.message}';
    }
  }
}
