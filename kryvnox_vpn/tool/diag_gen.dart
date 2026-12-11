import 'dart:convert';
import 'dart:io';

import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/singbox_config_builder.dart';

void main(List<String> args) {
  final base = args.isNotEmpty
      ? args.first
      : '${Directory.systemTemp.path}\\singboxdiag';
  final builder = SingBoxConfigBuilder();
  for (final proto in ['trojan', 'vless', 'ss']) {
    final file = File('$base\\picked_$proto.txt');
    if (!file.existsSync()) continue;
    final links = file
        .readAsStringSync(encoding: utf8)
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .toList();
    for (var i = 0; i < links.length; i++) {
      final protocol = proto == 'ss' ? 'shadowsocks' : proto;
      final cfg = VpnConfig(
        id: 'diag$i',
        name: 'diag',
        protocol: protocol,
        country: 'XX',
        rawConfig: links[i].trim(),
        lastSeen: DateTime.utc(2026),
      );
      try {
        final map = builder.buildSingleHop(cfg);
        map['log'] = {'level': 'debug'};
        map['inbounds'] = [
          {
            'type': 'socks',
            'tag': 'in',
            'listen': '127.0.0.1',
            'listen_port': 1080,
          }
        ];
        map.remove('route');
        map['route'] = {'final': 'hop-1'};
        final out = File('$base\\cfg_${proto}_$i.json');
        out.writeAsStringSync(
            const JsonEncoder.withIndent('  ').convert(map));
        print('WROTE ${out.path}');
      } catch (e) {
        print('ENCODE FAIL $proto#$i: $e');
      }
    }
  }
}
