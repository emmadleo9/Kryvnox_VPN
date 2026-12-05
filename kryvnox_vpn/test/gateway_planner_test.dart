import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/free_pool_scraper.dart';
import 'package:kryvnox_vpn/services/gateway_planner.dart';
import 'package:kryvnox_vpn/services/sources.dart';

void main() {
  final now = DateTime.utc(2026, 12, 3);

  test('plans three unique protocol and country hops with nearby entry', () {
    final gateway = GatewayPlanner().plan(
      [
        _config('entry', 'wireguard', 'Pakistan'),
        _config('middle', 'vless', 'Germany'),
        _config('exit', 'trojan', 'United States'),
        _config('failed', 'trojan', 'France', failCount: 2),
      ],
      now: now,
    );

    expect(gateway.hops, hasLength(3));
    expect(gateway.hops.map((hop) => hop.hopNumber), [1, 2, 3]);
    expect(
      gateway.hops.map((hop) => hop.protocol.toLowerCase()).toSet(),
      hasLength(3),
    );
    expect(
      gateway.hops.map((hop) => hop.country.toLowerCase()).toSet(),
      hasLength(3),
    );
    expect(gateway.hops.first.country, 'Pakistan');
    expect(gateway.expiresAt, now.add(const Duration(minutes: 7)));
  });

  test('recognizes VPNGate country codes for nearby entry selection', () {
    final gateway = GatewayPlanner().plan(
      [
        _config('entry', 'openvpn', 'PK'),
        _config('middle', 'vless', 'Germany'),
        _config('exit', 'trojan', 'United States'),
      ],
      now: now,
    );

    expect(gateway.hops.first.protocol, 'openvpn');
    expect(gateway.hops.first.country, 'PK');
  });

  test('falls back to available VPNGate countries when no nearby entry exists',
      () {
    final gateway = GatewayPlanner().plan(
      [
        _config('entry', 'openvpn', 'Viet Nam'),
        _config('middle', 'vless', 'Germany'),
        _config('exit', 'trojan', 'United States'),
      ],
      now: now,
    );

    expect(gateway.hops.first.country, 'Viet Nam');
  });

  test('fails explicitly when no valid three-country route exists', () {
    expect(
      () => GatewayPlanner().plan(
        [
          _config('entry', 'wireguard', 'Pakistan'),
          _config('middle', 'vless', 'Germany'),
          _config('exit', 'trojan', 'Germany'),
        ],
        now: now,
      ),
      throwsA(isA<GatewayPlanningException>()),
    );
  });

  test('does not treat SOCKS proxies as encrypted exit tunnels', () {
    expect(
      () => GatewayPlanner().plan(
        [
          _config('entry', 'wireguard', 'Pakistan'),
          _config('middle', 'vless', 'Germany'),
          _config('exit', 'socks5', 'United States'),
        ],
        now: now,
      ),
      throwsA(isA<GatewayPlanningException>()),
    );
  });

  test('plans parsed Shadowsocks 2022 and ShadowTLS configs into their roles',
      () {
    final parsed = FreePoolScraper().parse(
      VpnSources.soliSpiritShadowsocks,
      'ss://2022-blake3-aes-256-gcm:password@example.org:8388#🇩🇪\n'
      'shadowtls://password@example.net:443?version=3#🇺🇸\n',
    );
    final gateway = GatewayPlanner().plan(
      [_config('entry', 'wireguard', 'Pakistan'), ...parsed],
      now: now,
    );

    expect(
      gateway.hops.map((hop) => hop.protocol),
      ['wireguard', 'shadowsocks2022', 'shadowtls'],
    );
  });

  test('TUIC can fill the middle-hop role', () {
    final parsed = FreePoolScraper().parse(
      VpnSources.soliSpiritVless,
      'tuic://11111111-1111-4111-8111-111111111111:secret@middle.example:443'
      '?sni=middle.example#🇩🇪',
    );
    final gateway = GatewayPlanner().plan(
      [
        _config('entry', 'wireguard', 'Pakistan'),
        ...parsed,
        _config('exit', 'trojan', 'United States'),
      ],
      now: now,
    );

    expect(gateway.hops.map((hop) => hop.protocol), [
      'wireguard',
      'tuic',
      'trojan',
    ]);
  });
}

VpnConfig _config(
  String id,
  String protocol,
  String country, {
  int failCount = 0,
}) {
  return VpnConfig(
    id: id,
    name: id,
    protocol: protocol,
    country: country,
    rawConfig: 'config-$id',
    failCount: failCount,
    reputationScore: 80,
    lastSeen: DateTime.utc(2026, 12, 3),
  );
}
