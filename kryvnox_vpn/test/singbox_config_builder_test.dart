import 'dart:convert';
import 'dart:io';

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

    // sing-box >= 1.11: WireGuard lives in endpoints[], not outbounds[]
    // (outbounds[].address is rejected as an unknown field at runtime).
    final endpoints = config['endpoints'] as List;
    final entry = endpoints.single as Map;
    final outbounds = config['outbounds'] as List;
    final middle = outbounds[0] as Map;
    final exit = outbounds[1] as Map;
    final route = config['route'] as Map;

    expect(entry['type'], 'wireguard');
    expect(entry['tag'], 'hop-1');
    expect(middle['type'], 'vless');
    expect(middle['detour'], 'hop-1');
    expect(exit['type'], 'trojan');
    expect(exit['detour'], 'hop-2');
    expect(route['final'], 'hop-3');
    expect((config['inbounds'] as List).single['type'], 'tun');
    final dnsServers =
        ((config['dns'] as Map)['servers'] as List).single as Map;
    // sing-box >= 1.12: https DNS server is a bare IP/host, path separate.
    // A full URL here fails at runtime with "missing domain resolver".
    expect(dnsServers['server'], '1.1.1.1');
    expect(dnsServers['path'], '/dns-query');
    // Domain-named outbounds resolve via secure-dns (default resolver).
    expect(route['default_domain_resolver'], 'secure-dns');
  });

  test('builds a TUIC middle hop with a detour through hop 1', () {
    final config = builder.buildGateway([
      _config('entry', 'wireguard', wireGuard),
      _config(
        'middle',
        'tuic',
        'tuic://11111111-1111-4111-8111-111111111111:secret'
            '@middle.example:443?sni=middle.example',
      ),
      _config(
        'exit',
        'trojan',
        'trojan://secret@exit.example:443?sni=exit.example',
      ),
    ]);

    final middle = (config['outbounds'] as List)[0] as Map;
    expect(middle['type'], 'tuic');
    expect(middle['detour'], 'hop-1');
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

    final entry = (config['outbounds'] as List)[0] as Map;
    expect(entry['type'], 'openvpn-client');
    expect(entry['network'], 'udp');
    expect(entry['username'], 'vpn');
    expect(entry['password'], 'vpn');
    expect((entry['tls'] as Map)['control_wrap']['direction'], 'client');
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
        _config(
            'entry', 'openvpn', 'client\nremote host 1194 udp\nca ca.pem\n'),
        _config(
            'middle', 'vless', 'vless://id@middle.example:443?security=tls'),
        _config('exit', 'trojan', 'trojan://pass@exit.example:443'),
      ]),
      throwsA(isA<SingBoxConfigException>()),
    );
  });

  test('omits transport for plain-TCP links (sing-box rejects type tcp)', () {
    final vless = builder.buildSingleHop(_config(
      'v',
      'vless',
      'vless://11111111-1111-4111-8111-111111111111@host.example:443'
          '?type=tcp&security=tls&sni=host.example',
    ));
    final vOut = (vless['outbounds'] as List).first as Map;
    expect(vOut.containsKey('transport'), isFalse);

    final trojan = builder.buildSingleHop(_config(
      't',
      'trojan',
      'trojan://secret@host.example:443?type=tcp&sni=host.example',
    ));
    final tOut = (trojan['outbounds'] as List).first as Map;
    expect(tOut.containsKey('transport'), isFalse);

    // Non-TCP transports are still emitted.
    final ws = builder.buildSingleHop(_config(
      'w',
      'vless',
      'vless://11111111-1111-4111-8111-111111111111@host.example:443'
          '?type=ws&path=%2Fws&host=cdn.example&security=tls',
    ));
    final wOut = (ws['outbounds'] as List).first as Map;
    expect((wOut['transport'] as Map)['type'], 'ws');
  });

  test('normalizes wireguard:// URI links to INI for the native engine', () {
    final ini = SingBoxConfigBuilder.normalizeWireGuardConfig(
      'wireguard://privkey@wg.example:51820'
      '?publickey=pubkey&address=10.0.0.2%2F32&mtu=1280#Test',
    );
    expect(ini, contains('[Interface]'));
    expect(ini, contains('PrivateKey = privkey'));
    expect(ini, contains('Address = 10.0.0.2/32'));
    expect(ini, contains('PublicKey = pubkey'));
    expect(ini, contains('Endpoint = wg.example:51820'));
    expect(ini, contains('AllowedIPs = 0.0.0.0/0, ::/0'));

    final single = builder.buildSingleHop(_config(
      'wguri',
      'wireguard',
      'amneziawg://privkey@wg.example:51820'
          '?publickey=pubkey&address=10.0.0.2%2F32#Test',
    ));
    final out = (single['endpoints'] as List).single as Map;
    expect(out['type'], 'wireguard');
    expect(out['server'], isNull);
    expect((out['peers'] as List).single['address'], 'wg.example');
    // No wireguard entry may remain in outbounds (sing-box rejects it).
    expect(
      (single['outbounds'] as List).map((o) => (o as Map)['type']),
      isNot(contains('wireguard')),
    );
  });

  test('strips WARP reserved/wnoise params and preserves raw + in keys', () {
    // Real-world WARP link shape: percent-encoded address, raw '+' inside
    // an unencoded base64 public key, plus reserved/wnoise params that
    // must be dropped (desktop sing-box handshakes succeed plain, and
    // stale reserved values break them when sent).
    final ini = SingBoxConfigBuilder.normalizeWireGuardConfig(
      'wireguard://privkey@162.159.195.8:8854'
      '?address=172.16.0.2%2F32&reserved=255,156,187'
      '&publickey=bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo='
      '&mtu=1280&keepalive=5&wnoise=random&wnoisecount=5',
    );
    expect(ini,
        contains('PublicKey = bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo='));
    expect(ini, contains('Endpoint = 162.159.195.8:8854'));
    expect(ini.toLowerCase(), isNot(contains('reserved')));
    expect(ini.toLowerCase(), isNot(contains('wnoise')));
  });

  test('decodes base64 whole-conf wireguard links', () {
    final blob = base64Encode(utf8.encode(wireGuard));
    final ini =
        SingBoxConfigBuilder.normalizeWireGuardConfig('amneziawg://$blob#Test');
    expect(ini, contains('PrivateKey = private-key'));
  });

  test('rejects AmneziaWG obfuscation params instead of silently dropping', () {
    expect(
      () => SingBoxConfigBuilder.normalizeWireGuardConfig(
        'amneziawg://privkey@wg.example:51820'
        '?publickey=pubkey&address=10.0.0.2%2F32&jc=4&jmin=40&jmax=70',
      ),
      throwsA(isA<SingBoxConfigException>()),
    );
    expect(
      () =>
          SingBoxConfigBuilder.normalizeWireGuardConfig('$wireGuard\nJc = 4\n'),
      throwsA(isA<SingBoxConfigException>()),
    );
  });

  test('builds a single-hop OpenVPN outbound from a VPNGate profile', () {
    final single = builder.buildSingleHop(_config(
      'vpngate_single',
      'openvpn',
      'client\n'
          'remote vpn.example 1194 udp\n'
          'auth-user-pass\n'
          '<ca>\n-----BEGIN CERTIFICATE-----\npublic-ca\n'
          '-----END CERTIFICATE-----\n</ca>\n',
    ));
    final out = (single['outbounds'] as List).first as Map;
    expect(out['type'], 'openvpn-client');
    expect(out['server'], 'vpn.example');
    expect(out['server_port'], 1194);
  });

  test('resolver leaves IP-literal endpoints untouched', () async {
    const ini = '[Peer]\nEndpoint = 162.159.195.8:8854\n';
    final resolved = await SingBoxConfigBuilder.resolveWireGuardEndpoint(
      ini,
      lookup: (host) async =>
          throw StateError('lookup must not be called for IP literals'),
    );
    expect(resolved, ini);
  });

  test('resolver replaces hostname endpoints with the first IPv4', () async {
    final resolved = await SingBoxConfigBuilder.resolveWireGuardEndpoint(
      wireGuard,
      lookup: (host) async {
        expect(host, 'entry.example');
        return [
          InternetAddress('2001:db8::1'),
          InternetAddress('203.0.113.7'),
        ];
      },
    );
    expect(resolved, contains('Endpoint = 203.0.113.7:51820'));
  });

  test('resolver fails fast when the endpoint host cannot be resolved',
      () async {
    await expectLater(
      SingBoxConfigBuilder.resolveWireGuardEndpoint(
        wireGuard,
        lookup: (host) async => throw Exception('no dns'),
      ),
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
