import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models/vpn_config.dart';
import '../native/vpn_daemon_bridge.dart';
import 'pool_fetch_isolate.dart';
import 'sources.dart';
import 'storage_service.dart';

enum PoolFetchPhase { idle, fetching, testing }

class PoolStats {
  final int totalConfigs;
  final int newConfigs;
  final int sourcesOk;
  final int sourcesFailed;
  final int tested;
  final int reachable;
  final bool cancelled;
  final String? error;

  const PoolStats({
    this.totalConfigs = 0,
    this.newConfigs = 0,
    this.sourcesOk = 0,
    this.sourcesFailed = 0,
    this.tested = 0,
    this.reachable = 0,
    this.cancelled = false,
    this.error,
  });

  @override
  String toString() => cancelled
      ? 'Refresh cancelled.'
      : error != null
          ? 'Refresh failed: $error'
          : 'Pool: $totalConfigs configs ($newConfigs new, '
              '$sourcesOk/${sourcesOk + sourcesFailed} sources OK, '
              '$tested tested, $reachable reachable)';
}

/// Top-level helpers for [compute] (pool cache JSON codec).
String _encodeConfigList(List<Map<String, dynamic>> configs) =>
    jsonEncode(configs);

List<Map<String, dynamic>> _decodeConfigList(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! List) return const [];
  return [
    for (final item in decoded)
      if (item is Map<String, dynamic>) item,
  ];
}

/// Owns the public-config pool.
///
/// All expensive work (HTTP fetch, feed parsing, dedupe, health probes)
/// runs in a background isolate (see pool_fetch_isolate.dart); this class
/// only merges results, updates the in-memory cache, and persists the last
/// good list to a single-file disk cache that is loaded instantly at
/// startup. Nothing here may block the UI thread with synchronous file
/// sweeps or FFI probes.
class FreePoolManager {
  FreePoolManager._();

  static final FreePoolManager instance = FreePoolManager._();

  final StorageService _storage = StorageService.instance;
  final _progressController = StreamController<String>.broadcast();

  Stream<String> get progress => _progressController.stream;

  PoolFetchPhase _phase = PoolFetchPhase.idle;
  PoolFetchPhase get phase => _phase;
  bool get isRefreshing => _completer != null;
  Future<PoolStats>? get currentRefresh => _completer?.future;

  List<PoolSourceDebug> lastSourceDebug = const [];
  int lastTestedCount = 0;
  int lastReachableCount = 0;
  String? lastError;

  static const int _maxStored = 300;
  static const int _maxMerged = 400;

  List<VpnConfig>? _cache;
  bool _cacheLoaded = false;
  DateTime? _lastRefresh;

  Isolate? _isolate;
  ReceivePort? _port;
  StreamSubscription<dynamic>? _portSub;
  Completer<PoolStats>? _completer;
  int _generation = 0;

  bool get isStale {
    final last = _lastRefresh;
    return last == null || DateTime.now().difference(last).inHours >= 6;
  }

  void _emit(String message) {
    if (!_progressController.isClosed) _progressController.add(message);
  }

  /// Loads the last good pool from the single-file disk cache (JSON decoded
  /// off the main isolate). Falls back to the sealed per-config files once,
  /// for installs created before the cache existed. Safe to call repeatedly.
  Future<void> loadCache() async {
    if (_cacheLoaded) return;
    _cacheLoaded = true;
    try {
      final raw = await _storage.readPoolCacheRaw();
      if (raw != null && raw.isNotEmpty) {
        final maps = await compute(_decodeConfigList, raw);
        _cache = [
          for (final map in maps)
            try {
              VpnConfig.fromJson(map)
            } catch (_) {
              null,
            },
        ].whereType<VpnConfig>().toList();
        return;
      }
    } catch (_) {
      // Fall through to the legacy per-config files.
    }
    _cache = _storage.getAllConfigs();
  }

  /// The in-memory pool. Synchronous and instant once [loadCache] has run;
  /// before that it falls back to storage (startup race only).
  List<VpnConfig> getAllConfigs() {
    final cache = _cache;
    if (cache != null) return List.of(cache);
    return _storage.getAllConfigs();
  }

