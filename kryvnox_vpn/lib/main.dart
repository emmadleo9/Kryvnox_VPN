// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';
import 'native/vpn_daemon_bridge.dart';
import 'models/gateway.dart';
import 'models/vpn_config.dart';
import 'services/free_pool_manager.dart';
import 'services/gateway_planner.dart';
import 'services/singbox_config_builder.dart';
import 'services/storage_service.dart';
import 'services/ip_service.dart';
import 'widgets/traffic_stats_sheet.dart';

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
  String _poolStatus = '';
  String _preset = 'BROWSE';
  bool _killSwitch = true;
  bool _doh = true;
  bool _ipv6Block = true;
  bool _rotationPaused = false;
  Timer? _rotationTimer;
  Timer? _ipTimer;
  StreamSubscription? _poolSub;
  bool _rotationInProgress = false;
  final TextEditingController _wgController = TextEditingController();
  final FreePoolManager _pool = FreePoolManager.instance;
  final GatewayPlanner _gatewayPlanner = GatewayPlanner();
  final SingBoxConfigBuilder _singBoxConfigBuilder = SingBoxConfigBuilder();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _preset =
        StorageService.instance.getPreference('preset', defaultValue: 'BROWSE');
    _killSwitch = StorageService.instance
        .getBoolPreference('kill_switch', defaultValue: true);
    _doh = StorageService.instance.getBoolPreference('doh', defaultValue: true);
    _ipv6Block = StorageService.instance
        .getBoolPreference('ipv6_block', defaultValue: true);
    _rotationPaused =
        StorageService.instance.getBoolPreference('rotation_paused');

    final savedConfig = StorageService.instance.getConfig('manual_wireguard');
    if (savedConfig != null && mounted) {
      setState(() => _wgController.text = savedConfig.rawConfig);
    }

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
    _poolSub = _pool.progress.listen((msg) {
      if (!mounted) return;
      setState(() => _poolStatus = msg);
    });

    try {
      await _daemon.startDaemon();
    } catch (e) {
      if (mounted) {
        setState(() => _statusDetail = 'Daemon failed: $e');
      }
    }
    await _refreshIp();
    _ipTimer = Timer.periodic(const Duration(seconds: 30), (_) => _refreshIp());
    _rotationTimer =
        Timer.periodic(const Duration(minutes: 7), (_) => _hotRotate());
  }

  Future<void> _hotRotate() async {
    if (!_connected || _rotationPaused) return;
    if (_daemon.currentProtocol != 'singbox') {
      setState(() {
        _statusDetail =
            'Automatic rotation is available for sing-box gateways, not manual WireGuard.';
      });
      return;
    }
    if (_rotationInProgress) {
      setState(() => _statusDetail = 'A gateway rotation is already in progress.');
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
      final egress = await IpService.getCurrentIp();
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

  MapEntry<Gateway, String> _createGatewayConfig({bool excludeActive = false}) {
    final storedConfigs = StorageService.instance.getAllConfigs();
    final activeGateway = StorageService.instance.getActiveGateway();
    final excludedIds = excludeActive
        ? activeGateway?.hops.map((hop) => hop.configId).toSet() ?? <String>{}
        : <String>{};
    final candidates =
        storedConfigs.where((config) => !excludedIds.contains(config.id)).toList();
    final gateway = _gatewayPlanner.plan(
      candidates,
      now: DateTime.now(),
    );
    final configsById = {for (final config in candidates) config.id: config};
    final hops = gateway.hops.map((hop) {
      final config = configsById[hop.configId];
      if (config == null) {
        throw StateError('Selected gateway config ${hop.configId} disappeared.');
      }
      return config;
    }).toList();
    return MapEntry(gateway, _singBoxConfigBuilder.encodeGateway(hops));
  }

  Future<_ValidatedGateway> _createValidatedGatewayConfig() async {
    final currentGateway = StorageService.instance.getActiveGateway();
    if (currentGateway == null) {
      throw StateError('No saved active gateway is available for rollback.');
    }
    final configs = StorageService.instance.getAllConfigs();
    final configsById = {for (final config in configs) config.id: config};
    final previousHops = currentGateway.hops.map((hop) {
      final config = configsById[hop.configId];
      if (config == null) {
        throw StateError('Active gateway config ${hop.configId} is unavailable.');
      }
      return config;
    }).toList();
    final previousConfig =
        _singBoxConfigBuilder.encodeGateway(previousHops);
    final replacement = _createGatewayConfig(excludeActive: true);
    return _ValidatedGateway(
      key: replacement.key,
      value: replacement.value,
      previousConfig: previousConfig,
    );
  }

  Future<void> _connectGateway() async {
    if (_busy || _connected) return;
    setState(() {
      _busy = true;
      _statusDetail = 'Preparing a supported 3-hop gateway…';
    });
    try {
      final candidate = _createGatewayConfig();
      final connected = await _daemon.connect('singbox', candidate.value);
      if (!connected) {
        throw StateError('Android did not confirm the sing-box tunnel start.');
      }
      candidate.key.isActive = true;
      await StorageService.instance.saveGateway(candidate.key);
      if (!mounted) return;
      setState(() {
        _statusDetail =
            '3-hop tunnel started; peer reachability and server trust are unverified.';
      });
      await _refreshIp();
    } catch (error) {
      if (!mounted) return;
      setState(() => _statusDetail = 'Unable to start a 3-hop gateway: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleRotation() async {
    final paused = !_rotationPaused;
    setState(() => _rotationPaused = paused);
    await StorageService.instance
        .setPreference('rotation_paused', paused.toString());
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

      final success =
          await _daemon.connect('wireguard', _wgController.text.trim());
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

  Future<void> _fetchFreePool() async {
    setState(() => _poolStatus = 'Refreshing Free Pool…');
    try {
      final stats = await _pool.refresh();
      if (!mounted) return;
      setState(() => _poolStatus = stats.toString());
    } catch (e) {
      if (!mounted) return;
      setState(() => _poolStatus = 'Free Pool refresh failed: $e');
    }
  }

  Future<void> _showConfigPicker() async {
    final configs = _pool.bestConfigs(limit: 50);
    if (configs.isEmpty) {
      await _fetchFreePool();
      return;
    }
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: kDark,
      builder: (_) => SafeArea(
        child: ListView.builder(
          itemCount: configs.length,
          itemBuilder: (_, i) {
            final c = configs[i];
            return ListTile(
              leading: Icon(_protoIcon(c.protocol), color: kBrandCyan),
              title: Text(c.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, color: Colors.white)),
              subtitle: Text(
                  '${c.protocol} · ${c.country} · ping ${c.pingMs == 9999 ? '?' : c.pingMs}ms · score ${c.reputationScore}',
                  style: const TextStyle(fontSize: 11, color: Colors.white38)),
              onTap: () {
                Navigator.pop(context);
                _usePoolConfig(c);
              },
            );
          },
        ),
      ),
    );
  }

  void _usePoolConfig(VpnConfig c) {
    if (c.protocol.toLowerCase() != 'wireguard') {
      setState(() {
        _statusDetail =
            'Choose a 3-hop gateway to use public ${c.protocol} configs.';
      });
      return;
    }
    setState(() => _statusDetail = 'Using ${c.name} (${c.protocol})');
    _daemon.connect(c.protocol, c.rawConfig).then((ok) async {
      if (ok) {
        await Future.delayed(const Duration(seconds: 2));
        await _refreshIp();
      }
    });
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
                  title: const Text('Kill switch (not enforced)',
                      style: TextStyle(color: Colors.white)),
                  subtitle: const Text(
                      'Enable Always-on VPN and lockdown in Android system settings',
                      style: TextStyle(color: Colors.white38)),
                  value: _killSwitch,
                  onChanged: (value) async {
                    setSheetState(() => _killSwitch = value);
                    setState(() => _killSwitch = value);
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
                  title: const Text('Block IPv6 (not enforced)',
                      style: TextStyle(color: Colors.white)),
                  subtitle: const Text(
                      'The current Android service does not block IPv6',
                      style: TextStyle(color: Colors.white38)),
                  value: _ipv6Block,
                  onChanged: (value) async {
                    setSheetState(() => _ipv6Block = value);
                    setState(() => _ipv6Block = value);
                    await StorageService.instance
                        .setPreference('ipv6_block', value.toString());
                  },
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _runLeakTest,
                  icon: const Icon(Icons.science),
                  label: const Text('Run IP and DNS leak test'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _runLeakTest() async {
    setState(() => _statusDetail = 'Running leak test…');
    final ip = await IpService.getCurrentIp();
    final dns = await IpService.getDnsLeak();
    if (!mounted) return;
    setState(() {
      _ip = ip['ip'] ?? 'Offline';
      _country = ip['country'] ?? '-';
      _city = ip['city'] ?? '-';
      _statusDetail = 'IP: ${dns['dns_ip']} · DNS: ${dns['dns_country']}';
    });
  }

  void _showTrafficStats() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kDark,
      builder: (_) => TrafficStatsSheet(loadStats: _daemon.getTrafficStats),
    );
  }

  IconData _protoIcon(String p) {
    switch (p) {
      case 'openvpn':
        return Icons.lan;
      case 'vless':
      case 'vmess':
        return Icons.bolt;
      case 'trojan':
        return Icons.shield;
      case 'shadowsocks':
        return Icons.vpn_key;
      default:
        return Icons.public;
    }
  }

  /// Protocols the gateway path actually supports on Android.
  /// Anything not listed here is explicitly rejected, never pretended.
  static const Set<String> _supportedProtocols = {
    'wireguard',
    'openvpn',
    'vless',
    'vmess',
    'shadowsocks',
    'shadowsocks2022',
    'trojan',
    'shadowtls',
  };

  /// Protocols named in PLAN_V2 but not integrated/tested in this build.
  /// Reported explicitly so users are never misled.
  static const Set<String> _unsupportedProtocols = {
    'amneziawg',
    'ipsec',
    'ikev1',
    'softether',
    'tinc',
    'trojan-go',
    'socks',
    'socks4',
    'socks5',
  };

  Future<void> _disconnect() async {
    try {
      setState(() => _busy = true);
      await _daemon.disconnect();
      await StorageService.instance.rotateGateway();
      await _refreshIp();
    } catch (e) {
      if (mounted) setState(() => _statusDetail = 'Disconnect failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveWireGuardConfig() async {
    final configText = _wgController.text.trim();
    if (configText.isEmpty) return;

    await StorageService.instance.saveConfig(
      VpnConfig(
        id: 'manual_wireguard',
        name: 'Manual WireGuard',
        protocol: 'wireguard',
        country: '-',
        rawConfig: configText,
        lastSeen: DateTime.now(),
      ),
    );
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
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Paste WireGuard Config',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: kBrandCyan)),
            const SizedBox(height: 8),
            const Text(
                'Paste the full [Interface] + [Peer] config from your WireGuard provider.',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
            const SizedBox(height: 12),
            TextField(
              controller: _wgController,
              maxLines: 12,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: InputDecoration(
                hintText:
                    '[Interface]\nPrivateKey = ...\nAddress = ...\nDNS = ...\n\n[Peer]\nPublicKey = ...\nEndpoint = ...\nAllowedIPs = 0.0.0.0/0',
                hintStyle: const TextStyle(color: Colors.white24, fontSize: 11),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.04),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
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
                if (_statusDetail.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(_statusDetail,
                      textAlign: TextAlign.center,
                      style:
                          const TextStyle(fontSize: 12, color: Colors.white38)),
                ],
                const SizedBox(height: 24),
                GestureDetector(
                  onTap: _busy ? null : (_connected ? _disconnect : _connect),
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
                      onPressed: _toggleRotation,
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
                OutlinedButton.icon(
                  onPressed: _busy ? null : _fetchFreePool,
                  icon: const Icon(Icons.cloud_download, color: kBrandCyan),
                  label: const Text('Fetch Free Pool (live sources)',
                      style: TextStyle(color: Colors.white70)),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _showConfigPicker,
                  icon: const Icon(Icons.dns, color: kBrandPink),
                  label: const Text('Pick a Free Pool config',
                      style: TextStyle(color: Colors.white70)),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _busy || _connected ? null : _connectGateway,
                  icon: const Icon(Icons.alt_route, color: kBrandCyan),
                  label: const Text('Connect 3-hop gateway',
                      style: TextStyle(color: Colors.white70)),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _showPasteSheet,
                  icon: const Icon(Icons.edit_note, color: kBrandCyan),
                  label: const Text('Paste WireGuard Config (Day 1)',
                      style: TextStyle(color: Colors.white70)),
                ),
                const SizedBox(height: 24),
                const Text(
                    'Android: WireGuard or supported 3-hop sing-box route',
                    style: TextStyle(fontSize: 11, color: Colors.white24)),
                const SizedBox(height: 8),
                const Text(
                    'Supported entry: WireGuard, OpenVPN (VPNGate). Middle: VLESS, VMess, Shadowsocks 2022, Hysteria2, AnyTLS. Exit: Trojan, ShadowTLS.',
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
    _daemon.stop();
    _wgController.dispose();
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
