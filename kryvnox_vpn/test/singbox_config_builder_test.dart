import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/singbox_config_builder.dart';

void main() {
  const wireGuard = '[Interface]\n'
      'PrivateKey = private-key\n'
      'Address = 10.0.0.2/32\n'
      '\n'
      '[Peer]\n'
      'PublicKey = public-key\n'
      'Endpoint = entry.example:51820\n'
      'AllowedIPs = 0.0.0.0/0, ::/0\n'
      'PersistentKeepalive = 25\n';

  final builder = SingBoxConfigBuilder();

  test('builds a real three-hop route with chained proxy detours', () {
    final config = builder.buildGateway([
      _config('entry', 'wireguard', wireGuard),
      _config(
        'middle',
        'vless',
        'vless://11111111-1111-4111-8111-111111111111@middle.example:443'
        '?security=tls&sni=middle.example#middle',
      ),
      _config(
        'exit',
        'trojan',
        'trojan://secret@exit.example:443?sni=exit.example#exit',
      ),
    ]);

    final endpoint = (config['endpoints'] as List).single as Map;
    final outbounds = config['outbounds'] as List;
    final middle = outbounds[0] as Map;
    final exit = outbounds[1] as Map;
    final route = config['route'] as Map;

    expect(endpoint['type'], 'wireguard');
    expect(endpoint['tag'], 'hop-1');
    expect(middle['type'], 'vless');
    expect(middle['detour'], 'hop-1');
    expect(exit['type'], 'trojan');
    expect(exit['detour'], 'hop-2');
    expect(route['final'], 'hop-3');
    expect((config['inbounds'] as List).single['type'], 'tun');
  });

  test('translates public VPNGate OpenVPN profile as the entry endpoint', () {
    final config = builder.buildGateway([
      _config(
        'vpngate_entry',
        'openvpn',
        'client\n'
        'remote entry.example 1194 udp\n'
        'auth-user-pass\n'
        '<ca>\n-----BEGIN CERTIFICATE-----\npublic-ca\n'
        '-----END CERTIFICATE-----\n</ca>\n'
        '<tls-auth>\n-----BEGIN OpenVPN Static key V1-----\npublic-key\n'
        '-----END OpenVPN Static key V1-----\n</tls-auth>\n'
        'key-direction 1\n',
      ),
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
    ]);

    final endpoint = (config['endpoints'] as List).single as Map;
    expect(endpoint['type'], 'openvpn-client');
    expect(endpoint['network'], 'udp');
    expect(endpoint['username'], 'vpn');
    expect(endpoint['password'], 'vpn');
    expect((endpoint['tls'] as Map)['control_wrap']['direction'], 'client');
  });

  test('rejects a route unless it has exactly three unique configurations', () {
    expect(
      () => builder.buildGateway([
        _config('one', 'wireguard', wireGuard),
        _config('two', 'vless', 'vless://id@host.example:443?security=tls'),
      ]),
      throwsA(isA<SingBoxConfigException>()),
    );
    expect(
      () => builder.buildGateway([
        _config('same', 'wireguard', wireGuard),
        _config('same', 'vless', 'vless://id@host.example:443?security=tls'),
        _config('exit', 'trojan', 'trojan://pass@host.example:443'),
      ]),
      throwsA(isA<SingBoxConfigException>()),
    );
  });

  test('rejects proxy profiles that disable certificate verification', () {
    expect(
      () => builder.buildGateway([
        _config('entry', 'wireguard', wireGuard),
        _config(
          'middle',
          'vless',
          'vless://id@middle.example:443?security=tls&allowInsecure=1',
        ),
        _config('exit', 'trojan', 'trojan://pass@exit.example:443'),
      ]),
      throwsA(isA<SingBoxConfigException>()),
    );
  });

  test('rejects unsupported endpoint formats instead of making a partial route',
      () {
    expect(
      () => builder.buildGateway([
        _config('entry', 'openvpn', 'client\nremote host 1194 udp\nca ca.pem\n'),
        _config('middle', 'vless', 'vless://id@middle.example:443?security=tls'),
        _config('exit', 'trojan', 'trojan://pass@exit.example:443'),
      ]),
      throwsA(isA<SingBoxConfigException>()),
    );
  });
}

VpnConfig _config(String id, String protocol, String rawConfig) => VpnConfig(
      id: id,
      name: id,
      protocol: protocol,
      country: 'Test',
      rawConfig: rawConfig,
      lastSeen: DateTime.utc(2026),
    );
