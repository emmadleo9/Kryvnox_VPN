// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'native/vpn_daemon_bridge.dart';
import 'services/storage_service.dart';
import 'services/ip_service.dart';

const kBrandCyan = Color(0xFF00E5FF);
const kBrandPink = Color(0xFFFF2D95);
const kDark = Color(0xFF0A0E14);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await StorageService.instance.init();
  } catch (_) {}
  runApp(const KryvnoxApp());
}

class KryvnoxApp extends StatelessWidget {
  const KryvnoxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'KRYVNOX VPN',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: kDark,
        colorScheme: const ColorScheme.dark(
          primary: kBrandCyan,
          secondary: kBrandPink,
          surface: kDark,
        ),
      ),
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
  String _stateText = 'Disconnected';
  bool _connected = false;
  bool _busy = false;
  String _statusDetail = '';
  String _ip = 'Checking...';
  String _country = '-';
  String _city = '-';
  final TextEditingController _wgController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _daemon.onConnectionChanged = (connected) {
      if (!mounted) return;
      setState(() {
        _connected = connected;
        _stateText = connected ? 'Connected' : 'Disconnected';
        _busy = false;
      });
    };
    _daemon.onStatusUpdate = (status) {
      if (!mounted) return;
      setState(() => _statusDetail = status);
    };
    _daemon.onError = (error) {
      if (!mounted) return;
      setState(() {
        _statusDetail = error;
        _busy = false;
      });
    };

    try {
      await _daemon.startDaemon();
    } catch (e) {
      if (mounted) {
        setState(() => _statusDetail = 'Daemon failed: $e');
      }
    }
    await _refreshIp();
  }

  Future<void> _refreshIp() async {
    try {
      final data = await IpService.getCurrentIp();
      if (!mounted) return;
      setState(() {
        _ip = data['ip'] ?? 'Offline';
        _country = data['country'] ?? '-';
        _city = data['city'] ?? '-';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _ip = 'Offline';
        _country = '-';
        _city = '-';
      });
    }
  }

  Future<void> _connect() async {
    try {
      if (_wgController.text.trim().isEmpty) {
        _showPasteSheet();
        return;
      }

      setState(() {
        _busy = true;
        _statusDetail = 'Connecting (Hop 1 · WireGuard)...';
      });

      final success = await _daemon.connect('wireguard', _wgController.text.trim());
      if (success && mounted) {
        await Future.delayed(const Duration(seconds: 2));
        await _refreshIp();
      }
    } catch (e) {
      if (mounted) setState(() => _statusDetail = 'Connect failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    try {
      setState(() => _busy = true);
      await _daemon.disconnect();
      await _refreshIp();
    } catch (e) {
      if (mounted) setState(() => _statusDetail = 'Disconnect failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showPasteSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: kDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => Padding(
        padding: EdgeInsets.only(
          left: 20, right: 20, top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Paste WireGuard Config',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: kBrandCyan)),
            const SizedBox(height: 8),
            const Text('Paste the full [Interface] + [Peer] config from your WireGuard provider.',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
            const SizedBox(height: 12),
            TextField(
              controller: _wgController,
              maxLines: 12,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: InputDecoration(
                hintText: '[Interface]\nPrivateKey = ...\nAddress = ...\nDNS = ...\n\n[Peer]\nPublicKey = ...\nEndpoint = ...\nAllowedIPs = 0.0.0.0/0',
                hintStyle: const TextStyle(color: Colors.white24, fontSize: 11),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.04),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: kBrandCyan),
                onPressed: () {
                  Navigator.pop(context);
                },
                child: const Text('Save Config', style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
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
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              const Spacer(),
              Container(
                width: 110, height: 110,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: kBrandCyan, width: 2),
                  boxShadow: [BoxShadow(color: kBrandCyan.withValues(alpha: 0.4), blurRadius: 30)],
                ),
                alignment: Alignment.center,
                child: const Text('K',
                    style: TextStyle(fontSize: 56, fontWeight: FontWeight.w900,
                        color: kBrandPink,
                        shadows: [Shadow(color: kBrandPink, blurRadius: 25)])),
              ),
              const SizedBox(height: 12),
              const Text('KRYVNOX VPN',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: 3)),
              const Text('Free. Private. We Never Watch You.',
                  style: TextStyle(fontSize: 12, color: Colors.white38)),
              const Spacer(),
              Text(_stateText,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold,
                      color: _connected ? kBrandCyan : Colors.white54)),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('IP', style: TextStyle(fontSize: 11, color: Colors.white38)),
                        Text(_ip, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white, fontFamily: 'monospace')),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Country', style: TextStyle(fontSize: 11, color: Colors.white38)),
                        Text('$_country · $_city', style: const TextStyle(fontSize: 14, color: Colors.white70)),
                      ],
                    ),
                  ],
                ),
              ),
              if (_statusDetail.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(_statusDetail, textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 12, color: Colors.white38)),
              ],
              const SizedBox(height: 24),
              GestureDetector(
                onTap: _busy ? null : (_connected ? _disconnect : _connect),
                child: Container(
                  width: 190, height: 190,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: _connected
                        ? const LinearGradient(colors: [kBrandPink, kBrandCyan])
                        : const LinearGradient(colors: [Color(0xFF16202B), Color(0xFF16202B)]),
                    border: Border.all(color: _connected ? Colors.transparent : kBrandCyan, width: 3),
                    boxShadow: [BoxShadow(
                        color: (_connected ? kBrandPink : kBrandCyan).withValues(alpha: 0.35), blurRadius: 40)],
                  ),
                  alignment: Alignment.center,
                  child: _busy
                      ? const CircularProgressIndicator(color: kBrandCyan)
                      : Text(_connected ? 'DISCONNECT' : 'CONNECT',
                          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900,
                              color: _connected ? Colors.white : kBrandCyan)),
                ),
              ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                onPressed: _busy ? null : _showPasteSheet,
                icon: const Icon(Icons.edit_note, color: kBrandCyan),
                label: const Text('Paste WireGuard Config (Day 1)',
                    style: TextStyle(color: Colors.white70)),
              ),
              const Spacer(),
              const Text('Mode: Manual WireGuard · Hop 1 only · Daemon: Go sing-box',
                  style: TextStyle(fontSize: 11, color: Colors.white24)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _daemon.stop();
    _wgController.dispose();
    super.dispose();
  }
}
