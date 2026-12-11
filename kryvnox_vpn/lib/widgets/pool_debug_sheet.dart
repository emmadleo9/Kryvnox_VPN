// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../services/free_pool_manager.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Debug view for the public-pool pipeline: per-source URL, fetched/parsed
/// counts, errors, and health-test totals from the last refresh.
class PoolDebugSheet extends StatelessWidget {
  const PoolDebugSheet({required this.manager, super.key});

  final FreePoolManager manager;

  static void show(BuildContext context, FreePoolManager manager) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _dark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => PoolDebugSheet(manager: manager),
    );
  }

  @override
  Widget build(BuildContext context) {
    final debug = manager.lastSourceDebug;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.7,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Pool debug',
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: _cyan)),
                const SizedBox(height: 12),
                _row('Phase', manager.phase.name),
                _row('Refreshing', manager.isRefreshing ? 'yes' : 'no'),
                _row('Configs cached', '${manager.getAllConfigs().length}'),
                _row('Health-tested', '${manager.lastTestedCount}'),
                _row('Reachable', '${manager.lastReachableCount}'),
                _row('Pool stale', manager.isStale ? 'yes' : 'no'),
                if (manager.lastError != null)
                  _row('Last error', manager.lastError!),
                const SizedBox(height: 16),
                const Text('Sources',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
                const SizedBox(height: 8),
                if (debug.isEmpty)
                  const Text('No refresh yet this session.',
                      style: TextStyle(color: Colors.white38))
                else
                  for (final source in debug) ...[
                    Text(source.name,
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                    const SizedBox(height: 2),
                    Text(source.url,
                        style: const TextStyle(
                            fontSize: 10, color: Colors.white38)),
                    Text(
                      source.error != null
                          ? 'ERROR: ${source.error}'
                          : 'fetched ${source.fetched} · parsed ${source.parsed}',
                      style: TextStyle(
                          fontSize: 11,
                          color: source.error != null
                              ? Colors.redAccent
                              : Colors.white70),
                    ),
                    const SizedBox(height: 10),
                  ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 130,
              child: Text(label,
                  style: const TextStyle(fontSize: 12, color: Colors.white38)),
            ),
            Expanded(
              child: Text(value,
                  style: const TextStyle(fontSize: 12, color: Colors.white)),
            ),
          ],
        ),
      );
}
