import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kryvnox_vpn/models/app_profile.dart';
import 'package:kryvnox_vpn/services/qr_config_import.dart';
import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/free_pool_scraper.dart';
import 'package:kryvnox_vpn/services/sources.dart';

void main() {
  group('QrConfigImport', () {
    test('parses raw WireGuard INI', () {
      const wg = '[Interface]\nPrivateKey=abc\nAddress=10.0.0.2/32\n'
          '[Peer]\nPublicKey=def\nEndpoint=1.2.3.4:51820';
      final c = QrConfigImport.parse(wg);
      expect(c, isNotNull);
      expect(c!.protocol, 'wireguard');
      expect(c.rawConfig, wg);
    });

    test('parses wg:// base64 payload', () {
      const inner = '[Interface]\nPrivateKey=x\nEndpoint=5.6.7.8:443';
      final payload = 'wg://${base64Encode(inner.codeUnits)}';
      final c = QrConfigImport.parse(payload);
      expect(c, isNotNull);
      expect(c!.protocol, 'wireguard');
      expect(c.rawConfig, inner);
    });

    test('parses openvpn:// payload', () {
      const inner = 'client\nremote vpn.example.com 1194\n<ca>\nX\n</ca>';
      final payload = 'openvpn://$inner';
      final c = QrConfigImport.parse(payload);
      expect(c, isNotNull);
      expect(c!.protocol, 'openvpn');
    });

    test('parses Kryvnox JSON export', () {
      final json = '{"protocol":"wireguard","raw":"[Interface]"}';
      final c = QrConfigImport.parse(json);
      expect(c, isNotNull);
      expect(c!.protocol, 'wireguard');
    });

    test('rejects garbage and injection payloads', () {
      expect(QrConfigImport.parse(''), isNull);
      expect(QrConfigImport.parse('hello world'), isNull);
      expect(QrConfigImport.parse('{"protocol":"wireguard"}'), isNull,
          reason: 'protocol claim without raw is ignored');
      expect(QrConfigImport.parse('{"raw":"no marker text"}'), isNull,
          reason: 'raw without protocol markers must not be trusted');
    });

    test('non-UTF8 base64 does not throw', () {
      final payload = 'wg://${base64Encode([0xFF, 0xFE, 0x00, 0x01])}';
      expect(() => QrConfigImport.parse(payload), returnsNormally);
    });
  });

  group('AppProfile', () {
    test('idForName is stable and sanitised', () {
      expect(AppProfile.idForName('Home Server'),
          equals(AppProfile.idForName('  home  SERVER ')));
      expect(AppProfile.idForName('a/b\\c d'), 'profile_a_b_c_d');
    });

    test('JSON round-trip preserves all fields', () {
      final p = AppProfile(
        id: 'profile_x',
        name: 'X',
        protocol: 'openvpn',
        rawConfig: 'client\nremote h 1194',
        createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
        lastUsed: DateTime.utc(2026, 2, 3),
      );
      final back = AppProfile.fromJson(p.toJson());
      expect(back.id, p.id);
      expect(back.name, p.name);
      expect(back.protocol, p.protocol);
      expect(back.rawConfig, p.rawConfig);
      expect(back.createdAt, p.createdAt);
      expect(back.lastUsed, p.lastUsed);
    });

    test('lastUsed defaults to createdAt', () {
      final now = DateTime.now();
      final p = AppProfile(
          id: 'a',
          name: 'a',
          protocol: 'wireguard',
          rawConfig: 'x',
          createdAt: now);
      expect(p.lastUsed, now);
    });

    test('SplitTunnelRules empty/json round-trip', () {
      final empty = SplitTunnelRules();
      expect(empty.isEmpty, isTrue);
      final r = SplitTunnelRules(bypass: ['com.bank'], only: ['com.game']);
      expect(r.isEmpty, isFalse);
      final back = SplitTunnelRules.fromJson(r.toJson());
      expect(back.bypass, ['com.bank']);
      expect(back.only, ['com.game']);
    });
  });

  test('VpnConfig ping/speed fields survive JSON', () {
    final c = VpnConfig(
      id: 'x',
      name: 'X',
      protocol: 'wireguard',
      country: 'DE',
      rawConfig: '[Interface]',
      pingMs: 42,
      speedMbps: 12.5,
      lastSeen: DateTime.now(),
    );
    final back = VpnConfig.fromJson(c.toJson());
    expect(back.pingMs, 42);
    expect(back.speedMbps, 12.5);
  });

  group('FreePoolScraper wireguard links', () {
    final scraper = FreePoolScraper();

    test('parses WARP wireguard:// links with reserved/wnoise params', () {
      const body =
          'wireguard://privkey@162.159.195.8:8854?address=172.16.0.2%2F32'
          '&reserved=255,156,187'
          '&publickey=bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo='
          '&mtu=1280&keepalive=5&wnoise=random#WARP\n'
          'wireguard://privkey@162.159.192.17:4500?address=172.16.0.2%2F32'
          '&publickey=bmXOC%2BF1FxEMF9dyiK2H5%2F1SUtzH0JuVo51h2wPfgyo%3D#WARP2\n';
      final configs =
          scraper.parse(VpnSources.warpWireguard, body, maxConfigs: 10);
      expect(configs, hasLength(2));
      expect(configs.every((c) => c.protocol == 'wireguard'), isTrue);
    });

    test('rejects bare wireguard links without key material', () {
      const body = 'wireguard://cIq+3tcHVT7gRMl4kIv0WE68ERiTmDtA7rhyHhLJ/mg='
          '@162.159.192.11:3581\n';
      final configs =
          scraper.parse(VpnSources.warpWireguard, body, maxConfigs: 10);
      expect(configs, isEmpty);
    });
  });
}
