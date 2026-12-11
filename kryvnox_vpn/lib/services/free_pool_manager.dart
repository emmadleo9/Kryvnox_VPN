import 'dart:async';

import '../models/vpn_config.dart';
import '../native/kryvnox_core_ffi.dart';
import '../native/vpn_daemon_bridge.dart';
import 'free_pool_scraper.dart';
import 'sources.dart';
import 'storage_service.dart';

/// Ties the scraper to storage: pulls live configs from every enabled
/// source concurrently, probes live latency in Rust when available,
/// dedupes them, and keeps the on-device Free Pool up to date.
class FreePoolManager {
  FreePoolManager._();
  static final FreePoolManager instance = FreePoolManager._();

  final StorageService _storage = StorageService.instance;
  final VpnDaemonBridge _daemon = VpnDaemonBridge();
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

  /// Scrape all enabled live sources concurrently and merge into local storage.
  Future<PoolStats> refresh({
    int maxPerSource = 500,
    bool connected = false,
  }) async {
    final existingIds = _storage.getAllConfigs().map((c) => c.id).toSet();
    final collected = <String, VpnConfig>{};
    final perSourceCounts = <String, int>{};
    final results = <ScrapeResult>[];
    FreePoolScraper? scraper;

    try {
      scraper = FreePoolScraper();
      _emit('Fetching ${VpnSources.enabled.length} public sources…');

      if (connected) {
        try {
          await _bypassVpn(true);
        } catch (_) {}
      }

      try {
        final forceHttps = StorageService.instance
            .getBoolPreference('force_https', defaultValue: false);
        final rawResults = await Future.wait(
          VpnSources.enabled.where((source) {
            if (forceHttps && !source.url.startsWith('https://')) {
              _emit('${source.name}: SKIPPED — non-HTTPS source');
              return false;
            }
            return true;
          }).map((source) async {
            final r = await scraper!.scrapeSource(
              source,
              maxPerSource: maxPerSource,
            );
            _emit(r.error != null
                ? '${source.name}: FAILED — ${r.error}'
                : '${source.name}: ${r.fetched} configs fetched');
            return r;
          }),
        );

        for (final r in rawResults) {
          var newForSource = 0;
          for (final c in r.configs) {
            if (existingIds.contains(c.id) || collected.containsKey(c.id)) {
              continue;
            }
            collected[c.id] = c;
            newForSource++;
          }
          perSourceCounts[r.source.name] = newForSource;
          results.add(ScrapeResult(
            r.source,
            fetched: r.fetched,
            stored: newForSource,
            error: r.error,
          ));
        }
      } finally {
        if (connected) {
          try {
            await _bypassVpn(false);
          } catch (_) {}
        }
      }

      var toStore = collected.values.toList();

      // Measure real TCP latency in Rust (Tokio) across discovered servers.
      if (toStore.isNotEmpty && KryvnoxCoreFfi.instance.isAvailable) {
        _emit('Probing ${toStore.length} servers in native Tokio engine…');
        final targets = <Map<String, dynamic>>[];
        for (final c in toStore) {
          final ep = FreePoolScraper.extractHostPort(c);
          if (ep != null) {
            targets.add({'id': c.id, 'host': ep.$1, 'port': ep.$2});
          }
        }
        if (targets.isNotEmpty) {
          final pings = KryvnoxCoreFfi.instance.probeEndpoints(
            targets,
            timeoutMs: 1200,
            concurrency: 96,
          );
          if (pings.isNotEmpty) {
            final filtered = <VpnConfig>[];
             for (final c in toStore) {
               final measured = pings[c.id];
               if (measured == null || measured == 0) {
                 filtered.add(c); // kept — not probed or unknown
               } else if (measured > 0) {
                 c.pingMs = measured;
                 if (measured < 250) {
                   c.reputationScore = (c.reputationScore + 15).clamp(0, 100);
                 }
                 filtered.add(c);
               }
               // Dead endpoints (measured < 0) are dropped before storing.
             }
            if (filtered.isNotEmpty) {
              toStore = filtered;
            }
          }
        }

        // Throughput sample on the fastest reachable servers only — a full
        // TLS GET for every scraped endpoint would take minutes. Cap at 24
        // probes to keep the refresh bounded.
        final speedCandidates = toStore
            .where((c) => c.pingMs > 0 && c.pingMs < 400)
            .take(24)
            .map((c) {
          final ep = FreePoolScraper.extractHostPort(c)!;
          return {
            'id': c.id,
            'host': ep.$1,
            'port': ep.$2,
            'path': '/speedtest/10MB',
          };
        }).toList();
        if (speedCandidates.isNotEmpty) {
          _emit('Measuring throughput on ${speedCandidates.length} fast servers…');
          try {
            final speeds = await KryvnoxCoreFfi.instance
                .probeSpeed(speedCandidates, timeoutMs: 6000);
            for (final c in toStore) {
              final mbps = speeds[c.id];
              if (mbps != null && mbps >= 0) {
                c.speedMbps = mbps;
              }
            }
          } catch (_) {
            // Speed probing is best-effort; ping data is already stored.
          }
        }
      }

      if (toStore.isNotEmpty) {
        _emit('Saving ${toStore.length} encrypted configs…');
        await _storage.saveConfigsBatch(toStore);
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
          r.source.name: r.error ?? '${r.fetched} found · ${r.stored} new',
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

  Future<void> _bypassVpn(bool bypass) async {
    await _daemon.setNetworkBypass(bypass);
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
