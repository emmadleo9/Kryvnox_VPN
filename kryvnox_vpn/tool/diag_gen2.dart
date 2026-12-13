import 'dart:convert';
import 'dart:io';

import 'package:kryvnox_vpn/services/free_pool_scraper.dart';
import 'package:kryvnox_vpn/services/singbox_config_builder.dart';
import 'package:kryvnox_vpn/services/sources.dart';

Future<String?> fetchBody(String url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, 'Kryvnox/1.0');
    final resp = await req.close().timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      stderr.writeln('HTTP ${resp.statusCode} $url');
      return null;
    }
    final bytes = <int>[];
    await for (final chunk in resp) {
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes, allowMalformed: true);
  } catch (e) {
    stderr.writeln('fetch fail $url: $e');
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<void> main(List<String> args) async {
  final outDir = Directory(args.isNotEmpty
      ? args[0]
      : '${Platform.environment['TEMP']}\\kilo\\singboxdiag\\fresh');
  await outDir.create(recursive: true);
  final scraper = FreePoolScraper();
  final all = [];
  final seenRaw = <String>{};
  final perSource = <String, int>{};
  for (final source in VpnSources.enabled) {
    final body = await fetchBody(source.url);
    if (body == null) {
      perSource[source.id] = -1;
      continue;
    }
    final parsed = scraper.parse(source, body, maxConfigs: 300);
    perSource[source.id] = parsed.length;
    for (final c in parsed) {
      if (seenRaw.add(c.rawConfig)) all.add(c);
    }
  }
  scraper.dispose();

  final counts = <String, int>{};
  for (final c in all) {
    final p = c.protocol.toLowerCase();
    counts[p] = (counts[p] ?? 0) + 1;
  }
  stdout.writeln('per-source: $perSource');
  stdout.writeln('total unique: ${all.length}');
  stdout.writeln('by-protocol: $counts');

  final caps = <String, int>{
    'trojan': 30,
    'vless': 20,
    'shadowsocks': 20,
    'shadowsocks2022': 20,
    'vmess': 10,
    'hysteria2': 5,
  };
  final builder = SingBoxConfigBuilder();
  final written = <String, int>{};
  final picked = <String, StringBuffer>{};
  final encodeFails = <String, int>{};
  for (final c in all) {
    final proto = c.protocol.toLowerCase();
    final cap = caps[proto];
    if (cap == null) continue;
    final name = proto.startsWith('shadowsocks') ? 'ss' : proto;
    final count = written[proto] ?? 0;
    if (count >= cap) continue;
    try {
      final map = builder.buildSingleHop(c);
      map['log'] = {'level': 'warn'};
      map['inbounds'] = [
        {
          'type': 'socks',
          'tag': 'in',
          'listen': '127.0.0.1',
          'listen_port': 1080,
        }
      ];
      map['route'] = {'final': 'hop-1'};
      final file = File('${outDir.path}\\cfg_${name}_$count.json');
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(map));
      (picked[name] ??= StringBuffer()).writeln(c.rawConfig.trim());
      written[proto] = count + 1;
    } catch (e) {
      encodeFails[proto] = (encodeFails[proto] ?? 0) + 1;
      if (encodeFails[proto]! <= 2) {
        stdout.writeln('encode fail $proto: $e');
      }
    }
  }
  for (final entry in picked.entries) {
    await File('${outDir.path}\\picked_${entry.key}.txt')
        .writeAsString(entry.value.toString());
  }
  stdout.writeln('written: $written');
  stdout.writeln('encodeFails: $encodeFails');
  stdout.writeln('outDir: ${outDir.path}');
}
