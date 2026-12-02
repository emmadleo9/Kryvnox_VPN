import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/free_pool_scraper.dart';
import 'package:kryvnox_vpn/services/sources.dart';

void main() {
  const feed =
      'vless://id-one@example.org:443?security=tls#one\n'
      'vless://id-two@example.org:443?security=tls#two\n';

  test('parser stops at the configured per-source limit', () {
    final configs = FreePoolScraper().parse(
      VpnSources.v2rayfreeVless,
      feed,
      maxConfigs: 1,
    );

    expect(configs, hasLength(1));
    expect(configs.single, isA<VpnConfig>());
  });

  test('scrape counts only configs accepted by the storage callback', () async {
    var accepted = 0;
    final scraper = FreePoolScraper(
      client: _StaticClient(feed),
      onConfig: (_) async => ++accepted == 1,
    );

    final result = await scraper.scrapeSource(
      VpnSources.v2rayfreeVless,
      maxPerSource: 2,
    );
    scraper.dispose();

    expect(result.fetched, 2);
    expect(result.stored, 1);
  });

  test('scrape rejects a non-positive config limit', () {
    final scraper = FreePoolScraper(client: _StaticClient(feed));

    expect(
      () => scraper.scrapeSource(
        VpnSources.v2rayfreeVless,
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
