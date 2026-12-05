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
  };

  static const hopThreeProtocols = {
    'trojan',
    'shadowtls',
  };

  static const nearbyEntryCountries = {
    'pakistan',
    'uae',
    'singapore',
  };
  static const _countryAliases = {
    'pk': 'pakistan',
    'ae': 'uae',
    'uae': 'uae',
    'united arab emirates': 'uae',
    'sg': 'singapore',
  };

  GatewayPlanner({Random? random}) : _random = random ?? Random.secure();

  final Random _random;

  Gateway plan(
    List<VpnConfig> configs, {
    required DateTime now,
    Set<String> nearbyCountries = nearbyEntryCountries,
    int minimumReputation = 0,
  }) {
    final candidates = configs.where((config) {
      return config.rawConfig.trim().isNotEmpty &&
          config.failCount < 2 &&
          config.reputationScore >= minimumReputation &&
          _country(config.country) != null;
    }).toList();

    final firstHops = _rank(
      candidates.where((c) =>
          hopOneProtocols.contains(c.protocol.toLowerCase()) &&
          nearbyCountries.map(_country).contains(_country(c.country))),
    );
    final middleHops = _rank(
      candidates
          .where((c) => hopTwoProtocols.contains(c.protocol.toLowerCase())),
    );
    final exitHops = _rank(
      candidates
          .where((c) => hopThreeProtocols.contains(c.protocol.toLowerCase())),
    );

    if (firstHops.isEmpty) {
      throw GatewayPlanningException(
          'No healthy Hop 1 config is available in a nearby country.');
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
