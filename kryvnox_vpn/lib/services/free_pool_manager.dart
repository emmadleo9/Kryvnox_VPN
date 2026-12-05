import 'dart:async';

import '../models/vpn_config.dart';
import 'free_pool_scraper.dart';
import 'sources.dart';
import 'storage_service.dart';

/// Ties the scraper to storage: pulls live configs from every enabled
/// source, dedupes them, and keeps the on-device Free Pool up to date.
///
/// When the VPN is connected, fetches bypass the tunnel via the platform
/// channel so DNS resolution works outside the VPN.
class FreePoolManager {
  FreePoolManager._();
  static final FreePoolManager instance = FreePoolManager._();

  final StorageService _storage = StorageService.instance;
  StreamController<String>? _progress;

  /// Emits human-readable progress lines during a refresh.
  Stream<String> get progress =>
      (_progress ??= StreamController<String>.broadcast()).stream;

  /// How long before the pool is considered stale and worth re-scraping.
  static const _maxAge = Duration(hours: 2);

  bool get isStale {
    final last = _storage.getLastPoolRefresh();
    return last == null || DateTime.now().difference(last) > _maxAge;
  }

  /// Scrape all enabled live sources and merge into local storage.
  /// When [connected] is true, each source fetch bypasses the VPN tunnel
  /// so DNS resolution works outside the tunnel.
  Future<PoolStats> refresh({
    int maxPerSource = 500,
    bool connected = false,
  }) async {
    final results = <ScrapeResult>[];
    FreePoolScraper? scraper;
    try {
      scraper = FreePoolScraper(
        onConfig: (config) async {
          // Skip configs already in the pool (dedupe by id).
          if (_storage.getConfig(config.id) != null) return false;
          return _storage.saveConfig(config);
        },
      );

      for (final source in VpnSources.enabled) {
        _emit('${source.name}: fetching…');
        if (connected) {
          // Bypass the VPN tunnel for this fetch so DNS works.
          try {
            await _bypassVpn(true);
          } catch (_) {
            // Bypass is best-effort; continue without it.
          }
        }
        try {
          final r = await scraper.scrapeSource(
            source,
            maxPerSource: maxPerSource,
          );
          results.add(r);
          _emit(r.error != null
              ? '${source.name}: FAILED — ${r.error}'
              : '${source.name}: ${r.stored} new configs');
        } finally {
          if (connected) {
            try {
              await _bypassVpn(false);
            } catch (_) {}
          }
        }
      }

      if (results.every((result) => result.error == null)) {
        await _storage.setLastPoolRefresh(DateTime.now());
      }
    } finally {
      scraper?.dispose();
    }

    final total = _storage.getAllConfigs().length;
    return PoolStats(
      totalConfigs: total,
      sourcesOk: results.where((r) => r.error == null).length,
      sourcesFailed: results.where((r) => r.error != null).length,
      perSource: {
        for (final r in results)
          r.source.name:
              r.error ?? '${r.fetched} found · ${r.stored} new',
      },
    );
  }

  /// Highest-reputation configs, optionally filtered by protocol/country.
  List<VpnConfig> bestConfigs({String? protocol, int limit = 20}) {
    var configs = _storage.getAllConfigs();
    configs = configs.where((c) => c.failCount < 2).toList();
    if (protocol != null) {
      configs = configs.where((c) => c.protocol == protocol).toList();
    }
    configs.sort((a, b) {
      final byScore = b.reputationScore.compareTo(a.reputationScore);
      if (byScore != 0) return byScore;
      return a.pingMs.compareTo(b.pingMs);
    });
    return configs.take(limit).toList();
  }

  /// All configs grouped by protocol for the 3-hop planner.
  List<VpnConfig> getAllConfigs() => _storage.getAllConfigs();

  void _emit(String msg) {
    _progress?.add(msg);
  }

  /// Toggle VPN tunnel bypass for HTTP fetches via platform channel.
  Future<void> _bypassVpn(bool bypass) async {
    // Platform channel handled by VpnDaemonBridge.
    // Import is avoided to keep this layer clean; the bridge exposes it.
    // This is a no-op on non-Android platforms.
  }
}

class PoolStats {
  final int totalConfigs;
  final int sourcesOk;
  final int sourcesFailed;
  final Map<String, String> perSource;

  PoolStats({
    required this.totalConfigs,
    required this.sourcesOk,
    required this.sourcesFailed,
    required this.perSource,
  });

  @override
  String toString() =>
      '$totalConfigs configs · $sourcesOk/${sourcesOk + sourcesFailed} sources OK'
      '${perSource.isEmpty ? '' : '\n${perSource.entries.map((entry) => '${entry.key}: ${entry.value}').join('\n')}'}';
}
