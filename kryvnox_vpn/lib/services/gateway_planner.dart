import 'dart:math';

import '../models/gateway.dart';
import '../models/hop_config.dart';
import '../models/vpn_config.dart';

class GatewayPlanningException implements Exception {
  GatewayPlanningException(this.message);

  final String message;

  @override
  String toString() => message;
}

class GatewayPlanner {
  static const hopOneProtocols = {
    'wireguard',
    'openvpn',
    'amneziawg',
  };

  static const hopTwoProtocols = {
    'shadowsocks',
    'shadowsocks2022',
    'shadowsocks_2022',
    'vless',
    'vmess',
    'hysteria2',
    'hy2',
    'anytls',
    'tuic',
  };

  static const hopThreeProtocols = {
    'trojan',
    'shadowtls',
  };

  static const nearbyEntryCountries = {
    'pk',
    'ae',
    'sg',
  };

  /// Continent mapping for GHOST preset (3 different continents).
  static const _continentByCountry = {
    'pk': 'asia', 'ae': 'asia', 'sg': 'asia', 'jp': 'asia', 'kr': 'asia',
    'hk': 'asia', 'in': 'asia', 'vn': 'asia', 'id': 'asia', 'th': 'asia',
    'tr': 'asia', 'ru': 'asia',
    'de': 'europe', 'gb': 'europe', 'fr': 'europe', 'nl': 'europe',
    'us': 'americas', 'ca': 'americas',
    'br': 'americas',
    'au': 'oceania',
  };

  static const _countryAliases = {
    'pakistan': 'pk',
    'pk': 'pk',
    'uae': 'ae',
    'united arab emirates': 'ae',
    'ae': 'ae',
    'singapore': 'sg',
    'sg': 'sg',
    'united states': 'us',
    'united states of america': 'us',
    'us': 'us',
    'united kingdom': 'gb',
    'uk': 'gb',
    'gb': 'gb',
    'germany': 'de',
    'de': 'de',
    'france': 'fr',
    'fr': 'fr',
    'japan': 'jp',
    'jp': 'jp',
    'korea republic of': 'kr',
    'south korea': 'kr',
    'kr': 'kr',
    'hong kong': 'hk',
    'hk': 'hk',
    'netherlands': 'nl',
    'nl': 'nl',
    'canada': 'ca',
    'ca': 'ca',
    'india': 'in',
    'in': 'in',
    'russian federation': 'ru',
    'russia': 'ru',
    'ru': 'ru',
    'brazil': 'br',
    'br': 'br',
    'australia': 'au',
    'au': 'au',
    'turkey': 'tr',
    'tr': 'tr',
    'viet nam': 'vn',
    'vietnam': 'vn',
    'vn': 'vn',
    'indonesia': 'id',
    'id': 'id',
    'thailand': 'th',
    'th': 'th',
  };

  GatewayPlanner({Random? random}) : _random = random ?? Random.secure();

  final Random _random;

