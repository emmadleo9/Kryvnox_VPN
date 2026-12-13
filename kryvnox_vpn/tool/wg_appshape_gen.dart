import 'dart:convert';
import 'dart:io';

import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/singbox_config_builder.dart';

Future<String> fetchBody(String url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(Uri.parse(url));
    final resp = await req.close().timeout(const Duration(seconds: 15));
    final bytes = <int>[];
    await for (final chunk in resp) {
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes, allowMalformed: true);
  } finally {
    client.close(force: true);
  }
}

Future<void> main(List<String> args) async {
  final outDir = Directory(args[0]);
  await outDir.create(recursive: true);
  final urls = [
    'https://raw.githubusercontent.com/ndsphonemy/proxy-sub/refs/heads/main/wg.txt',
    'https://raw.githubusercontent.com/Argh94/Proxy-List/main/WireGuard.txt',
  ];
  final lines = <String>[];
  for (final u in urls) {
    for (final line in (await fetchBody(u)).split('\n')) {
      final t = line.trim();
      if (t.startsWith('wireguard://')) lines.add(t);
    }
  }
  final picked = <String>[];
  final seenHosts = <String>{};
  for (final line in lines) {
    if (picked.length >= 4) break;
    final host = line.split('@').last.split('?').first.split('#').first;
    if (!seenHosts.add(host)) continue;
    picked.add(line);
  }
  stdout.writeln('picked=${picked.length}');
  final builder = SingBoxConfigBuilder();
  final enc = const JsonEncoder.withIndent('  ');
  var i = 0;
  for (final line in picked) {
    final cfg = VpnConfig(
      id: 'wg$i',
      name: 'wg$i',
      protocol: 'wireguard',
      country: 'Test',
      rawConfig: line,
      lastSeen: DateTime.now(),
    );
    try {
      final map = builder.buildSingleHop(cfg);
      File('${outDir.path}\\cfg_wg_$i.json')
          .writeAsStringSync(enc.convert(map));
      final run = jsonDecode(enc.convert(map)) as Map<String, dynamic>;
      run['inbounds'] = [
        {
          'type': 'socks',
          'tag': 'in',
          'listen': '127.0.0.1',
          'listen_port': 1080,
        }
      ];
      run['route'] = {'final': 'hop-1'};
      File('${outDir.path}\\cfg_wg_run_$i.json')
          .writeAsStringSync(enc.convert(run));
      stdout.writeln('cfg_wg_$i ok: ${line.substring(0, 60)}...');
    } catch (e) {
      stdout.writeln('cfg_wg_$i ENCODE FAIL: $e');
    }
    i++;
  }
}
