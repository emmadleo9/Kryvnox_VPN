import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/gateway_planner.dart';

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
