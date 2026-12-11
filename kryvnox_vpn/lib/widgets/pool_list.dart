import 'package:flutter/material.dart';

import '../models/vpn_config.dart';
import '../services/free_pool_manager.dart';

const _cyan = Color(0xFF00E5FF);
const _pink = Color(0xFFFF2D95);

/// Filterable, ping-colored list of pool configs grouped by protocol.
///
/// Tap to select, tap selected to connect. Long-press clears selection.
class PoolListSection extends StatelessWidget {
  const PoolListSection({
    required this.groups,
    required this.selectedProtocol,
    required this.selectedConfigId,
    required this.busy,
    required this.onSelectProtocol,
    required this.onSelectConfig,
    required this.onConnect,
    required this.onClearSelection,
    super.key,
  });

  final Map<String, List<VpnConfig>> groups;
  final String? selectedProtocol;
  final String? selectedConfigId;
  final bool busy;
  final void Function(String? protocol) onSelectProtocol;
  final void Function(VpnConfig config) onSelectConfig;
  final void Function() onConnect;
  final void Function() onClearSelection;

  Color _pingColor(int pingMs) {
    if (pingMs == 0) return Colors.white54;
    if (pingMs < 100) return Colors.greenAccent;
    if (pingMs < 300) return Colors.orangeAccent;
    return Colors.redAccent;
  }

  String _pingLabel(int pingMs) => pingMs == 0 ? '— ms' : '${pingMs}ms';

  @override
  Widget build(BuildContext context) {
    if (groups.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text('No servers in the pool yet — tap Refresh public configs.',
            style: TextStyle(color: Colors.white38)),
      );
    }
    final protocols = groups.keys.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: Text('PUBLIC POOL',
              style: TextStyle(
                  color: _pink, fontSize: 12, fontWeight: FontWeight.bold)),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
               for (final p in protocols)
                 Padding(
                   padding: const EdgeInsets.only(right: 8),
                   child: ChoiceChip(
                     label: Text('${p.toUpperCase()} (${groups[p]?.length ?? 0})'),
                     selected: selectedProtocol == p,
                     selectedColor: _cyan.withValues(alpha: 0.3),
                     labelStyle: TextStyle(
                         color: selectedProtocol == p
                             ? _cyan
                             : Colors.white70,
                         fontSize: 12),
                     onSelected: (_) => onSelectProtocol(p),
                   ),
                 ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        ...groups[selectedProtocol ?? (protocols.isNotEmpty ? protocols.first : '')]
                ?.take(20)
                .map((config) {
              final selected = selectedConfigId == config.id;
              return Container(
                margin: const EdgeInsets.only(bottom: 6),
                decoration: BoxDecoration(
                  color: selected
                      ? _cyan.withValues(alpha: 0.12)
                      : Colors.white.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(10),
                  border: selected
                      ? Border.all(color: _cyan, width: 1)
                      : null,
                ),
                child: ListTile(
                  dense: true,
                  onTap: () => onSelectConfig(config),
                  onLongPress: onClearSelection,
                  title: Text(
                    config.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                  ),
                  subtitle: Text(
                    '${config.protocol.toUpperCase()} · '
                    '${config.country == '-' ? '??' : config.country.toUpperCase()}'
                    ' · rep ${config.reputationScore}',
                    style:
                        const TextStyle(color: Colors.white38, fontSize: 10),
                  ),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: _pingColor(config.pingMs)
                          .withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(_pingLabel(config.pingMs),
                        style: TextStyle(
                            fontSize: 10,
                            color: _pingColor(config.pingMs))),
                  ),
                ),
              );
            }) ??
            const <Widget>[],
        if ((groups[selectedProtocol] ?? const <VpnConfig>[])
            .where((c) => c.pingMs == 0 || c.pingMs < 500)
            .isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FilledButton(
              onPressed: busy ? null : onConnect,
              style: FilledButton.styleFrom(
                backgroundColor: selectedConfigId != null
                    ? _cyan
                    : Colors.white24,
              ),
              child: Text(
                selectedConfigId != null
                    ? 'Connect Selected VPN'
                    : 'Auto-pick best server',
                style: TextStyle(
                    color: selectedConfigId != null
                        ? Colors.black
                        : Colors.white54),
              ),
            ),
          ),
        const SizedBox(height: 4),
        Text(
          '${FreePoolManager.instance.getAllConfigs().length} configs cached · '
          'ping measured via Rust prober',
          style: const TextStyle(color: Colors.white24, fontSize: 10),
        ),
      ],
    );
  }
}