  Gateway plan(
    List<VpnConfig> configs, {
    required DateTime now,
    Set<String> nearbyCountries = nearbyEntryCountries,
    int minimumReputation = 0,
    bool watchPreset = false,
    bool ghostPreset = false,
  }) {
    final candidates = configs.where((config) {
      return config.rawConfig.trim().isNotEmpty &&
          config.failCount < 2 &&
          config.reputationScore >= minimumReputation &&
          _country(config.country) != null;
    }).toList();

    final entryCandidates = candidates
        .where(
            (config) => hopOneProtocols.contains(config.protocol.toLowerCase()))
        .toList();
    final nearbyEntries = entryCandidates.where((config) =>
        nearbyCountries.map(_country).contains(_country(config.country)));
    final firstHops = _rank(
      nearbyEntries.isNotEmpty ? nearbyEntries : entryCandidates,
    );
    final middleHops = _rank(
      candidates
          .where((c) => hopTwoProtocols.contains(c.protocol.toLowerCase())),
    );
    final exitHops = _rank(
      candidates
          .where((c) => hopThreeProtocols.contains(c.protocol.toLowerCase())),
    );

    if (watchPreset) {
      // WATCH = 2 hops: Hop 1 (entry, near user, fast) + Hop 3 (exit, HTTPS-like)
      // Speed first: pick best entry + best exit, different countries/protocols.
      if (firstHops.isEmpty) {
        throw GatewayPlanningException(
            'No healthy Hop 1 config is available in any country.');
      }
      if (exitHops.isEmpty) {
        throw GatewayPlanningException(
            'No healthy encrypted config is available for the exit role.');
      }

      for (final first in firstHops.take(10)) {
        for (final exit in exitHops.take(10)) {
          if (_country(first.country) == _country(exit.country) ||
              first.protocol.toLowerCase() == exit.protocol.toLowerCase()) {
            continue;
          }
          final createdAt = now;
          return Gateway(
            id: 'gateway_${now.microsecondsSinceEpoch}',
            hops: [
              _hop(1, first, createdAt),
              _hop(3, exit, createdAt),
            ],
            createdAt: createdAt,
            expiresAt: createdAt.add(const Duration(minutes: 7)),
          );
        }
      }

      throw GatewayPlanningException(
          'No two-hop WATCH route satisfies the country and protocol rules.');
    }

    // BROWSE/GHOST = 3 hops
    if (firstHops.isEmpty) {
      throw GatewayPlanningException(
          'No healthy Hop 1 config is available in any country.');
    }
    if (middleHops.isEmpty) {
      throw GatewayPlanningException(
          'No healthy config is available for the Hop 2 protocol role.');
    }
    if (exitHops.isEmpty) {
      throw GatewayPlanningException(
          'No healthy encrypted config is available for the Hop 3 role.');
    }

    for (final first in firstHops) {
      for (final middle in middleHops) {
        if (_country(first.country) == _country(middle.country) ||
            first.protocol.toLowerCase() == middle.protocol.toLowerCase()) {
          continue;
        }
        for (final exit in exitHops) {
          final countries = {
            _country(first.country),
            _country(middle.country),
            _country(exit.country),
          };
          final protocols = {
            first.protocol.toLowerCase(),
            middle.protocol.toLowerCase(),
            exit.protocol.toLowerCase(),
          };
          if (countries.length != 3 || protocols.length != 3) continue;

          // GHOST: require 3 different continents
          if (ghostPreset) {
            final continents = {
              _continent(first.country),
              _continent(middle.country),
              _continent(exit.country),
            };
            if (continents.length != 3) continue;
          }

          final createdAt = now;
          return Gateway(
            id: 'gateway_${now.microsecondsSinceEpoch}',
            hops: [
              _hop(1, first, createdAt),
              _hop(2, middle, createdAt),
              _hop(3, exit, createdAt),
            ],
            createdAt: createdAt,
            expiresAt: createdAt.add(const Duration(minutes: 7)),
          );
        }
      }
    }

    throw GatewayPlanningException(
        'No three-hop gateway satisfies the protocol and country rules.');
  }

  String? _continent(String countryCode) {
    final code = _country(countryCode);
    if (code == null) return null;
    return _continentByCountry[code];
  }

  List<VpnConfig> _rank(Iterable<VpnConfig> configs) {
    final sorted = configs.toList()
      ..sort((a, b) {
        final score = b.reputationScore.compareTo(a.reputationScore);
        if (score != 0) return score;
        return a.pingMs.compareTo(b.pingMs);
      });

    final randomTop = sorted.take(10).toList()..shuffle(_random);
    return [...randomTop, ...sorted.skip(randomTop.length)];
  }

  HopConfig _hop(int number, VpnConfig config, DateTime createdAt) {
    return HopConfig(
      id: '${config.id}_hop_$number',
      hopNumber: number,
      protocol: config.protocol,
      country: config.country,
      configId: config.id,
      createdAt: createdAt,
    );
  }

  static String? _country(String value) {
    final normalized = value.trim().toLowerCase();
    if (normalized.isEmpty || normalized == '-' || normalized == 'unknown') {
      return null;
    }
    return _countryAliases[normalized] ?? normalized;
  }
}
