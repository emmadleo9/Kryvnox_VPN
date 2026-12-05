import 'dart:io';

import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/singbox_config_builder.dart';

void main() {
  const wireGuard = '[Interface]\n'
      'PrivateKey = private-key\n'
      'Address = 10.0.0.2/32\n'
      '[Peer]\n'
      'PublicKey = public-key\n'
      'Endpoint = entry.example:51820\n'
      'AllowedIPs = 0.0.0.0/0, ::/0\n';
  final configs = [
    _config('entry', 'wireguard', wireGuard),
    _config(
      'middle',
      'vless',
      'vless://11111111-1111-4111-8111-111111111111@middle.example:443'
      '?security=tls&sni=middle.example',
    ),
    _config(
      'exit',
      'trojan',
      'trojan://secret@exit.example:443?sni=exit.example',
    ),
  ];
  final path = '${Directory.systemTemp.path}\\kryvnox-singbox-check.json';
  File(path).writeAsStringSync(SingBoxConfigBuilder().encodeGateway(configs));
  print(path);
}

VpnConfig _config(String id, String protocol, String rawConfig) => VpnConfig(
      id: id,
      name: id,
      protocol: protocol,
      country: 'Test',
      rawConfig: rawConfig,
      lastSeen: DateTime.utc(2026),
    );
