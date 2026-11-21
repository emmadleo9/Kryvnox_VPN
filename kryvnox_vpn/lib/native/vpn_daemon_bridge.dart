import 'dart:convert';
import 'dart:io';

/// Bridge between Flutter UI and the local Go daemon (sing-box engine).
/// Communicates via stdin/stdout JSON messages over a spawned process.
class VpnDaemonBridge {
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

  /// Start the Go daemon process.
  Future<bool> startDaemon() async {
    try {
      // Path to compiled Go daemon binary
      String daemonPath;
      if (Platform.isAndroid) {
        daemonPath = 'assets/daemon/kryvnox_daemon'; // bundled in APK
      } else {
        daemonPath = './kryvnox_daemon';
      }

      _process = await Process.start(daemonPath, [],
          workingDirectory: Directory.current.path,
          mode: ProcessStartMode.normal);

      // Read stdout line by line
      _process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (line.isEmpty) return;
        try {
          final msg = jsonDecode(line) as Map<String, dynamic>;
          _stdout.add(msg);
          _handleDaemonMessage(msg);
        } catch (e) {
          // Ignore non-JSON lines (logs go to stderr)
        }
      });

      // Read stderr for logging
      _process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        if (line.isNotEmpty) {
          print('Daemon: $line');
        }
      });

      _process.exitCode.then((code) {
        print('Daemon exited with code: $code');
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
        // Rotation complete
        break;
    }
  }

  /// Send a message to the daemon.
  Future<void> _send(Map<String, dynamic> message) async {
    if (_process == null || !_process.stdout.hasListener) {
      throw StateError('Daemon not running');
    }
    _stdin.sink.add(jsonEncode(message));
  }

  /// Connect with a WireGuard config (Day 1).
  Future<bool> connect(String protocol, String configText) async {
    try {
      await _send({
        'type': 'connect',
        'payload': {
          'protocol': protocol,
          'config': configText,
        },
      });
      // Wait briefly for response
      await Future.delayed(const Duration(seconds: 3));
      return _isConnected;
    } catch (e) {
      _statusDetail = 'Connect error: $e';
      onError?.call(_statusDetail);
      return false;
    }
  }

  /// Disconnect the VPN.
  Future<void> disconnect() async {
    try {
      await _send({'type': 'disconnect', 'payload': {}});
    } catch (e) {
      _statusDetail = 'Disconnect error: $e';
    }
    _isConnected = false;
    _currentProtocol = '';
    onConnectionChanged?.call(false);
  }

  /// Get current status from daemon.
  Future<void> pollStatus() async {
    try {
      await _send({'type': 'status', 'payload': {}});
    } catch (e) {
      // Ignore
    }
  }

  /// Rotate to a new gateway (7-min rotation).
  Future<void> rotate() async {
    try {
      await _send({'type': 'rotate', 'payload': {}});
      _isConnected = false;
      _currentProtocol = '';
      onConnectionChanged?.call(false);
    } catch (e) {
      _statusDetail = 'Rotate error: $e';
    }
  }

  /// Stop the daemon process.
  Future<void> stop() async {
    await disconnect();
    _process?.kill(ProcessSignal.sigterm);
    _process = null;
    _stdin.close();
    _stdout.close();
  }
}
