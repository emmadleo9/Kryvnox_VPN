import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/free_pool_scraper.dart';
import 'package:kryvnox_vpn/services/sources.dart';

void main() {
  const feed = 'vless://id-one@example.org:443?security=tls#one\n'
      'vless://id-two@example.org:443?security=tls#two\n';

  test('parser stops at the configured per-source limit', () {
    final configs = FreePoolScraper().parse(
      VpnSources.soliSpiritVless,
      feed,
      maxConfigs: 1,
    );

    expect(configs, hasLength(1));
    expect(configs.single, isA<VpnConfig>());
  });

  test('parser identifies Shadowsocks 2022 and ShadowTLS protocol roles', () {
    final configs = FreePoolScraper().parse(
      VpnSources.soliSpiritShadowsocks,
      'ss://2022-blake3-aes-256-gcm:password@example.org:8388#🇩🇪\n'
      'ss://aes-256-gcm:password@example.org:8388#🇳🇱\n'
      'anytls://password@example.org:443#🇫🇷\n'
      'shadowtls://password@example.org:443?version=3#🇺🇸\n',
    );

    expect(
      configs.map((config) => config.protocol),
      ['shadowsocks2022', 'shadowsocks', 'anytls', 'shadowtls'],
    );
    expect(
      configs.map((config) => config.country),
      ['de', 'nl', 'fr', 'us'],
    );
  });

  test('VMess country is inferred from its remark', () {
    final payload = base64Encode(utf8.encode(
      '{"add":"node.example","port":"443","id":"uuid","ps":"🇳🇱 Netherlands"}',
    ));
    final configs = FreePoolScraper().parse(
      VpnSources.soliSpiritVmess,
      'vmess://$payload',
    );

    expect(configs.single.country, 'nl');
    expect(configs.single.name, '🇳🇱 Netherlands');
  });

  test('VPNGate IDs retain their source and are stable across parses', () {
    final config = base64Encode(utf8.encode(
      'client\n'
      'remote entry.example 443 udp\n'
      '<ca>\n-----BEGIN CERTIFICATE-----\npublic-ca\n'
      '-----END CERTIFICATE-----\n</ca>\n',
    ));
    final csv =
        '# header\nid,entry.example,443,100,20,US,Public Node,0,0,0,0,0,0,0,$config';
    final scraper = FreePoolScraper();
    final first = scraper.parse(VpnSources.vpngate, csv).single;
    final second = scraper.parse(VpnSources.vpngate, csv).single;

    expect(first.id, startsWith('vpngate_'));
    expect(second.id, first.id);
  });

  test('VPNGate strips banned OpenVPN directives by exact token including -- prefix',
      () {
    final ovpn = base64Encode(utf8.encode(
      'client\n'
      'remote entry.example 443 udp\n'
      'up /bin/evil.sh\n'
      '--down /bin/evil2.sh\n'
      'route-pre-down /bin/evil3.sh\n'
      'dns-updown /bin/evil4.sh\n'
      'tls-crypt-v2-verify /bin/evil5.sh\n'
      'setenv FOO bar\n'
      'setenv-safe BAZ qux\n'
      'up-delay\n'
      'auth-user-pass\n'
      '<ca>\n-----BEGIN CERTIFICATE-----\npublic-ca\n'
      '-----END CERTIFICATE-----\n</ca>\n',
    ));
    final csv =
        '# header\nid,entry.example,443,100,20,US,Public Node,0,0,0,0,0,0,0,$ovpn';

    final parsed = FreePoolScraper().parse(VpnSources.vpngate, csv).single;
    final lines = const LineSplitter().convert(parsed.rawConfig);

    expect(lines, isNot(contains('up /bin/evil.sh')));
    expect(lines, isNot(contains('--down /bin/evil2.sh')));
    expect(lines, isNot(contains('route-pre-down /bin/evil3.sh')));
    expect(lines, isNot(contains('dns-updown /bin/evil4.sh')));
    expect(lines, isNot(contains('tls-crypt-v2-verify /bin/evil5.sh')));
    expect(lines, isNot(contains('setenv FOO bar')));
    expect(lines, isNot(contains('setenv-safe BAZ qux')));
    expect(lines, contains('up-delay'));
    expect(lines.where((l) => l.trim() == 'auth-user-pass'), hasLength(1));
  });

  test('base64url subscriptions decode and discard insecure or malformed links',
      () {
    const subscription = 'vless://uuid@node.example:443?security=tls#🇩🇪\n'
        'vless://uuid@bad.example:443?security=none#invalid\n'
        'trojan://broken\n';
    final encoded =
        base64Url.encode(utf8.encode(subscription)).replaceAll('=', '');

    final configs = FreePoolScraper().parse(
      VpnSources.mfuuFreeProxies,
      encoded,
    );

    expect(configs, hasLength(1));
    expect(configs.single.country, 'de');
  });

  test('scrape counts only configs accepted by the storage callback', () async {
    var accepted = 0;
    final scraper = FreePoolScraper(
      client: _StaticClient(feed),
      onConfig: (_) async => ++accepted == 1,
    );

    final result = await scraper.scrapeSource(
      VpnSources.soliSpiritVless,
      maxPerSource: 2,
    );
    scraper.dispose();

    expect(result.fetched, 2);
    expect(result.stored, 1);
  });

  test('HTTP success with no supported configs is reported as a failure',
      () async {
    final scraper = FreePoolScraper(client: _StaticClient('not a proxy list'));

    final result = await scraper.scrapeSource(VpnSources.soliSpiritVless);
    scraper.dispose();

    expect(result.error, contains('no supported VPN configurations'));
  });

  test('scrape rejects a non-positive config limit', () {
    final scraper = FreePoolScraper(client: _StaticClient(feed));

    expect(
      () => scraper.scrapeSource(
        VpnSources.soliSpiritVless,
        maxPerSource: 0,
      ),
      throwsArgumentError,
    );
    scraper.dispose();
  });
}

class _StaticClient extends http.BaseClient {
  _StaticClient(this.body);

  final String body;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(body)),
      200,
    );
  }
}
