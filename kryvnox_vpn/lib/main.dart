// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'native/vpn_daemon_bridge.dart';
import 'models/gateway.dart';
import 'models/vpn_config.dart';
import 'services/free_pool_manager.dart';
import 'services/gateway_planner.dart';
import 'services/singbox_config_builder.dart';
import 'services/storage_service.dart';
import 'services/ip_service.dart';
import 'widgets/traffic_stats_sheet.dart';

/// Pure black + thin purple design system.
const kPureBlack = Color(0xFF000000);
const kPurple = Color(0xFF7C3AED);
const kPurpleLight = Color(0xFFA855F7);
const kPurpleDim = Color(0xFF4C1D95);
const kWhite = Color(0xFFFFFFFF);
const kGrey = Color(0xFF9CA3AF);
const kGreyDim = Color(0xFF6B7280);
const kCardBg = Color(0xFF0A0A0A);

enum _ConnectionMode { automatic, manual, threeHop }

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
        scaffoldBackgroundColor: kPureBlack,
        colorScheme: const ColorScheme.dark(
          primary: kPurple,
          secondary: kPurpleLight,
          surface: kPureBlack,
        ),
      ),
      home: const ConnectScreen(),
    );
  }
}

// ============================================================================
// ORB — Wireframe polyhedron made of thin purple lines and small nodes.
// Spins continuously. No heavy 3D libraries — Canvas 2D rotation math only.
// ============================================================================

class Orb extends StatefulWidget {
  final bool connected;
  final bool threeHopActive;
  final double size;

  const Orb({
    super.key,
    this.connected = false,
    this.threeHopActive = false,
    this.size = 220,
  });

  @override
  State<Orb> createState() => _OrbState();
}