  List<VpnConfig> bestConfigs({int limit = 50}) {
    final configs = getAllConfigs().where((c) => c.pingMs < 500).toList();
    configs.sort((a, b) {
      final byPing =
          (a.pingMs == 0 ? 1 << 30 : a.pingMs).compareTo(b.pingMs == 0 ? 1 << 30 : b.pingMs);
      if (byPing != 0) return byPing;
      return b.reputationScore.compareTo(a.reputationScore);
    });
    return configs.take(limit).toList();
  }

  /// Invalidates any in-memory cache (e.g. after wipeAll).
  void invalidateCache() {
    _cache = null;
    _cacheLoaded = false;
    _lastRefresh = null;
    lastSourceDebug = const [];
    lastError = null;
    lastTestedCount = 0;
    lastReachableCount = 0;
  }

  /// Cancels the in-flight refresh, if any: kills the isolate so no further
  /// main-thread work happens for the stale generation, and completes its
  /// future with a cancelled [PoolStats].
  void cancelRefresh({String reason = 'Cancelled'}) {
    final completer = _completer;
    if (completer == null) return;
    _generation++;
    _cleanupIsolate();
    _phase = PoolFetchPhase.idle;
    _completer = null;
    lastError = reason;
    _emit('Refresh cancelled.');
    if (!completer.isCompleted) {
      completer.complete(const PoolStats(cancelled: true));
    }
  }

  /// Fetches, parses, dedupes and health-tests the public pool in a
  /// background isolate. Starting a new refresh cancels the previous one.
  ///
  /// [maxPerSource] is clamped to 200; health probes are capped at 30
  /// endpoints with a 3s timeout each inside the isolate.
  Future<PoolStats> refresh({int maxPerSource = 150, bool connected = false}) async {
    if (_completer != null) {
      cancelRefresh(reason: 'Superseded by a new refresh');
    }
    final generation = ++_generation;
    final completer = Completer<PoolStats>();
    _completer = completer;
    _phase = PoolFetchPhase.fetching;
    lastError = null;
    _emit('Fetching public configs…');

    var bypassed = false;
    try {
      if (connected) {
        bypassed = await _bypassVpn(true);
      }
      await loadCache();
      final forceHttps =
          _storage.getBoolPreference('force_https', defaultValue: false);
      final existingIds = getAllConfigs().map((c) => c.id).toSet();

      final port = ReceivePort();
      _port = port;
      final isolate = await Isolate.spawn(
        poolFetchEntry,
        <String, dynamic>{
          'port': port.sendPort,
          'sources': [
            for (final s in VpnSources.enabled)
              {
                'id': s.id,
                'name': s.name,
                'url': s.url,
                'format': s.format,
              },
          ],
          'forceHttps': forceHttps,
          'maxPerSource': maxPerSource.clamp(1, 200),
          'existingIds': existingIds.toList(),
          'maxTest': 30,
          'probeTimeoutMs': 3000,
          'maxTotal': _maxStored,
        },
      );
      _isolate = isolate;

      final stats = await _awaitIsolateResult(generation, completer);
      if (generation != _generation || stats.cancelled) {
        return completer.future;
      }
      return stats;
    } catch (error) {
      if (generation == _generation) {
        lastError = error.toString();
        _emit('Refresh failed: $error');
        _finishGeneration(
          generation,
          PoolStats(totalConfigs: getAllConfigs().length, error: error.toString()),
        );
      }
      return completer.future;
    } finally {
      if (bypassed) await _bypassVpn(false);
    }
  }

