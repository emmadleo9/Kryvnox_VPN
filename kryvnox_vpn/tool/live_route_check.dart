import 'package:kryvnox_vpn/models/vpn_config.dart';
import 'package:kryvnox_vpn/services/free_pool_scraper.dart';
import 'package:kryvnox_vpn/services/gateway_planner.dart';
import 'package:kryvnox_vpn/services/sources.dart';

Future<void> main() async {
  final configs = <VpnConfig>[];
  final scraper = FreePoolScraper(
    onConfig: (config) async {
      configs.add(config);
      return true;
    },
  );
  try {
    for (final source in VpnSources.enabled) {
      final result = await scraper.scrapeSource(source);
      print(
        '${source.name}: ${result.fetched} configs; '
        '${result.error ?? 'OK'}',
      );
    }
    final countries = <String, int>{};
    for (final config in configs) {
      countries.update(config.country, (count) => count + 1,
          ifAbsent: () => 1);
    }
    print('Parsed configs: ${configs.length}; countries: $countries');
    final gateway = GatewayPlanner().plan(configs, now: DateTime.now());
    print(
      'Route possible: ${gateway.hops.map((hop) => '${hop.protocol}/${hop.country}').join(' -> ')}',
    );
  } on GatewayPlanningException catch (error) {
    print('Route unavailable: $error');
  } finally {
    scraper.dispose();
  }
}
