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

  /// Keep this many month files; older ones are deleted at init.
  static const _maxMonthFiles = 12;

  Future<void> init() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/traffic');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    _dir = dir;
    _pruneOldMonths(dir);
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
  /// bucket. Safe to call frequently (writes are debounced to minute
  /// boundaries via [flush] being called by the sampling loop).
  Future<void> record(int cumulativeRx, int cumulativeTx) async {
    final lastRx = _lastRx;
    final lastTx = _lastTx;
    _lastRx = cumulativeRx;
    _lastTx = cumulativeTx;
    if (lastRx == null || lastTx == null) return; // first sample: baseline
    final dRx = cumulativeRx - lastRx;
    final dTx = cumulativeTx - lastTx;
    if (dRx <= 0 && dTx <= 0) return;
    if (dRx < 0 || dTx < 0) return; // counter reset (reboot) — skip
    await _add(dRx, dTx);
  }

  Future<void> _add(int rx, int tx) async {
    final dir = _dir;
    if (dir == null) return;
    final now = DateTime.now();
    final monthKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final dayKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final file = File('${dir.path}/traffic_$monthKey.json');
    try {
      Map<String, dynamic> data = {};
      if (file.existsSync()) {
        data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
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
  Future<(int, int)> todayTotals() => _totalsFor(DateTime.now());

  /// Totals for the current calendar month.
  Future<(int, int)> monthTotals() async {
    final dir = _dir;
    if (dir == null) return (0, 0);
    final now = DateTime.now();
    final monthKey =
        '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final file = File('${dir.path}/traffic_$monthKey.json');
    if (!file.existsSync()) return (0, 0);
    try {
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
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
    if (!file.existsSync()) return (0, 0);
    try {
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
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