  Future<PoolStats> _awaitIsolateResult(
    int generation,
    Completer<PoolStats> completer,
  ) async {
    final port = _port!;
    final done = Completer<Map<String, dynamic>>();
    _portSub = port.listen((message) {
      if (generation != _generation) return;
      if (message is! Map) return;
      switch (message['type']) {
        case 'phase':
          final phase = message['phase']?.toString();
          if (phase == 'testing') {
            _phase = PoolFetchPhase.testing;
          } else if (phase == 'fetching') {
            _phase = PoolFetchPhase.fetching;
          }
          _emit(message['message']?.toString() ?? 'Refreshing Free Pool…');
        case 'done':
          final result = message['result'];
          if (result is Map<String, dynamic> && !done.isCompleted) {
            done.complete(result);
          }
        case 'error':
          if (!done.isCompleted) {
            done.completeError(StateError(message['error']?.toString() ?? 'Pool fetch failed'));
          }
      }
    });

    Map<String, dynamic> result;
    try {
      // Race the isolate result against cancellation: cancelRefresh()
      // completes [completer] with cancelled stats, which must unblock a
      // caller awaiting refresh() even though the killed isolate will
      // never send its 'done' message.
      final raced = await Future.any<dynamic>([
        done.future,
        completer.future,
      ]);
      if (raced is! Map<String, dynamic>) {
        return completer.future;
      }
      result = raced;
    } catch (error) {
      if (generation != _generation) return completer.future;
      lastError = error.toString();
      _emit('Refresh failed: $error');
      final stats = PoolStats(
        totalConfigs: getAllConfigs().length,
        error: error.toString(),
      );
      _finishGeneration(generation, stats);
      return stats;
    }

    if (generation != _generation) return completer.future;

    final newConfigs = <VpnConfig>[
      for (final raw in (result['configs'] as List? ?? const []))
        if (raw is Map<String, dynamic>)
          try {
            VpnConfig.fromJson(raw)
          } catch (_) {
            null,
          },
    ].whereType<VpnConfig>().toList();
    lastSourceDebug = [
      for (final raw in (result['sources'] as List? ?? const []))
        if (raw is Map<String, dynamic>) PoolSourceDebug.fromJson(raw),
    ];
    lastTestedCount = (result['tested'] as num?)?.toInt() ?? 0;
    lastReachableCount = (result['reachable'] as num?)?.toInt() ?? 0;
    final sourcesOk = lastSourceDebug.where((d) => d.error == null).length;
    final sourcesFailed = lastSourceDebug.length - sourcesOk;

    // Merge: fresh tested results first, then the previous pool (deduped).
    final existing = getAllConfigs();
    final newIds = newConfigs.map((c) => c.id).toSet();
    final merged = [
      ...newConfigs,
      for (final c in existing)
        if (!newIds.contains(c.id)) c,
    ].take(_maxMerged).toList();
    _cache = merged;
    _cacheLoaded = true;

    _emit('Saving ${newConfigs.length} configs…');
    try {
      final raw = await compute(
        _encodeConfigList,
        [for (final c in merged) c.toJson()],
      );
      await _storage.writePoolCacheRaw(raw);
    } catch (_) {
      // Disk cache is best-effort; per-config sealed files follow below.
    }
    // Persist the sealed per-config copies in the background: the disk
    // cache above is what startup/connect read, so the UI can go ready now.
    unawaited(
      _storage.saveConfigsBatch(newConfigs).catchError((Object error) {
        lastError = 'Sealed pool save failed: $error';
        return 0;
      }),
    );

    if (sourcesFailed == 0) {
      _lastRefresh = DateTime.now();
    }
    final stats = PoolStats(
      totalConfigs: merged.length,
      newConfigs: newConfigs.length,
      sourcesOk: sourcesOk,
      sourcesFailed: sourcesFailed,
      tested: lastTestedCount,
      reachable: lastReachableCount,
    );
    _finishGeneration(generation, stats);
    return stats;
  }

  void _finishGeneration(int generation, PoolStats stats) {
    if (generation != _generation) return;
    _cleanupIsolate();
    _phase = PoolFetchPhase.idle;
    final completer = _completer;
    _completer = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(stats);
    }
    if (!stats.cancelled) _emit(stats.toString());
  }

  void _cleanupIsolate() {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _portSub?.cancel();
    _portSub = null;
    _port?.close();
    _port = null;
  }

  Future<bool> _bypassVpn(bool bypass) async {
    try {
      await VpnDaemonBridge.instance.setNetworkBypass(bypass);
      return true;
    } catch (_) {
      return false;
    }
  }
}
