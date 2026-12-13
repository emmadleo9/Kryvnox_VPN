import 'dart:convert';
import 'dart:io';

const warpPublicKey = 'bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=';

class Parsed {
  final String priv;
  final String host;
  final int port;
  final Map<String, String> query;
  final String source;
  Parsed(this.priv, this.host, this.port, this.query, this.source);
  bool get hasReserved => (query['reserved'] ?? '').isNotEmpty;
  bool get hasWnoise => (query['wnoise'] ?? '').isNotEmpty;
  List<int> get reservedNums => (query['reserved'] ?? '')
      .split(',')
      .map((s) => int.tryParse(s.trim()) ?? 0)
      .toList();
  String get endpoint => '$host:$port';
}

Parsed? parseLine(String line, String source) {
  final text = line.trim();
  final schemeEnd = text.indexOf('://');
  if (schemeEnd <= 0) return null;
  final scheme = text.substring(0, schemeEnd).toLowerCase();
  if (!{'wireguard', 'wg', 'awg', 'amneziawg'}.contains(scheme)) return null;
  var rest = text.substring(schemeEnd + 3);
  final hash = rest.indexOf('#');
  if (hash >= 0) rest = rest.substring(0, hash);
  final qIndex = rest.indexOf('?');
  final authority = qIndex >= 0 ? rest.substring(0, qIndex) : rest;
  final qStr = qIndex >= 0 ? rest.substring(qIndex + 1) : '';
  final query = <String, String>{};
  if (qStr.isNotEmpty) {
    String dec(String s) {
      try {
        return Uri.decodeComponent(s);
      } catch (_) {
        return s;
      }
    }

    for (final pair in qStr.split('&')) {
      final eq = pair.indexOf('=');
      if (eq <= 0) continue;
      query[dec(pair.substring(0, eq)).toLowerCase()] =
          dec(pair.substring(eq + 1));
    }
  }
  final at = authority.lastIndexOf('@');
  if (at < 0) return null;
  String priv = authority.substring(0, at);
  try {
    priv = Uri.decodeComponent(priv);
  } catch (_) {}
  final hostPort = authority.substring(at + 1);
  String host;
  int port = 51820;
  if (hostPort.startsWith('[')) {
    final close = hostPort.indexOf(']');
    if (close < 0) return null;
    host = hostPort.substring(1, close);
    final tail = hostPort.substring(close + 1);
    if (tail.startsWith(':')) port = int.tryParse(tail.substring(1)) ?? 51820;
  } else {
    final colon = hostPort.lastIndexOf(':');
    final maybePort =
        colon > 0 ? int.tryParse(hostPort.substring(colon + 1)) : null;
    if (maybePort != null && hostPort.split(':').length == 2) {
      host = hostPort.substring(0, colon);
      port = maybePort;
    } else {
      host = hostPort;
    }
  }
  if (host.isEmpty || priv.isEmpty) return null;
  return Parsed(priv, host, port, query, source);
}

Map<String, dynamic> buildConfig(Parsed p, {required bool withReserved}) {
  final publicKey = (p.query['publickey'] ?? '').isNotEmpty
      ? p.query['publickey']!
      : warpPublicKey;
  final address = (p.query['address'] ?? '').isNotEmpty
      ? p.query['address']!
      : '172.16.0.2/32';
  final peer = <String, dynamic>{
    'address': p.host,
    'port': p.port,
    'public_key': publicKey,
    'allowed_ips': ['0.0.0.0/0', '::/0'],
    if (withReserved && p.hasReserved) 'reserved': p.reservedNums,
  };
  final keepalive = int.tryParse(p.query['keepalive'] ?? '');
  if (keepalive != null && keepalive > 0) {
    peer['persistent_keepalive_interval'] = keepalive;
  }
  return {
    'log': {'level': 'warn'},
    'dns': {
      'servers': [
        {
          'type': 'https',
          'tag': 'secure-dns',
          'server': '1.1.1.1',
          'path': '/dns-query',
        }
      ],
      'final': 'secure-dns',
      'strategy': 'prefer_ipv4',
    },
    'inbounds': [
      {
        'type': 'socks',
        'tag': 'in',
        'listen': '127.0.0.1',
        'listen_port': 1080,
      }
    ],
    'endpoints': [
      {
        'type': 'wireguard',
        'tag': 'hop-1',
        'address': address.split(',').map((s) => s.trim()).toList(),
        'private_key': p.priv,
        'mtu': 1280,
        'peers': [peer],
      },
    ],
    'outbounds': [
      {'type': 'direct', 'tag': 'direct'},
    ],
    'route': {'final': 'hop-1'},
  };
}

Future<void> main(List<String> args) async {
  final feedsDir = args[0];
  final outDir = Directory(args[1]);
  await outDir.create(recursive: true);
  final all = <Parsed>[];
  for (final f in Directory(feedsDir).listSync()) {
    if (f is! File || !f.path.endsWith('.txt')) continue;
    final source = f.uri.pathSegments.last.replaceAll('.txt', '');
    for (final line in await f.readAsLines()) {
      final p = parseLine(line, source);
      if (p != null) all.add(p);
    }
  }
  stdout.writeln('parsed total: ${all.length}');

  List<Parsed> pick(bool Function(Parsed) test, int n,
      {bool distinctHost = true}) {
    final out = <Parsed>[];
    final seenHosts = <String>{};
    for (final p in all) {
      if (out.length >= n) break;
      if (!test(p)) continue;
      if (distinctHost && !seenHosts.add(p.host)) continue;
      out.add(p);
    }
    return out;
  }

  bool isCf(String h) => h.startsWith('162.159') || h.startsWith('188.114');
  final samples = <String, List<Parsed>>{
    'plain': pick((p) => !p.hasReserved && !p.hasWnoise && p.query.isNotEmpty, 3),
    'reserved': pick((p) => p.hasReserved && !p.hasWnoise, 3),
    'wnoise': pick((p) => p.hasWnoise, 2),
    'bare': [
      ...pick((p) => p.query.isEmpty && isCf(p.host), 2),
      ...pick((p) => p.query.isEmpty && !isCf(p.host), 1),
    ],
  };

  final manifest = StringBuffer();
  final enc = const JsonEncoder.withIndent('  ');
  var idx = 0;
  void emit(String cls, String variant, Parsed p) {
    final cfg = buildConfig(p, withReserved: variant == 'reserved');
    File('${outDir.path}\\cfg_wg_$idx.json')
        .writeAsStringSync(enc.convert(cfg));
    manifest.writeln(
        'cfg_wg_$idx\t$cls\t$variant\t${p.source}\t${p.endpoint}\treserved=${p.query['reserved'] ?? ''}');
    idx++;
  }

  for (final e in samples.entries) {
    stdout.writeln('${e.key}: ${e.value.length} samples');
    for (final p in e.value) {
      emit(e.key, 'app', p);
      if (p.hasReserved) emit(e.key, 'reserved', p);
    }
  }
  File('${outDir.path}\\manifest.tsv').writeAsStringSync(manifest.toString());
  stdout.writeln(manifest.toString());
  stdout.writeln('outDir: ${outDir.path}');
}
