import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../services/storage_service.dart';

/// Bridge to Android's WireGuard service and the desktop Go daemon.
class VpnDaemonBridge {
  static const MethodChannel _channel = MethodChannel('dev.kryvnox.vpn/vpn');
  Process? _process;
  final StreamController<String> _stdin = StreamController<String>.broadcast();
  final StreamController<Map<String, dynamic>> _stdout =
      StreamController<Map<String, dynamic>>.broadcast();

  bool _isConnected = false;
  String _currentProtocol = '';
  String _statusDetail = '';

  // Callbacks
  Function(bool connected)? onConnectionChanged;
  Function(String status)? onStatusUpdate;
  Function(String error)? onError;

  bool get isConnected => _isConnected;
  String get currentProtocol => _currentProtocol;
  String get statusDetail => _statusDetail;

  Future<Map<String, int>> getTrafficStats() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError(
          'Tunnel traffic statistics are only available on Android');
    }
    final stats = await _channel.invokeMapMethod<String, int>('trafficStats');
    if (stats == null ||
        !stats.containsKey('rxBytes') ||
        !stats.containsKey('txBytes')) {
      throw StateError('Android returned incomplete tunnel statistics');
    }
    return stats;
  }

  /// Start the Go daemon process.
  Future<bool> startDaemon() async {
    if (Platform.isAndroid) {
      return true;
    }

    try {
      const daemonPath = './kryvnox_daemon';

      _process = await Process.start(
        daemonPath,
        [],
        workingDirectory: Directory.current.path,
        mode: ProcessStartMode.normal,
      );

      _stdin.stream.listen((line) {
        _process?.stdin.writeln(line);
      });

      _process!.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (line.isEmpty) return;
        if (line.length > _maxMessageLength) {
          debugPrint('Daemon: dropped oversized line (${line.length} bytes)');
          return;
        }
        try {
          final msg = jsonDecode(line) as Map<String, dynamic>;
          if (!_stdout.isClosed) {
            _stdout.add(msg);
          }
          _handleDaemonMessage(msg);
        } catch (e) {
          // Ignore non-JSON lines
        }
      });

      _process!.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (line.isNotEmpty) {
          debugPrint('Daemon: $line');
        }
      });

      _process!.exitCode.then((code) {
        debugPrint('Daemon exited with code: $code');
        _isConnected = false;
        _currentProtocol = '';
        onConnectionChanged?.call(false);
      });

      return true;
    } catch (e) {
      _statusDetail = 'Failed to start daemon: $e';
      onError?.call(_statusDetail);
      return false;
    }
  }

  void _handleDaemonMessage(Map<String, dynamic> msg) {
    final type = msg['type'] as String?;
    final payload = msg['payload'] as Map<String, dynamic>?;
    if (!_validateMessage(type, payload)) {
      debugPrint('Daemon: rejected malformed message: $msg');
      return;
    }

    switch (type) {
      case 'connect_response':
        final success = payload?['success'] as bool? ?? false;
        final error = payload?['error'] as String? ?? '';
        _isConnected = success;
        _statusDetail = error;
        if (success) {
          _currentProtocol = payload?['protocol'] as String? ?? 'wireguard';
        } else {
          _currentProtocol = '';
        }
        onConnectionChanged?.call(success);
        if (!success) {
          onError?.call(error);
        }
        break;

      case 'disconnect_response':
        _isConnected = false;
        _currentProtocol = '';
        _statusDetail = '';
        onConnectionChanged?.call(false);
        break;

      case 'status_response':
        _isConnected = payload?['connected'] as bool? ?? false;
        _currentProtocol = payload?['protocol'] as String? ?? '';
        _statusDetail = payload?['uptime'] as String? ?? '';
        onStatusUpdate?.call(_statusDetail);
        break;

      case 'rotate_response':
        break;
    }
  }

  /// Maximum accepted daemon message size — a safety cap against a runaway
  /// or compromised daemon flooding the JSON decoder.
  static const int _maxMessageLength = 64 * 1024;

  /// Strict schema for daemon messages. Only whitelisted message types with
  /// correctly-typed, size-limited fields reach the state handlers; anything
  /// else is dropped at the boundary instead of flowing into app state.
  bool _validateMessage(String? type, Map<String, dynamic>? payload) {
    if (type == null || payload == null) return false;
    const allowedTypes = {
      'connect_response',
      'disconnect_response',
      'status_response',
      'rotate_response',
    };
    if (!allowedTypes.contains(type)) return false;
    if (payload.length > 16) return false;

    bool hasString(String key) {
      final v = payload[key];
      return v == null || (v is String && v.length <= 4096);
    }

    switch (type) {
      case 'connect_response':
        return payload['success'] is bool && hasString('error') &&
            hasString('protocol');
      case 'disconnect_response':
        return payload.isEmpty;
      case 'status_response':
        return payload['connected'] is bool && hasString('protocol') &&
            hasString('uptime');
      case 'rotate_response':
        return true;
    }
    return false;
  }

  Future<void> _send(Map<String, dynamic> message) async {
    if (_process == null || _stdin.isClosed) {
      throw StateError('Daemon not running');
    }
    _stdin.sink.add(jsonEncode(message));
  }

  /// Connect to a tunnel engine on Android.
  /// Returns true if the tunnel started. The caller must verify sing-box
  /// status separately after a short delay (see [checkSingBoxStatus]).
  Future<bool> connect(String protocol, String configText) async {
    if (Platform.isAndroid) {
      if (protocol != 'wireguard' && protocol != 'singbox') {
        const message =
            'Android supports manual WireGuard or a compiled sing-box gateway';
        _statusDetail = message;
        onError?.call(message);
        return false;
      }

      try {
        final prepared = await _channel.invokeMethod<bool>('prepare') ?? false;
        if (!prepared) {
          const message = 'VPN permission was not granted';
          _statusDetail = message;
          onError?.call(message);
          return false;
        }

        final started = await _channel.invokeMethod<bool>('start', {
              'config': configText,
              'engine': protocol == 'singbox' ? 'singbox' : 'wireguard',
              'killSwitch': StorageService.instance
                  .getBoolPreference('kill_switch', defaultValue: true),
              'ipv6Block': StorageService.instance
                  .getBoolPreference('ipv6_block', defaultValue: true),
              'doh': StorageService.instance
                  .getBoolPreference('doh', defaultValue: true),
            }) ??
            false;
        if (!started) {
          const message = 'Unable to start the WireGuard tunnel';
          _statusDetail = message;
          onError?.call(message);
          return false;
        }

        _isConnected = true;
        _currentProtocol = protocol;
        _statusDetail = protocol == 'singbox'
            ? 'sing-box tunnel started; verifying peer reachability…'
            : 'WireGuard tunnel started; peer reachability is not confirmed';
        onConnectionChanged?.call(true);
        return true;
      } on PlatformException catch (e) {
        _statusDetail = e.message ?? 'Unable to start VPN';
        onError?.call(_statusDetail);
        return false;
      }
    }

    try {
      await _send({
        'type': 'connect',
        'payload': {
          'protocol': protocol,
          'config': configText,
        },
      });
      await Future.delayed(const Duration(seconds: 3));
      return _isConnected;
    } catch (e) {
      _statusDetail = 'Connect error: $e';
      onError?.call(_statusDetail);
      return false;
    }
  }

  /// After starting sing-box, wait and check the real engine status.
  /// Returns true only if sing-box reports RUNNING.
  Future<bool> checkSingBoxStatus({Duration wait = const Duration(seconds: 3)}) async {
    if (!Platform.isAndroid || _currentProtocol != 'singbox') {
      return false;
    }
    await Future.delayed(wait);
    try {
      final status = await _channel.invokeMethod<String>('singboxStatus') ?? '';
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

  Future<void> rotateGateway(String configText) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Gateway rotation is only available on Android');
    }
    if (!_isConnected || _currentProtocol != 'singbox') {
      throw StateError('Connect a sing-box gateway before rotating it');
    }
    try {
      final rotated =
          await _channel.invokeMethod<bool>('rotateGateway', {'config': configText}) ??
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

    try {
      await _send({'type': 'disconnect', 'payload': {}});
    } catch (e) {
      _statusDetail = 'Disconnect error: $e';
    }
    _isConnected = false;
    _currentProtocol = '';
    onConnectionChanged?.call(false);
  }

  /// Bypass or restore the VPN tunnel for HTTP fetches.
  /// When [bypass] is true, traffic goes outside the tunnel (default network).
  Future<void> setNetworkBypass(bool bypass) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setNetworkBypass', {'bypass': bypass});
    } on PlatformException catch (e) {
      _statusDetail = 'Network bypass failed: ${e.message}';
    }
  }

  /// Enable or disable Android VpnService lockdown (kill switch).
  Future<void> setKillSwitch(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setKillSwitch', {'enabled': enabled});
    } on PlatformException catch (e) {
      _statusDetail = 'Kill switch failed: ${e.message}';
    }
  }

  /// Clear app memory cache via System.gc().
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
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('clearAppData');
    } on PlatformException catch (e) {
      _statusDetail = 'Clear data failed: ${e.message}';
    }
  }

  Future<void> pollStatus() async {
    if (Platform.isAndroid) return;
    try {
      await _send({'type': 'status', 'payload': {}});
    } catch (e) {
      // Ignore
    }
  }

  Future<void> rotate() async {
    if (Platform.isAndroid) return;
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
}
