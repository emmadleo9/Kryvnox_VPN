import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/app_profile.dart';
import '../services/app_settings.dart';
import '../native/vpn_daemon_bridge.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Split tunneling editor: pick apps that bypass the tunnel (default mode)
/// or, in "Only route" mode, the apps that DO use it. Rules are pushed to
/// the Android VpnService via the setSplitTunnel channel method.
Future<void> showSplitTunnel(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: _dark,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => const _SplitTunnelSheet(),
  );
}

class _SplitTunnelSheet extends StatefulWidget {
  const _SplitTunnelSheet();

  @override
  State<_SplitTunnelSheet> createState() => _SplitTunnelSheetState();
}

class _SplitTunnelSheetState extends State<_SplitTunnelSheet> {
  final VpnDaemonBridge _daemon = VpnDaemonBridge();
  List<Map<String, String>> _apps = [];
  Set<String> _selected = {};
  bool _onlyMode = false; // false = bypass mode, true = only-route mode
  String _filter = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final rules = AppSettings.instance.splitTunnel;
    _onlyMode = rules.only.isNotEmpty;
    _selected = (_onlyMode ? rules.only : rules.bypass).toSet();
    _loadApps();
  }

  Future<void> _loadApps() async {
    try {
      final apps = await _daemon.getInstalledApps();
      if (!mounted) return;
      setState(() {
        _apps = apps;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _apply() async {
    final sorted = _selected.toList()..sort();
    final rules = SplitTunnelRules(
      bypass: _onlyMode ? const [] : sorted,
      only: _onlyMode ? sorted : const [],
    );
    await AppSettings.instance.setSplitTunnel(rules);
    await _daemon.setSplitTunnel(bypass: rules.bypass, only: rules.only);
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filter.isEmpty
        ? _apps
        : _apps
            .where((a) =>
                (a['label'] ?? '')
                    .toLowerCase()
                    .contains(_filter.toLowerCase()) ||
                (a['package'] ?? '')
                    .toLowerCase()
                    .contains(_filter.toLowerCase()))
            .toList();
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Split tunneling',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(
                _onlyMode
                    ? 'ONLY the selected apps use the VPN. Everything else goes direct.'
                    : 'Selected apps BYPASS the VPN (banking, local services).',
                style: const TextStyle(color: Colors.white38, fontSize: 12),
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Bypass list')),
                  ButtonSegment(value: true, label: Text('Only route')),
                ],
                selected: {_onlyMode},
                onSelectionChanged: (s) => setState(() {
                  _onlyMode = s.first;
                }),
              ),
              const SizedBox(height: 8),
              TextField(
                onChanged: (v) => setState(() => _filter = v),
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search, color: Colors.white38),
                  hintText: 'Filter apps…',
                  hintStyle: TextStyle(color: Colors.white38),
                ),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final app = filtered[i];
                          final pkg = app['package'] ?? '';
                          final checked = _selected.contains(pkg);
                          return CheckboxListTile(
                            dense: true,
                            value: checked,
                            activeColor: _cyan,
                            title: Text(app['label'] ?? pkg,
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 14)),
                            subtitle: Text(pkg,
                                style: const TextStyle(
                                    color: Colors.white24, fontSize: 11)),
                            onChanged: (v) => setState(() {
                              if (v == true) {
                                _selected.add(pkg);
                              } else {
                                _selected.remove(pkg);
                              }
                            }),
                          );
                        },
                      ),
              ),
              Row(
                children: [
                  Text('${_selected.length} selected',
                      style: const TextStyle(color: Colors.white54)),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel',
                        style: TextStyle(color: Colors.white70)),
                  ),
                  FilledButton(
                    onPressed: () async {
                      await _apply();
                      if (!mounted) return;
                      Navigator.pop(context);
                    },
                    style: FilledButton.styleFrom(backgroundColor: _cyan),
                    child: const Text('Apply',
                        style: TextStyle(color: Colors.black)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
