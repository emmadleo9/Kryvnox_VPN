import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../models/vpn_config.dart';
import 'free_pool_scraper.dart';
import 'sources.dart';

/// Runs the whole public-pool pipeline (HTTP fetch, parse, dedupe and a
/// bounded health test) inside a background isolate so the UI thread never
/// blocks on network I/O, regex/base64 parsing of multi-MB feeds, or
/// thousands of synchronous storage writes.
///
/// Protocol (plain sendable maps only, no Flutter/StorageService access):
///   in : {port, sources, forceHttps, maxPerSource, existingIds,
///         maxTest, probeTimeoutMs, maxTotal}
///   out: {type: 'phase', phase: 'fetching'|'testing', message}
///        {type: 'done', result: {configs, sources, tested, reachable}}
///        {type: 'error', error}
class PoolSourceDebug {
  final String id;
  final String name;
  final String url;
  final int fetched;
  final int parsed;
  final String? error;

  const PoolSourceDebug({
    required this.id,
    required this.name,
    required this.url,
    this.fetched = 0,
    this.parsed = 0,
    this.error,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'fetched': fetched,
        'parsed': parsed,
        'error': error,
      };

  factory PoolSourceDebug.fromJson(Map<String, dynamic> json) =>
      PoolSourceDebug(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? '',
        url: json['url']?.toString() ?? '',
        fetched: (json['fetched'] as num?)?.toInt() ?? 0,
        parsed: (json['parsed'] as num?)?.toInt() ?? 0,
        error: json['error']?.toString(),
      );
}

class _SourceResult {
  final VpnSource source;
  final List<VpnConfig> configs;
  final String? error;
  _SourceResult(this.source, this.configs, this.error);
}

/// Isolate entry point. Must stay top-level and self-contained: it may not
/// touch Flutter bindings, StorageService, or CryptoService (their handles
/// are null outside the main isolate).
void poolFetchEntry(Map<String, dynamic> message) {
  unawaited(_runPoolFetch(message));
}

Future<void> _runPoolFetch(Map<String, dynamic> message) async {
  final port = message['port'] as SendPort;
  try {
    final forceHttps = message['forceHttps'] == true;
    final maxPerSource = (message['maxPerSource'] as num?)?.toInt() ?? 150;
    final maxTest = (message['maxTest'] as num?)?.toInt() ?? 30;
    final probeTimeoutMs =
        (message['probeTimeoutMs'] as num?)?.toInt() ?? 3000;
    final maxTotal = (message['maxTotal'] as num?)?.toInt() ?? 300;
    final existingIds = <String>{
      for (final id in (message['existingIds'] as List? ?? const []))
        id.toString(),
    };
    final specs = <VpnSource>[
      for (final raw in (message['sources'] as List? ?? const []))
        if (raw is Map)
          VpnSource(
            id: raw['id']?.toString() ?? '',
            name: raw['name']?.toString() ?? '',
            url: raw['url']?.toString() ?? '',
            format: raw['format']?.toString() ?? 'plain_links',
          ),
    ];

    port.send({
      'type': 'phase',
      'phase': 'fetching',
      'message': 'Fetching public configs from ${specs.length} sources…',
    });

    // ---- Fetch + parse all sources concurrently (15s timeout per source,
    // enforced inside FreePoolScraper.scrapeSource). ----
    final results = await Future.wait([
      for (final source in specs) _fetchSource(source, forceHttps, maxPerSource),
    ]);

    // ---- Dedupe against the existing pool and within the new batch. ----
    final seenRaw = <String>{};
    final deduped = <VpnConfig>[];
    final debug = <PoolSourceDebug>[];
    for (final result in results) {
      debug.add(PoolSourceDebug(
        id: result.source.id,
        name: result.source.name,
        url: result.source.url,
        fetched: result.configs.length,
        parsed: result.configs.length,
        error: result.error,
      ));
      for (final config in result.configs) {
        if (existingIds.contains(config.id)) continue;
        if (!seenRaw.add(config.rawConfig)) continue;
        deduped.add(config);
      }
    }

    // ---- Bounded health test: at most [maxTest] TCP endpoints, 3s each,
    // all concurrent. UDP endpoints (WireGuard, OpenVPN-UDP) are never
    // TCP-probed and never dropped for that reason. ----
    port.send({
      'type': 'phase',
      'phase': 'testing',
      'message': 'Testing up to $maxTest endpoints…',
    });
    final candidates = _selectProbeCandidates(deduped, maxTest);
    final pingById = await _probeCandidates(
      candidates,
      Duration(milliseconds: probeTimeoutMs),
    );

    final reachable = <VpnConfig>[];
    final untested = <VpnConfig>[];
    for (final config in deduped) {
      final ping = pingById[config.id];
      if (ping == null) {
        untested.add(config);
      } else if (ping > 0) {
        config.pingMs = ping;
        if (ping < 250) config.reputationScore += 15;
        reachable.add(config);
      }
      // ping == -1: tested and unreachable over TCP -> dropped.
    }
    reachable.sort((a, b) => a.pingMs.compareTo(b.pingMs));
    untested.sort((a, b) {
      final byPing = (a.pingMs == 0 ? 1 << 30 : a.pingMs)
          .compareTo(b.pingMs == 0 ? 1 << 30 : b.pingMs);
      if (byPing != 0) return byPing;
      return b.reputationScore.compareTo(a.reputationScore);
    });

    // Reachable (TCP-verified) first; the untested tail is interleaved
    // round-robin across protocols so high-volume feeds cannot crowd
    // low-volume ones (e.g. WireGuard) out of the kept pool.
    final untestedByProtocol = <String, List<VpnConfig>>{};
    for (final c in untested) {
      untestedByProtocol
          .putIfAbsent(c.protocol.toLowerCase(), () => [])
          .add(c);
    }
    final queues = untestedByProtocol.values.toList();
    final positions = List<int>.filled(queues.length, 0);
    final interleavedUntested = <VpnConfig>[];
    var progressed = true;
    while (progressed) {
      progressed = false;
      for (var i = 0; i < queues.length; i++) {
        if (positions[i] >= queues[i].length) continue;
        interleavedUntested.add(queues[i][positions[i]++]);
        progressed = true;
      }
    }
    final kept = [...reachable, ...interleavedUntested].take(maxTotal).toList();

    port.send({
      'type': 'done',
      'result': {
        'configs': [for (final c in kept) c.toJson()],
        'sources': [for (final d in debug) d.toJson()],
        'tested': pingById.length,
        'reachable': reachable.length,
      },
    });
  } catch (error) {
    port.send({'type': 'error', 'error': error.toString()});
  }
}

Future<_SourceResult> _fetchSource(
  VpnSource source,
  bool forceHttps,
  int maxPerSource,
) async {
  if (forceHttps && !source.url.toLowerCase().startsWith('https://')) {
    return _SourceResult(source, const [], 'Skipped: Force HTTPS is on');
  }
  final scraper = FreePoolScraper();
  try {
    final result = await scraper.scrapeSource(source, maxPerSource: maxPerSource);
    return _SourceResult(source, result.configs, result.error);
  } catch (error) {
    return _SourceResult(source, const [], error.toString());
  } finally {
    scraper.dispose();
  }
}

/// Picks up to [maxTest] TCP-probeable configs, round-robin across protocols
/// so entry/middle/exit roles all get latency data. UDP-only configs are
/// deliberately excluded (a TCP connect would always fail for them).
List<VpnConfig> _selectProbeCandidates(List<VpnConfig> configs, int maxTest) {
  final byProtocol = <String, List<VpnConfig>>{};
  for (final config in configs) {
    if (!_isTcpProbeable(config)) continue;
    byProtocol.putIfAbsent(config.protocol, () => []).add(config);
  }
  for (final group in byProtocol.values) {
    group.sort((a, b) {
      final byPing = (a.pingMs == 0 ? 1 << 30 : a.pingMs)
          .compareTo(b.pingMs == 0 ? 1 << 30 : b.pingMs);
      if (byPing != 0) return byPing;
      return b.reputationScore.compareTo(a.reputationScore);
    });
  }
  final protocols = byProtocol.keys.toList()..sort();
  final selected = <VpnConfig>[];
  var round = 0;
  while (selected.length < maxTest) {
    var added = false;
    for (final protocol in protocols) {
      final group = byProtocol[protocol]!;
      if (round < group.length) {
        selected.add(group[round]);
        added = true;
        if (selected.length >= maxTest) break;
      }
    }
    if (!added) break;
    round++;
  }
  return selected;
}

bool _isTcpProbeable(VpnConfig config) {
  final endpoint = _endpointFor(config);
  return endpoint != null && endpoint.proto != 'udp';
}

/// Concurrent TCP-connect latency probe. Returns id -> pingMs, or -1 when
/// the endpoint did not answer within [timeout].
Future<Map<String, int>> _probeCandidates(
  List<VpnConfig> candidates,
  Duration timeout,
) async {
  if (candidates.isEmpty) return const {};
  final entries = await Future.wait([
    for (final config in candidates) _probeOne(config, timeout),
  ]);
  return {
    for (final entry in entries)
      if (entry != null) entry.key: entry.value,
  };
}

Future<MapEntry<String, int>?> _probeOne(
  VpnConfig config,
  Duration timeout,
) async {
  final endpoint = _endpointFor(config);
  if (endpoint == null) return null;
  final stopwatch = Stopwatch()..start();
  Socket? socket;
  try {
    socket = await Socket.connect(endpoint.host, endpoint.port)
        .timeout(timeout);
    return MapEntry(config.id, stopwatch.elapsedMilliseconds.clamp(1, 60000));
  } catch (_) {
    return MapEntry(config.id, -1);
  } finally {
    socket?.destroy();
  }
}

class _Endpoint {
  final String host;
  final int port;
  final String proto;
  const _Endpoint(this.host, this.port, this.proto);
}

/// Extracts host/port/proto for a config. Mirrors the endpoint logic the
/// manager previously used for the Rust prober (kept local so this file has
/// no dependency on main-isolate services).
_Endpoint? _endpointFor(VpnConfig config) {
  final raw = config.rawConfig.trim();
  final protocol = config.protocol.toLowerCase();
  if (protocol == 'wireguard' || protocol == 'amneziawg') {
    String? endpoint;
    var proto = 'udp';
    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.toLowerCase().startsWith('endpoint')) {
        endpoint = trimmed.substring(trimmed.indexOf('=') + 1).trim();
      } else if (trimmed.toLowerCase().startsWith('proto')) {
        proto = trimmed.substring(trimmed.indexOf('=') + 1).trim().toLowerCase();
      }
    }
    if (endpoint == null) return null;
    final uri = Uri.tryParse('wg://$endpoint');
    if (uri == null || uri.host.isEmpty || uri.port == 0) return null;
    return _Endpoint(uri.host, uri.port, proto);
  }
  if (protocol == 'openvpn') {
    String? host;
    var port = 1194;
    var proto = 'udp';
    for (final line in raw.split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length >= 3 && parts[0] == 'remote') {
        host = parts[1];
        port = int.tryParse(parts[2]) ?? port;
      } else if (parts.length >= 2 && parts[0] == 'proto') {
        proto = parts[1].toLowerCase();
      }
    }
    if (host == null || host.isEmpty) return null;
    return _Endpoint(host, port, proto);
  }
  final uri = Uri.tryParse(raw);
  if (uri == null || uri.host.isEmpty || uri.port == 0) return null;
  return _Endpoint(uri.host, uri.port, 'tcp');
}