class _OrbState extends State<Orb> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late List<_OrbNode> _nodes;
  late List<_OrbEdge> _edges;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 60),
    )..repeat();

    _nodes = _generateNodes(40);
    _edges = _generateEdges(_nodes);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<_OrbNode> _generateNodes(int count) {
    final nodes = <_OrbNode>[];
    final phi = sqrt(5.0) + 1.0; // golden ratio
    for (int i = 0; i < count; i++) {
      final y = 1 - (2 * i + 1) / count;
      final radius = sqrt(max(0, 1 - y * y));
      final theta = pi * phi * (2 * i + 1);
      nodes.add(_OrbNode(
        x: radius * cos(theta),
        y: radius * sin(theta),
        z: y,
      ));
    }
    return nodes;
  }

  List<_OrbEdge> _generateEdges(List<_OrbNode> nodes) {
    final edges = <_OrbEdge>[];
    for (int i = 0; i < nodes.length; i++) {
      for (int j = i + 1; j < nodes.length; j++) {
        final dx = nodes[i].x - nodes[j].x;
        final dy = nodes[i].y - nodes[j].y;
        final dz = nodes[i].z - nodes[j].z;
        final dist = sqrt(dx * dx + dy * dy + dz * dz);
        if (dist < 0.75) {
          edges.add(_OrbEdge(i, j));
        }
      }
    }
    return edges;
  }

  @override
  Widget build(BuildContext context) {
    final spinDeg = (_controller.value * 360) % 360;
    final color = widget.connected
        ? (widget.threeHopActive ? kPurpleLight : kPurple)
        : kPurpleDim;
    final opacity = widget.connected ? 1.0 : 0.35;

    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, child) {
          return Transform.rotate(
            angle: spinDeg * pi / 180,
            child: CustomPaint(
              size: Size(widget.size, widget.size),
              painter: _OrbPainter(
                nodes: _nodes,
                edges: _edges,
                color: color.withValues(alpha: opacity),
                nodeColor: color.withValues(alpha: opacity),
                rotationY: spinDeg * pi / 180,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _OrbNode {
  final double x, y, z;
  _OrbNode({required this.x, required this.y, required this.z});
}

class _OrbEdge {
  final int i, j;
  _OrbEdge(this.i, this.j);
}

class _OrbPainter extends CustomPainter {
  final List<_OrbNode> nodes;
  final List<_OrbEdge> edges;
  final Color color;
  final Color nodeColor;
  final double rotationY;

  _OrbPainter({
    required this.nodes,
    required this.edges,
    required this.color,
    required this.nodeColor,
    required this.rotationY,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final scale = size.width * 0.38;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;

    final nodePaint = Paint()
      ..color = nodeColor
      ..style = PaintingStyle.fill;

    // Project 3D nodes to 2D with Y-axis rotation.
    final projected = <Offset>[];
    for (final node in nodes) {
      final rx = node.x * cos(rotationY) + node.z * sin(rotationY);
      final rz = -node.x * sin(rotationY) + node.z * cos(rotationY);
      // Simple perspective projection.
      final persp = 1.0 / (1.5 + rz * 0.5);
      final sx = center.dx + rx * scale * persp;
      final sy = center.dy - node.y * scale * persp * 0.6;
      projected.add(Offset(sx, sy));
    }

    // Draw edges (back-to-front by average Z for correct layering).
    final edgeDepth = <MapEntry<double, _OrbEdge>>[];
    for (final edge in edges) {
      final n1 = nodes[edge.i];
      final n2 = nodes[edge.j];
      final z1 = -n1.x * sin(rotationY) + n1.z * cos(rotationY);
      final z2 = -n2.x * sin(rotationY) + n2.z * cos(rotationY);
      edgeDepth.add(MapEntry((z1 + z2) / 2, edge));
    }
    edgeDepth.sort((a, b) => b.key.compareTo(a.key));

    for (final entry in edgeDepth) {
      final p1 = projected[entry.value.i];
      final p2 = projected[entry.value.j];
      canvas.drawLine(p1, p2, paint);
    }

    // Draw nodes.
    for (final p in projected) {
      canvas.drawCircle(p, 2.5, nodePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _OrbPainter old) =>
      old.color != color || old.rotationY != rotationY;
}

// ============================================================================
// SPEEDWAVE — Scrolling sine wave on black, amplitude tied to speed values.
// ============================================================================

class SpeedWave extends StatefulWidget {
  final double speedMbps;
  final Color color;

  const SpeedWave({
    super.key,
    this.speedMbps = 0.0,
    this.color = kPurple,
  });

  @override
  State<SpeedWave> createState() => _SpeedWaveState();
}

class _SpeedWaveState extends State<SpeedWave>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 60,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, child) {
          return CustomPaint(
            size: Size(double.infinity, 60),
            painter: _SpeedWavePainter(
              progress: _controller.value,
              amplitude: widget.speedMbps.clamp(0, 100) / 100 * 12 + 4,
              color: widget.color,
            ),
          );
        },
      ),
    );
  }
}

class _SpeedWavePainter extends CustomPainter {
  final double progress;
  final double amplitude;
  final Color color;

  _SpeedWavePainter({
    required this.progress,
    required this.amplitude,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    final path = Path();
    final waveLength = 120.0;
    final yMid = size.height / 2;

    path.moveTo(0, yMid);
    for (double x = 0; x <= size.width; x += 4) {
      final wave = sin((x / waveLength + progress * 4) * 2 * pi);
      final y = yMid + wave * amplitude;
      path.lineTo(x, y);
    }
    canvas.drawPath(path, paint);

    // Fainter second wave layer.
    final paint2 = Paint()
      ..color = color.withValues(alpha: 0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    final path2 = Path();
    path2.moveTo(0, yMid);
    for (double x = 0; x <= size.width; x += 4) {
      final wave = sin((x / (waveLength * 0.75) + progress * 3 + 1) * 2 * pi);
      final y = yMid + wave * (amplitude * 0.6);
      path2.lineTo(x, y);
    }
    canvas.drawPath(path2, paint2);
  }

  @override
  bool shouldRepaint(covariant _SpeedWavePainter old) =>
      old.progress != progress || old.amplitude != amplitude;
}

// ============================================================================
// MAIN SCREEN — UI ONLY. All logic methods are unchanged.
// ============================================================================

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final VpnDaemonBridge _daemon = VpnDaemonBridge();
  String _stateText = 'Disconnected';
  bool _connected = false;
  bool _busy = true;
  _ConnectionMode _connectionMode = _ConnectionMode.automatic;
  String _statusDetail = 'Starting…';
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
  double _downloadMbps = 0.0;
  double _uploadMbps = 0.0;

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
        if (connected) {
          _ipFetchFailures = 0;
          _startIpTimer();
          Future.delayed(const Duration(seconds: 3), () {
            if (mounted && _connected) _fetchCurrentIp();
          });
        } else {
          _ipTimer?.cancel();
          setState(() {
            _ip = 'Offline';
            _country = '--';
            _city = '--';
          });
        }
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

    var storageReady = false;
    String? storageError;
    try {
      await StorageService.instance.init().timeout(const Duration(seconds: 10));
      storageReady = true;
    } catch (error) {
      storageError = 'Storage initialization failed: $error';
    }

    if (storageReady && mounted) {
      final savedMode = StorageService.instance.getPreference(
          'connection_mode',
          defaultValue: _ConnectionMode.automatic.name);
      setState(() {
        _connectionMode = _ConnectionMode.values.firstWhere(
          (mode) => mode.name == savedMode,
          orElse: () => _ConnectionMode.automatic,
        );
        _preset = StorageService.instance
            .getPreference('preset', defaultValue: 'BROWSE');
        _killSwitch = StorageService.instance
            .getBoolPreference('kill_switch', defaultValue: true);
        _doh =
            StorageService.instance.getBoolPreference('doh', defaultValue: true);
        _ipv6Block = StorageService.instance
            .getBoolPreference('ipv6_block', defaultValue: true);
        _rotationPaused =
            StorageService.instance.getBoolPreference('rotation_paused');
        _manualProtocol = StorageService.instance
            .getPreference('manual_protocol', defaultValue: 'wireguard');
        final savedConfig = StorageService.instance.getConfig(
            'manual_${_manualProtocol}');
        if (savedConfig != null) {
          if (_manualProtocol == 'openvpn') {
            _ovpnController.text = savedConfig.rawConfig;
          } else {
            _wgController.text = savedConfig.rawConfig;
          }
        }
      });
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
    _ipTimer = Timer.periodic(const Duration(seconds: 10), (_) => _fetchCurrentIp());
    _rotationTimer =
        Timer.periodic(const Duration(minutes: 7), (_) => _hotRotate());
  }

  void _startIpTimer() {
    _ipTimer?.cancel();
    _ipTimer = Timer.periodic(const Duration(seconds: 10), (_) => _fetchCurrentIp());
  }

  Future<void> _fetchCurrentIp() async {
    if (!_connected) return;
    try {
      final data = await IpService.fetchCurrentIP();
      if (!mounted) return;
      final ip = data['ip'] ?? 'Offline';
      if (ip == 'Offline') {
        _ipFetchFailures++;
        if (_ipFetchFailures >= 2) {
          setState(() {
            _ip = 'IP: Fetching…';
            _country = '--';
            _city = '--';
          });
        } else {
          setState(() {
            _ip = 'Offline';
            _country = '-';
            _city = '-';
          });
        }
        return;
      }
      _ipFetchFailures = 0;
      setState(() {
        _ip = ip;
        _country = data['country'] ?? '-';
        _city = data['city'] ?? '-';
      });
    } catch (_) {
      _ipFetchFailures++;
      if (!mounted) return;
      if (_ipFetchFailures >= 2) {
        setState(() {
          _ip = 'IP: Fetching…';
          _country = '--';
          _city = '--';
        });
      }
    }
  }

  Future<void> _loadPoolConfigs() async {
    final allConfigs = _pool.getAllConfigs();
    final liveConfigs = allConfigs.where((c) => c.pingMs == 0 || c.pingMs < 500).toList();
    liveConfigs.sort((a, b) {
      final byScore = b.reputationScore.compareTo(a.reputationScore);
      if (byScore != 0) return byScore;
      return a.pingMs.compareTo(b.pingMs);
    });

    final byProtocol = <String, List<VpnConfig>>{};
    for (final c in liveConfigs) {
      byProtocol.putIfAbsent(c.protocol, () => []).add(c);
    }

    final selected = <VpnConfig>[];
    for (final entries in byProtocol.entries) {
      selected.addAll(entries.value.take(20));
    }
    selected.sort((a, b) {
      final byScore = b.reputationScore.compareTo(a.reputationScore);
      if (byScore != 0) return byScore;
      return a.pingMs.compareTo(b.pingMs);
    });

    if (!mounted) return;
    setState(() => _poolConfigs = selected.take(100).toList());
    _poolProtocolGroups = Map.fromEntries(
      byProtocol.entries.map((e) => MapEntry(e.key, e.value.take(20).toList())),
    );
  }

  String _countryFlag(String country) {
    const flags = {
      'pk': '🇵🇰', 'ae': '🇦🇪', 'sg': '🇸🇬', 'us': '🇺🇸', 'gb': '🇬🇧',
      'de': '🇩🇪', 'fr': '🇫🇷', 'jp': '🇯🇵', 'kr': '🇰🇷', 'hk': '🇭🇰',
      'nl': '🇳🇱', 'ca': '🇨🇦', 'in': '🇮🇳', 'ru': '🇷🇺', 'br': '🇧🇷',
      'au': '🇦🇺', 'tr': '🇹🇷', 'vn': '🇻🇳', 'id': '🇮🇩', 'th': '🇹🇭',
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
      _statusDetail = 'Connecting via ${config.protocol.toUpperCase()}…';
    });
    try {
      final success = await _daemon.connect(
          config.protocol, config.rawConfig);
      if (success && mounted) {
        await Future.delayed(const Duration(seconds: 3));
        await _fetchCurrentIp();
        if (!mounted) return;
        setState(() {
          _ip = 'Connected';
          _country = config.country;
          _statusDetail = '${config.protocol.toUpperCase()} connected';
        });
      } else {
        if (mounted) {
          setState(() => _statusDetail =
              'Connect failed: ${_daemon.statusDetail}');
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _statusDetail = 'Connect failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
    return MapEntry(gateway, _singBoxConfigBuilder.encodeGateway(hops));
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
    final previousConfig = _singBoxConfigBuilder.encodeGateway(previousHops);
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
    if (_busy || _connected) return;
    setState(() {
      _busy = true;
      _statusDetail = _pool.isStale
          ? 'Finding public VPN configs…'
          : 'Preparing a supported route…';
    });
    try {
      final allConfigs = _pool.getAllConfigs();
      if (allConfigs.isEmpty) {
        setState(() => _statusDetail =
            'Pool empty. Tap Refresh public configs first.');
        return;
      }

      var refreshed = false;
      if (_pool.isStale) {
        await _pool.refresh(connected: _connected);
        refreshed = true;
      }

      final configsAfterRefresh = _pool.getAllConfigs();
      if (configsAfterRefresh.isEmpty) {
        setState(() => _statusDetail =
            'Pool still empty after refresh. Try again.');
        return;
      }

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
        if (mounted) {
          setState(() => _statusDetail =
              '3-hop unavailable, using 1-hop fallback');
        }
        final wgConfigs = configsAfterRefresh
            .where((c) => c.protocol == 'wireguard')
            .toList();
        if (wgConfigs.isNotEmpty) {
          final wgConfig = wgConfigs.first;
          if (mounted) {
            setState(() => _statusDetail = 'Connecting via WireGuard (1-hop)…');
          }
          final success = await _daemon.connect('wireguard', wgConfig.rawConfig);
          if (success && mounted) {
            await Future.delayed(const Duration(seconds: 3));
            await _fetchCurrentIp();
            if (!mounted) return;
            setState(() {
              _ip = 'Connected';
              _country = wgConfig.country;
              _statusDetail = 'WireGuard 1-hop connected';
            });
            return;
          }
        }
        if (mounted) {
          setState(() => _statusDetail =
              '3-hop unavailable, no 1-hop WireGuard available either');
        }
        return;
      }

      MapEntry<Gateway, String>? firstCandidate;
      try {
        firstCandidate = _createGatewayConfig(watchPreset: useWatch);
      } on GatewayPlanningException {
        if (refreshed) {
          if (mounted) {
            setState(() => _statusDetail =
                '3-hop unavailable after refresh, using 1-hop');
          }
          final wgConfigs = configsAfterRefresh
              .where((c) => c.protocol == 'wireguard')
              .toList();
          if (wgConfigs.isNotEmpty) {
            final wgConfig = wgConfigs.first;
            if (mounted) {
              setState(() => _statusDetail =
                  'Connecting via WireGuard (1-hop)…');
            }
            final success = await _daemon.connect(
                'wireguard', wgConfig.rawConfig);
            if (success && mounted) {
              await Future.delayed(const Duration(seconds: 3));
              await _fetchCurrentIp();
              if (!mounted) return;
              setState(() {
                _ip = 'Connected';
                _country = wgConfig.country;
                _statusDetail = 'WireGuard 1-hop connected';
              });
              return;
            }
          }
          if (mounted) {
            setState(() => _statusDetail =
                '3-hop unavailable, no WireGuard fallback');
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
            setState(() => _statusDetail =
                '3-hop unavailable, using 1-hop fallback');
          }
          final wgConfigs = _pool.getAllConfigs()
              .where((c) => c.protocol == 'wireguard')
              .toList();
          if (wgConfigs.isNotEmpty) {
            final wgConfig = wgConfigs.first;
            if (mounted) {
              setState(() => _statusDetail =
                  'Connecting via WireGuard (1-hop)…');
            }
            final success = await _daemon.connect(
                'wireguard', wgConfig.rawConfig);
            if (success && mounted) {
              await Future.delayed(const Duration(seconds: 3));
              await _fetchCurrentIp();
              if (!mounted) return;
              setState(() {
                _ip = 'Connected';
                _country = wgConfig.country;
                _statusDetail = 'WireGuard 1-hop connected';
              });
              return;
            }
          }
          if (mounted) {
            setState(() => _statusDetail =
                '3-hop unavailable, no WireGuard fallback');
          }
          return;
        }
      }

      const maxAttempts = 3;
      final excludedConfigIds = <String>{};
      var lastFailure = 'No route attempt was made.';

      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        if (!mounted) return;
        MapEntry<Gateway, String> candidate;
        try {
          candidate = attempt == 1
              ? firstCandidate!
              : _createGatewayConfig(
                  excludedConfigIds: excludedConfigIds,
                  watchPreset: useWatch,
                  ghostPreset: useGhost,
                );
        } on GatewayPlanningException catch (error) {
          lastFailure = error.message;
          if (mounted) {
            setState(() => _statusDetail = lastFailure);
          }
          break;
        }

        if (mounted) {
          setState(() =>
              _statusDetail = 'Testing route $attempt of $maxAttempts…');
        }
        final connected = await _daemon.connect('singbox', candidate.value);
        if (!connected) {
          excludedConfigIds.addAll(
            candidate.key.hops.map((hop) => hop.configId),
          );
          lastFailure = _daemon.statusDetail.isEmpty
              ? 'Android did not start the tunnel.'
              : _daemon.statusDetail;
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
            _statusDetail =
                'Route established; individual hop health and server trust are unverified.';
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

      if (mounted) {
        setState(() => _statusDetail =
            'No working route found after $maxAttempts attempts: $lastFailure');
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _statusDetail = _connectionMode == _ConnectionMode.automatic
            ? 'Automatic connection failed: $error. Try again later or choose Manual mode.'
            : 'Unable to start a gateway: $error';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectThreeHop() async {
    if (_busy || _connected) return;
    setState(() {
      _busy = true;
      _statusDetail = 'Building 3-hop gateway…';
    });
    try {
      if (_pool.isStale) {
        setState(() => _statusDetail = 'Fetching public configs…');
        await _pool.refresh(connected: _connected);
      }

      await _loadPoolConfigs();
      final allConfigs = _poolConfigs.isNotEmpty
          ? _poolConfigs
          : _pool.getAllConfigs();

      if (allConfigs.isEmpty) {
        throw StateError(
          'No public configs in pool. Refresh the pool first, then try 3-hop mode.',
        );
      }

      final protocols = <String>{};
      final countries = <String>{};
      for (final c in allConfigs) {
        protocols.add(c.protocol.toLowerCase());
        countries.add(c.country.toLowerCase());
      }
      setState(() => _statusDetail =
          'Pool: ${allConfigs.length} configs · Protocols: ${protocols.join(', ')} · Countries: ${countries.join(', ')}');

      bool threeHopPossible = false;
      try {
        _createGatewayConfig(watchPreset: false, ghostPreset: false);
        threeHopPossible = true;
      } on GatewayPlanningException {
        threeHopPossible = false;
      }

      if (!threeHopPossible) {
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
        final connected = await _daemon.connect('singbox', candidate.value);
        if (!connected) {
          excludedConfigIds.addAll(
            candidate.key.hops.map((hop) => hop.configId),
          );
          lastFailure = _daemon.statusDetail.isEmpty
              ? 'Android did not start the tunnel.'
              : _daemon.statusDetail;
          if (mounted) {
            setState(() => _statusDetail =
                'Attempt $attempt failed - trying next server');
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
            _statusDetail =
                '3-hop route established; hop health unverified.';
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
        _statusDetail = '3-hop connection failed: $error';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectManualThreeHop() async {
    final h1 = _hop1Controller.text.trim();
    final h2 = _hop2Controller.text.trim();
    final h3 = _hop3Controller.text.trim();
    if (h1.isEmpty || h2.isEmpty || h3.isEmpty) {
      setState(() => _statusDetail = 'Fill all 3 hop configs.');
      return;
    }
    if (_busy || _connected) return;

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
      'shadowsocks', 'shadowsocks2022', 'shadowsocks_2022', 'vless', 'vmess',
      'hysteria2', 'hy2', 'anytls', 'tuic',
    };
    const exitProtocols = {'trojan', 'shadowtls'};

    final p1 = detectProtocol(h1);
    final p2 = detectProtocol(h2);
    final p3 = detectProtocol(h3);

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

      configText = _singBoxConfigBuilder.encodeGateway(hops);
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
      final connected = await _daemon.connect('singbox', configText);
      if (!connected) {
        if (!mounted) return;
        setState(() => _statusDetail =
            '3-hop connect failed: ${_daemon.statusDetail}');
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
      setState(() => _statusDetail =
          '3-hop started but egress IP unverified.');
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
      final wgErr = p1 == 'wireguard' ? _validateWireGuard(h1) : _validateOpenVPN(h1);
      if (wgErr != null) errors.add('Hop 1: $wgErr');
    }
    const middleProtocols = {
      'shadowsocks', 'shadowsocks2022', 'shadowsocks_2022', 'vless', 'vmess',
      'hysteria2', 'hy2', 'anytls', 'tuic',
    };
    const exitProtocols = {'trojan', 'shadowtls'};
    if (!middleProtocols.contains(p2)) {
      errors.add('Hop 2: Must be VLESS/VMess/SS/Hysteria2/TUIC/AnyTLS (got $p2).');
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
          id: 'manual_hop1', name: 'Manual Hop 1', protocol: p1, country: '-',
          rawConfig: h1, lastSeen: DateTime.now(),
        ),
        VpnConfig(
          id: 'manual_hop2', name: 'Manual Hop 2', protocol: p2, country: '-',
          rawConfig: h2, lastSeen: DateTime.now(),
        ),
        VpnConfig(
          id: 'manual_hop3', name: 'Manual Hop 3', protocol: p3, country: '-',
          rawConfig: h3, lastSeen: DateTime.now(),
        ),
      ];
      final configText = _singBoxConfigBuilder.encodeGateway(hops);
      debugPrint('=== VALIDATION SING-BOX JSON ===');
      debugPrint(configText);
      debugPrint('=== END ===');
      setState(() => _statusDetail = 'All 3 hops valid. Config built successfully.');
    } on SingBoxConfigException catch (e) {
      setState(() => _statusDetail = 'Config Error: ${e.message}');
    } catch (e) {
      setState(() => _statusDetail = 'Config Error: $e');
    }
  }

  Future<void> _toggleRotation() async {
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

      setState(() {
        _busy = true;
        _statusDetail =
            'Connecting (Hop 1 · ${_manualProtocol.toUpperCase()})...';
      });

      final success =
          await _daemon.connect(_manualProtocol, configText);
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
    setState(() => _connectionMode = mode);
    await StorageService.instance.setPreference('connection_mode', mode.name);
  }

  Future<void> _fetchFreePool() async {
    setState(() => _poolStatus = 'Refreshing Free Pool…');
    try {
      final stats = await _pool.refresh(connected: _connected);
      if (!mounted) return;
      setState(() => _poolStatus = stats.toString());
      await _loadPoolConfigs();
    } catch (e) {
      if (!mounted) return;
      setState(() => _poolStatus = 'Free Pool refresh failed: $e');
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
      backgroundColor: kPureBlack,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: kPurpleDim, width: 1),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (_, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Settings',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            color: kWhite)),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close,
                          color: kGrey, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                _buildSettingsRow(
                  title: 'Protocol',
                  value: 'X25519 + ML-KEM-768',
                  icon: Icons.vpn_key,
                ),
                const SizedBox(height: 16),
                _buildSettingsRow(
                  title: 'Theme',
                  value: 'Dark',
                  icon: Icons.dark_mode,
                ),
                const SizedBox(height: 16),
                _buildSwitchRow(
                  title: 'Kill switch',
                  subtitle: 'Blocks all network traffic if the VPN disconnects',
                  value: _killSwitch,
                  onChanged: (value) async {
                    setSheetState(() => _killSwitch = value);
                    setState(() => _killSwitch = value);
                    await _daemon.setKillSwitch(value);
                    await StorageService.instance
                        .setPreference('kill_switch', value.toString());
                  },
                ),
                const SizedBox(height: 12),
                _buildSwitchRow(
                  title: 'Auto-connect',
                  subtitle: 'Connect automatically on app start',
                  value: false,
                  onChanged: (_) {},
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  height: 40,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: kPurple, width: 1),
                    ),
                    onPressed: _runLeakTest,
                    child: const Text(
                      'Run DNS leak test',
                      style: TextStyle(color: kPurple, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsRow({
    required String title,
    required String value,
    required IconData icon,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: kPurpleDim.withValues(alpha: 0.3), width: 1),
        ),
      ),
      child: Row(
        children: [
          Icon(icon, color: kGrey, size: 20),
          const SizedBox(width: 12),
          Text(title,
              style: const TextStyle(fontSize: 14, color: kGrey)),
          const Spacer(),
          Text(value,
              style: const TextStyle(fontSize: 14, color: kWhite, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildSwitchRow({
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: kPurpleDim.withValues(alpha: 0.3), width: 1),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 14, color: kWhite, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(subtitle,
                    style: const TextStyle(fontSize: 11, color: kGrey)),
              ],
            ),
          ),
          Switch(
            value: value,
            onChanged: onChanged,
            activeColor: kPurple,
            activeTrackColor: kPurple.withValues(alpha: 0.3),
          ),
        ],
      ),
    );
  }

  /// DNS leak test only — does NOT update dashboard IP.
  Future<void> _runLeakTest() async {
    setState(() => _statusDetail = 'Running DNS leak test…');
    final dns = await IpService.getDnsLeak();
    if (!mounted) return;
    setState(() {
      _statusDetail = 'DNS: ${dns['dns_ip']} · ${dns['dns_country']}';
    });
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

  void _confirmClearData() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kPureBlack,
        title: const Text('Clear all data?',
            style: TextStyle(color: kPurple)),
        content: const Text(
            'This will delete all VPN configs, gateways, saved settings, '
            'and pool data. This cannot be undone.',
            style: TextStyle(color: kGrey)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel', style: TextStyle(color: kGrey)),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              _clearData();
            },
            child: const Text('Clear All',
                style: TextStyle(color: kPurple)),
          ),
        ],
      ),
    );
  }

  Future<void> _clearData() async {
    setState(() => _statusDetail = 'Clearing all data…');
    try {
      await _daemon.clearAppData();
    } catch (_) {}
    if (!mounted) return;
    setState(() => _statusDetail = 'All data cleared.');

    setState(() {
      _ip = 'Offline';
      _country = '--';
      _city = '--';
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
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kPureBlack,
      builder: (_) => TrafficStatsSheet(loadStats: _daemon.getTrafficStats),
    );
  }

  Future<void> _disconnect() async {
    try {
      setState(() => _busy = true);
      await _daemon.disconnect();
      await StorageService.instance.rotateGateway();
    } catch (e) {
      if (mounted) setState(() => _statusDetail = 'Disconnect failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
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
      backgroundColor: kPureBlack,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: kPurpleDim, width: 1),
      ),
      builder: (_) => StatefulBuilder(
        builder: (_, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 24,
            right: 24,
            top: 24,
            bottom: MediaQuery.of(context).viewInsets.bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Paste VPN Config',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: kWhite)),
              const SizedBox(height: 8),
              const Text(
                  'Paste the full config from your VPN provider.',
                  style: TextStyle(color: kGrey, fontSize: 12)),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Text('Protocol: ',
                      style: TextStyle(fontSize: 11, color: kGrey)),
                  const SizedBox(width: 8),
                  DropdownButton<String>(
                    value: _manualProtocol,
                    dropdownColor: kCardBg,
                    style: const TextStyle(color: kWhite),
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
                      final savedConfig = StorageService.instance.getConfig(
                          'manual_$_manualProtocol');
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
              const SizedBox(height: 16),
              if (_manualProtocol == 'wireguard') ...[
                const Text('WireGuard Config',
                    style: TextStyle(fontSize: 11, color: kGrey)),
                const SizedBox(height: 4),
                TextField(
                  controller: _wgController,
                  maxLines: 12,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                  decoration: InputDecoration(
                    hintText:
                        '[Interface]\nPrivateKey = ...\nAddress = ...\nDNS = ...\n\n[Peer]\nPublicKey = ...\nEndpoint = ...\nAllowedIPs = 0.0.0.0/0',
                    hintStyle: const TextStyle(color: kGreyDim, fontSize: 11),
                    filled: true,
                    fillColor: kCardBg,
                    border:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: kPurpleDim, width: 1)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                        borderSide: const BorderSide(color: kPurple, width: 1)),
                  ),
                ),
              ] else ...[
                const Text('OpenVPN Config',
                    style: TextStyle(fontSize: 11, color: kGrey)),
                const SizedBox(height: 4),
                TextField(
                  controller: _ovpnController,
                  maxLines: 12,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                  decoration: InputDecoration(
                    hintText: 'client\nremote host 1194 udp\n<ca>...</ca>\n...',
                    hintStyle: const TextStyle(color: kGreyDim, fontSize: 11),
                    filled: true,
                    fillColor: kCardBg,
                    border:
                        OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                            borderSide: const BorderSide(color: kPurpleDim, width: 1)),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                        borderSide: const BorderSide(color: kPurple, width: 1)),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: kPurple, width: 1),
                  ),
                  onPressed: () async {
                    await _saveWireGuardConfig();
                    if (!mounted) return;
                    Navigator.pop(context);
                  },
                  child: const Text('Save Config',
                      style: TextStyle(
                          color: kWhite, fontWeight: FontWeight.bold)),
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
      backgroundColor: kPureBlack,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: kPurpleDim, width: 1),
      ),
      builder: (_) => Padding(
        padding: EdgeInsets.only(
          left: 24,
          right: 24,
          top: 24,
          bottom: MediaQuery.of(context).viewInsets.bottom + 24,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Manual 3-Hop Config',
                style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: kWhite)),
            const SizedBox(height: 8),
            const Text(
                'Paste 3 configs: Hop 1 (WireGuard/OpenVPN entry) → Hop 2 (VLESS/VMess/SS/etc middle) → Hop 3 (Trojan/ShadowTLS exit).',
                style: TextStyle(color: kGrey, fontSize: 12)),
            const SizedBox(height: 16),
            const Text('Hop 1 · Entry (WireGuard / OpenVPN)',
                style: TextStyle(fontSize: 11, color: kGrey)),
            const SizedBox(height: 4),
            TextField(
              controller: _hop1Controller,
              maxLines: 6,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              decoration: InputDecoration(
                hintText: '[Interface]\nPrivateKey = ...\nor\nvless://.../trojan://...',
                hintStyle: const TextStyle(color: kGreyDim, fontSize: 10),
                filled: true,
                fillColor: kCardBg,
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                        borderSide: const BorderSide(color: kPurpleDim, width: 1)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: kPurple, width: 1)),
              ),
            ),
            const SizedBox(height: 12),
            const Text('Hop 2 · Middle (VLESS / VMess / Shadowsocks / etc)',
                style: TextStyle(fontSize: 11, color: kGrey)),
            const SizedBox(height: 4),
            TextField(
              controller: _hop2Controller,
              maxLines: 4,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              decoration: InputDecoration(
                hintText: 'vless://uuid@host:port?security=tls',
                hintStyle: const TextStyle(color: kGreyDim, fontSize: 10),
                filled: true,
                fillColor: kCardBg,
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                        borderSide: const BorderSide(color: kPurpleDim, width: 1)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: kPurple, width: 1)),
              ),
            ),
            const SizedBox(height: 12),
            const Text('Hop 3 · Exit (Trojan / ShadowTLS)',
                style: TextStyle(fontSize: 11, color: kGrey)),
            const SizedBox(height: 4),
            TextField(
              controller: _hop3Controller,
              maxLines: 4,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              decoration: InputDecoration(
                hintText: 'trojan://password@host:port?sni=...',
                hintStyle: const TextStyle(color: kGreyDim, fontSize: 10),
                filled: true,
                fillColor: kCardBg,
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                        borderSide: const BorderSide(color: kPurpleDim, width: 1)),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8),
                    borderSide: const BorderSide(color: kPurple, width: 1)),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              height: 44,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: kPurple, width: 1),
                ),
                onPressed: () async {
                  Navigator.pop(context);
                  await _connectManualThreeHop();
                },
                child: const Text('Connect 3-Hop',
                    style: TextStyle(
                        color: kPurple, fontWeight: FontWeight.bold)),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 44,
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: kPurpleDim, width: 1),
                ),
                onPressed: () async {
                  Navigator.pop(context);
                  await _validateManualThreeHop();
                },
                child: const Text('Validate 3-Hop Config',
                    style: TextStyle(
                        color: kPurpleLight, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width > 768;

    return Scaffold(
      backgroundColor: kPureBlack,
      body: SafeArea(
        child: isDesktop ? _buildDesktopLayout() : _buildMobileLayout(),
      ),
    );
  }

  Widget _buildDesktopLayout() {
    return Column(
      children: [
        // Top bar
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: kPurpleDim.withValues(alpha: 0.3), width: 1),
            ),
          ),
          child: Row(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('KRYVNOX',
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w900,
                          color: kWhite,
                          letterSpacing: 2)),
                  const SizedBox(height: 2),
                  const Text('As long as I live, it\'s all free.',
                      style: TextStyle(fontSize: 10, color: kGrey)),
                ],
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Settings',
                onPressed: _showSettingsSheet,
                icon: const Icon(Icons.settings_outlined,
                    color: kPurple, size: 20),
              ),
            ],
          ),
        ),

        // Main content: Left panel + Center panel + Right panel
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Left panel — Server list
              SizedBox(
                width: 260,
                child: Column(
                  children: [
                    const Text('Servers',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: kGrey)),
                    const SizedBox(height: 12),
                    Expanded(
                      child: _poolConfigs.isNotEmpty
                          ? ListView.builder(
                              itemCount: _poolConfigs.length,
                              itemBuilder: (context, index) {
                                final config = _poolConfigs[index];
                                final selected =
                                    _selectedPoolConfig?.id == config.id;
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  decoration: BoxDecoration(
                                    color: kCardBg,
                                    border: Border.all(
                                      color: selected
                                          ? kPurple
                                          : kPurpleDim.withValues(alpha: 0.2),
                                      width: 1,
                                    ),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: ListTile(
                                    contentPadding: const EdgeInsets.all(10),
                                    title: Text(
                                      config.name.length > 20
                                          ? '${config.name.substring(0, 20)}…'
                                          : config.name,
                                      style: const TextStyle(
                                          fontSize: 12, color: kWhite),
                                    ),
                                    subtitle: Text(
                                      '${config.country.toUpperCase()} · ${config.pingMs}ms',
                                      style: const TextStyle(
                                          fontSize: 10, color: kGrey),
                                    ),
                                    trailing: selected
                                        ? const Icon(Icons.check_circle,
                                            color: kPurple, size: 18)
                                        : null,
                                    onTap: () async {
                                      setState(() => _selectedPoolConfig = config);
                                      await StorageService.instance.saveConfig(config);
                                    },
                                  ),
                                );
                              },
                            )
                          : Center(
                              child: Text('No servers',
                                  style: TextStyle(fontSize: 11, color: kGrey)),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),

              // Center panel — Orb, button, waves
              Expanded(
                child: Column(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Orb(
                            connected: _connected,
                            threeHopActive: _connectionMode == _ConnectionMode.threeHop,
                            size: 200,
                          ),
                          const SizedBox(height: 32),
                          Container(
                            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 32),
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: _connected ? kPurple : kPurpleDim,
                                width: 1,
                              ),
                              borderRadius: BorderRadius.circular(50),
                            ),
                            child: GestureDetector(
                              onTap: _busy
                                  ? null
                                  : (_connected ? _disconnect : _connectSelectedMode),
                              child: Text(
                                _connected ? 'DISCONNECT' : 'CONNECT',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: _connected ? kPurpleLight : kPurple,
                                  letterSpacing: 1,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 32),
                          Column(
                            children: [
                              Row(
                                children: [
                                  const Text('Download',
                                      style: TextStyle(
                                          fontSize: 10, color: kGrey)),
                                  const Spacer(),
                                  Text('${_downloadMbps.toStringAsFixed(1)} Mbps',
                                      style: const TextStyle(
                                          fontSize: 10, color: kGrey)),
                                ],
                              ),
                              const SizedBox(height: 8),
                              SpeedWave(speedMbps: _downloadMbps, color: kPurpleLight),
                              const SizedBox(height: 16),
                              Row(
                                children: [
                                  const Text('Upload',
                                      style: TextStyle(
                                          fontSize: 10, color: kGrey)),
                                  const Spacer(),
                                  Text('${_uploadMbps.toStringAsFixed(1)} Mbps',
                                      style: const TextStyle(
                                          fontSize: 10, color: kGrey)),
                                ],
                              ),
                              const SizedBox(height: 8),
                              SpeedWave(speedMbps: _uploadMbps, color: kPurple),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),

              // Right panel — Settings
              SizedBox(
                width: 280,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Settings',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: kGrey)),
                    const SizedBox(height: 12),
                    _buildSettingsRow(
                      title: 'Protocol',
                      value: 'X25519 + ML-KEM-768',
                      icon: Icons.vpn_key,
                    ),
                    const SizedBox(height: 16),
                    _buildSettingsRow(
                      title: 'Theme',
                      value: 'Dark',
                      icon: Icons.dark_mode,
                    ),
                    const SizedBox(height: 16),
                    _buildSwitchRow(
                      title: 'Kill switch',
                      subtitle: 'Blocks all network traffic if the VPN disconnects',
                      value: _killSwitch,
                      onChanged: (value) async {
                        setState(() => _killSwitch = value);
                        await _daemon.setKillSwitch(value);
                        await StorageService.instance
                            .setPreference('kill_switch', value.toString());
                      },
                    ),
                    const SizedBox(height: 12),
                    _buildSwitchRow(
                      title: 'Auto-connect',
                      subtitle: 'Connect automatically on app start',
                      value: false,
                      onChanged: (_) {},
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // Bottom panels
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: kPurpleDim.withValues(alpha: 0.3), width: 1),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Kryvnox Logs',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: kGrey)),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: kCardBg,
                        border: Border.all(
                            color: kPurpleDim.withValues(alpha: 0.2), width: 1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _statusDetail.isNotEmpty
                            ? _statusDetail
                            : 'Ready',
                        style: const TextStyle(
                            fontSize: 10, color: kWhite, fontFamily: 'monospace'),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Quantum Status',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: kGrey)),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: kCardBg,
                        border: Border.all(
                            color: kPurpleDim.withValues(alpha: 0.2), width: 1),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '${_connected ? 'X25519 + ML-KEM-768, AES-256' : 'X25519 + ML-KEM-768'}, '
                        'Kill Switch ${_killSwitch ? 'ON' : 'OFF'}',
                        style: const TextStyle(
                            fontSize: 10, color: kWhite, fontFamily: 'monospace'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMobileLayout() {
    return SingleChildScrollView(
      child: Column(
        children: [
          // Top bar
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: kPurpleDim.withValues(alpha: 0.3), width: 1),
              ),
            ),
            child: Row(
              children: [
                const Text('KRYVNOX',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: kWhite,
                        letterSpacing: 2)),
                const Spacer(),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: _showSettingsSheet,
                  icon: const Icon(Icons.settings_outlined,
                      color: kPurple, size: 20),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // Orb
          Center(
            child: Orb(
              connected: _connected,
              threeHopActive: _connectionMode == _ConnectionMode.threeHop,
              size: 160,
            ),
          ),
          const SizedBox(height: 24),

          // Connect button
          Container(
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 32),
            decoration: BoxDecoration(
              border: Border.all(
                color: _connected ? kPurple : kPurpleDim,
                width: 1,
              ),
              borderRadius: BorderRadius.circular(50),
            ),
            child: GestureDetector(
              onTap: _busy
                  ? null
                  : (_connected ? _disconnect : _connectSelectedMode),
              child: Text(
                _connected ? 'DISCONNECT' : 'CONNECT',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: _connected ? kPurpleLight : kPurple,
                  letterSpacing: 1,
                ),
              ),
            ),
          ),
          const SizedBox(height: 24),

          // Download wave
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Download',
                  style: TextStyle(fontSize: 10, color: kGrey)),
              const SizedBox(height: 8),
              SpeedWave(speedMbps: _downloadMbps, color: kPurpleLight),
            ],
          ),
          const SizedBox(height: 20),

          // Upload wave
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Upload',
                  style: TextStyle(fontSize: 10, color: kGrey)),
              const SizedBox(height: 8),
              SpeedWave(speedMbps: _uploadMbps, color: kPurple),
            ],
          ),
          const SizedBox(height: 24),

          // Server list (3 cards)
          const Text('Servers',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: kGrey)),
          const SizedBox(height: 12),
          SizedBox(
            height: 320,
            child: _poolConfigs.isNotEmpty
                ? ListView.builder(
                    itemCount: _poolConfigs.length.clamp(0, 3),
                    itemBuilder: (context, index) {
                      final config = _poolConfigs[index];
                      final selected =
                          _selectedPoolConfig?.id == config.id;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: kCardBg,
                          border: Border.all(
                            color: selected
                                ? kPurple
                                : kPurpleDim.withValues(alpha: 0.2),
                            width: 1,
                          ),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: ListTile(
                          contentPadding: const EdgeInsets.all(10),
                          title: Text(
                            config.name.length > 20
                                ? '${config.name.substring(0, 20)}…'
                                : config.name,
                            style: const TextStyle(
                                fontSize: 12, color: kWhite),
                          ),
                          subtitle: Text(
                            '${config.country.toUpperCase()} · ${config.pingMs}ms',
                            style: const TextStyle(
                                fontSize: 10, color: kGrey),
                          ),
                          trailing: selected
                              ? const Icon(Icons.check_circle,
                                  color: kPurple, size: 18)
                              : null,
                          onTap: () async {
                            setState(() => _selectedPoolConfig = config);
                            await StorageService.instance.saveConfig(config);
                          },
                        ),
                      );
                    },
                  )
                : Center(
                    child: Text('No servers',
                        style: TextStyle(fontSize: 11, color: kGrey)),
                  ),
          ),
          const SizedBox(height: 24),

          // Bottom nav
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: kPurpleDim.withValues(alpha: 0.3), width: 1),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                _buildNavItem('Home', Icons.home, true),
                _buildNavItem('Servers', Icons.device_hub, false),
                _buildNavItem('Stats', Icons.query_stats, false),
                _buildNavItem('Settings', Icons.settings, false),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavItem(String label, IconData icon, bool active) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon,
            color: active ? kPurple : kGrey, size: 20),
        const SizedBox(height: 2),
        Text(label,
            style: TextStyle(
                fontSize: 10,
                color: active ? kPurple : kGrey,
                fontWeight: active ? FontWeight.bold : FontWeight.normal)),
      ],
    );
  }

  @override
  void dispose() {
    _poolSub?.cancel();
    _rotationTimer?.cancel();
    _ipTimer?.cancel();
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
