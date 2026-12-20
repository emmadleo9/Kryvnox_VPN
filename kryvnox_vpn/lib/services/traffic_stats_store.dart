import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Durable traffic accounting: daily and monthly totals persisted to disk.
///
/// The Android backend reports cumulative per-boot counters; this store adds
/// deltas onto the current day/month buckets and survives process restarts.
/// Files live in app support dir, one JSON per month:
///   traffic_2026-12.json  {"2026-12-08": {"rx": ..., "tx": ...}}
class TrafficStatsStore {
  TrafficStatsStore._();
  static final TrafficStatsStore instance = TrafficStatsStore._();

  Directory? _dir;
  /// Cumulative counters last observed from the tunnel (to compute deltas).
  int? _lastRx;
  int? _lastTx;

  /// Deltas accumulated in memory; flushed to disk at most every 30s so the
  /// 1-second sampling loop does not rewrite the JSON file every sample.
  int _pendingRx = 0;
  int _pendingTx = 0;
  String? _pendingDayKey;
  DateTime? _lastFlushAt;
  Future<void> _flushChain = Future.value();
  static const _flushInterval = Duration(seconds: 30);

  /// In-memory mirror of today's persisted totals (+ [_pendingRx]/[tx]) so
  /// the dashboard can read them synchronously without re-reading the file
  /// on every rebuild.
  String _todayKey = '';
  int _todayRx = 0;
  int _todayTx = 0;
  ({int rx, int tx}) get todayCached => _todayKey == _dayKey(DateTime.now())
      ? (rx: _todayRx + _pendingRx, tx: _todayTx + _pendingTx)
      : (rx: _pendingRx, tx: _pendingTx);

  static String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Keep this many month files; older ones are deleted at init.
  static const _maxMonthFiles = 12;

  Future<void> init() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/traffic');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    _dir = dir;
    _pruneOldMonths(dir);
    final now = DateTime.now();
    _todayKey = _dayKey(now);
    try {
      final t = await _totalsFor(now);
      _todayRx = t.$1;
      _todayTx = t.$2;
    } catch (_) {}
  }

  /// Keeps only the newest [_maxMonthFiles] traffic_*.json files.
  void _pruneOldMonths(Directory dir) {
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) =>
              f.uri.pathSegments.last.startsWith('traffic_') &&
              f.uri.pathSegments.last.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path)); // yyyy-mm sorts lexically
      while (files.length > _maxMonthFiles) {
        final oldest = files.removeAt(0);
        try {
          oldest.deleteSync();
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Feeds a cumulative counter sample; records the delta into today's
  /// bucket. Safe to call frequently: deltas accumulate in memory and are
  /// flushed to disk at most every [_flushInterval].
  Future<void> record(int cumulativeRx, int cumulativeTx) async {
    final lastRx = _lastRx;
    final lastTx = _lastTx;
    _lastRx = cumulativeRx;
    _lastTx = cumulativeTx;
    if (lastRx == null || lastTx == null) return; // first sample: baseline
    final dRx = cumulativeRx - lastRx;
    final dTx = cumulativeTx - lastTx;
    if (dRx < 0 || dTx < 0) return; // counter reset (reboot/new tunnel) — skip
    if (dRx == 0 && dTx == 0) return;
    final now = DateTime.now();
    final dayKey = _dayKey(now);
    if (_todayKey != dayKey) {
      await _flushPending();
      _todayKey = dayKey;
      _todayRx = 0;
      _todayTx = 0;
      try {
        final t = await _totalsFor(now);
        _todayRx = t.$1;
        _todayTx = t.$2;
      } catch (_) {}
    }
    _pendingRx += dRx;
    _pendingTx += dTx;
    _pendingDayKey ??= dayKey;
    final lastFlush = _lastFlushAt;
    if (lastFlush == null || now.difference(lastFlush) >= _flushInterval) {
      await _flushPending();
    }
  }

  /// Flushes any buffered traffic deltas to disk immediately (safe to call
  /// concurrently; writes are serialized).
  Future<void> flush() => _flushPending();

  Future<void> _flushPending() {
    if (_pendingRx == 0 && _pendingTx == 0) return _flushChain;
    final rx = _pendingRx;
    final tx = _pendingTx;
    final dayKey = _pendingDayKey ?? _dayKey(DateTime.now());
    _pendingRx = 0;
    _pendingTx = 0;
    _pendingDayKey = null;
    _lastFlushAt = DateTime.now();
    if (dayKey == _todayKey) {
      _todayRx += rx;
      _todayTx += tx;
    }
    _flushChain = _flushChain.then((_) async {
      await _add(rx, tx, dayKey: dayKey);
    });
    return _flushChain;
  }

  Future<void> _add(int rx, int tx, {String? dayKey}) async {
    final dir = _dir;
    if (dir == null) return;
    final now = DateTime.now();
    dayKey ??= _dayKey(now);
    final monthKey = dayKey.substring(0, 7);
    final file = File('${dir.path}/traffic_$monthKey.json');
    try {
      Map<String, dynamic> data = {};
      if (await file.exists()) {
        data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      }
      final day = (data[dayKey] as Map<String, dynamic>?) ?? {};
      data[dayKey] = {
        'rx': (int.tryParse('${day['rx']}') ?? 0) + rx,
        'tx': (int.tryParse('${day['tx']}') ?? 0) + tx,
      };
      await file.writeAsString(jsonEncode(data), flush: true);
    } catch (_) {}
  }

  /// Totals for the current calendar day.
  Future<(int, int)> todayTotals() async {
    await _flushPending();
    return _totalsFor(DateTime.now());
  }

  /// Totals for the current calendar month.
  Future<(int, int)> monthTotals() async {
    await _flushPending();
    final dir = _dir;
    if (dir == null) return (0, 0);
    final now = DateTime.now();
    final monthKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final file = File('${dir.path}/traffic_$monthKey.json');
    if (!await file.exists()) return (0, 0);
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      var rx = 0;
      var tx = 0;
      for (final day in data.values) {
        if (day is Map<String, dynamic>) {
          rx += int.tryParse('${day['rx']}') ?? 0;
          tx += int.tryParse('${day['tx']}') ?? 0;
        }
      }
      return (rx, tx);
    } catch (_) {
      return (0, 0);
    }
  }

  Future<(int, int)> _totalsFor(DateTime date) async {
    final dir = _dir;
    if (dir == null) return (0, 0);
    final monthKey =
        '${date.year}-${date.month.toString().padLeft(2, '0')}';
    final dayKey =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    final file = File('${dir.path}/traffic_$monthKey.json');
    if (!await file.exists()) return (0, 0);
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final day = data[dayKey] as Map<String, dynamic>?;
      return (
        int.tryParse('${day?['rx']}') ?? 0,
        int.tryParse('${day?['tx']}') ?? 0,
      );
    } catch (_) {
      return (0, 0);
    }
  }
}
