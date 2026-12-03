import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;

import '../models/vpn_config.dart';
import 'sources.dart';

/// Result of a scrape run for one source.
class ScrapeResult {
  final VpnSource source;
  final int fetched;
  final int stored;
  final String? error;

  ScrapeResult(this.source, {this.fetched = 0, this.stored = 0, this.error});
}

/// Scrapes every enabled [VpnSource], parses live VPN configs out of the
/// raw payloads, and returns ready-to-store [VpnConfig]s.
///
/// "We never trust a free server" — every config comes back raw and
/// untested; reputation scoring happens elsewhere (PLAN_V2 Code 2).
class FreePoolScraper {
  static const _timeout = Duration(seconds: 20);
  final http.Client _client;

  /// Optional callback so the caller can persist each config as it lands.
  final Future<bool> Function(VpnConfig config)? onConfig;

  FreePoolScraper({this.onConfig, http.Client? client})
      : _client = client ?? http.Client();

  /// Scrape one source and return parsed configs.
  Future<ScrapeResult> scrapeSource(
    VpnSource source, {
    int maxPerSource = 500,
  }) async {
    if (maxPerSource < 1) {
      throw ArgumentError.value(maxPerSource, 'maxPerSource');
    }

    try {
      final resp = await _client.get(Uri.parse(source.url),
          headers: {'User-Agent': 'Kryvnox/0.1'}).timeout(_timeout);

      if (resp.statusCode != 200) {
        return ScrapeResult(source, error: 'HTTP ${resp.statusCode}');
      }

      final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
      final configs = parse(source, body, maxConfigs: maxPerSource);

      var stored = 0;
      if (onConfig != null) {
        for (final c in configs) {
          if (await onConfig!(c)) stored++;
        }
      }
      return ScrapeResult(source, fetched: configs.length, stored: stored);
    } on SocketException catch (e) {
      return ScrapeResult(source, error: 'network: ${e.message}');
    } catch (e) {
      return ScrapeResult(source, error: '$e');
    }
  }

  /// Scrape all enabled sources, capped so we don't blow up the pool.
  Future<List<ScrapeResult>> scrapeAll({int maxPerSource = 500}) async {
    final results = <ScrapeResult>[];
    for (final source in VpnSources.enabled) {
      results.add(
        await scrapeSource(source, maxPerSource: maxPerSource),
      );
    }
    return results;
  }

  /// Cap-aware single-source scrape (used by scrapeAll).
  // ------------------------------------------------------------------
  // Parsing
  // ------------------------------------------------------------------

  /// Parse a source payload into VpnConfigs based on its declared format.
  List<VpnConfig> parse(
    VpnSource source,
    String body, {
    int maxConfigs = 500,
  }) {
    if (maxConfigs < 1) {
      throw ArgumentError.value(maxConfigs, 'maxConfigs');
    }
    switch (source.format) {
      case 'vpngate_csv':
        return _parseVpngateCsv(body, maxConfigs);
      case 'base64_sub':
        return _parseBase64Sub(body, source, maxConfigs);
      case 'plain_links':
        return _parsePlainLinks(body, source, maxConfigs);
      default:
        return _parsePlainLinks(body, source, maxConfigs);
    }
  }

  /// VPNGate CSV: first line is `# <headers>`, rows have inline base64 ovpn.
  List<VpnConfig> _parseVpngateCsv(String body, int maxConfigs) {
    final out = <VpnConfig>[];
    final lines = const LineSplitter().convert(body);
    for (final line in lines.skip(1)) {
      if (out.length >= maxConfigs) break;
      if (line.startsWith('#') || line.trim().isEmpty) continue;
      final cells = _splitCsv(line);
      if (cells.length < 15) continue;
      final host = cells[1]; // IP/hostname
      final port = cells[2];
      final score = int.tryParse(cells[3]) ?? 0;
      final ping = int.tryParse(cells[4]) ?? 9999;
      final country = cells[5];
      final name = cells[6];
      final base64Ovpn = cells[14];

      final id = _stableId('vpngate', '$host:$port');
      out.add(VpnConfig(
        id: id,
        name: '$name ($country)',
        protocol: 'openvpn',
        country: country,
        rawConfig: _decodeBase64Str(base64Ovpn) ?? '',
        pingMs: ping,
        reputationScore: score.clamp(0, 100),
        lastSeen: DateTime.now(),
      ));
    }
    return out;
  }

  /// Base64 subscription: whole body is base64 of newline-separated URIs.
  List<VpnConfig> _parseBase64Sub(
      String body, VpnSource source, int maxConfigs) {
    final decoded = _decodeBase64Str(body.trim());
    if (decoded != null && decoded.contains('://')) {
      return _parsePlainLinks(decoded, source, maxConfigs);
    }
    // Some "base64" lists are actually plain links already.
    return _parsePlainLinks(body, source, maxConfigs);
  }

  /// Plain link list with one supported proxy URI per line.
  List<VpnConfig> _parsePlainLinks(
      String body, VpnSource source, int maxConfigs) {
    final out = <VpnConfig>[];
    for (var line in const LineSplitter().convert(body)) {
      if (out.length >= maxConfigs) break;
      line = line.trim();
      if (line.isEmpty) continue;
      final config = _parseLink(line, source);
      if (config != null) out.add(config);
    }
    return out;
  }

  /// Parse one URI into a VpnConfig.
  VpnConfig? _parseLink(String uri, VpnSource source) {
    final scheme = uri.split('://').first.toLowerCase();
    String? protocol;
    String country = 'Unknown';
    String name = '';

    switch (scheme) {
      case 'vless':
        protocol = 'vless';
        break;
      case 'vmess':
        protocol = 'vmess';
        break;
      case 'trojan':
        protocol = 'trojan';
        break;
      case 'ss':
        protocol = _isShadowsocks2022(uri) ? 'shadowsocks2022' : 'shadowsocks';
        break;
      case 'hy2':
      case 'hysteria2':
        protocol = 'hysteria2';
        break;
      case 'anytls':
        protocol = 'anytls';
        break;
      case 'shadowtls':
        protocol = 'shadowtls';
        break;
      case 'tuic':
        protocol = 'tuic';
        break;
      case 'socks':
      case 'socks5':
        return null; // not a VPN, skip
      default:
        return null;
    }

    // vmess:// base64 json with country/name fields
    if (scheme == 'vmess') {
      final payload = uri.substring('vmess://'.length).trim();
      try {
        final json =
            jsonDecode(_decodeBase64Str(payload) ?? '') as Map<String, dynamic>;
        name = (json['ps'] ?? json['remark'] ?? '').toString();
          country = _flagToCountry(name);
          if (country == 'Unknown') {
            country = _flagToCountry(json['add']?.toString() ?? '');
          }
      } catch (_) {
        // fall through, name stays blank
      }
      return _make(source, protocol, country, name, uri);
    }

    // vless/trojan/ss: userinfo@host:port?params#name
    final hash = uri.indexOf('#');
    if (hash > 0) {
      final encodedName = uri.substring(hash + 1);
      try {
        name = Uri.decodeComponent(encodedName);
      } on ArgumentError {
        name = encodedName;
      }
      final at = uri.indexOf('@');
      if (at > 0) {
        final hostPart = uri.substring(at + 1, hash);
        final colon = hostPart.indexOf(':');
        if (colon > 0) {
          country = _flagToCountry(name.isNotEmpty ? name : hostPart);
        }
      }
    }
    return _make(source, protocol, country, name, uri);
  }

  VpnConfig _make(VpnSource source, String protocol, String country,
      String name, String uri) {
    final id = _stableId(source.id, uri);
    return VpnConfig(
      id: id,
      name: name.isEmpty ? '${source.name} · $protocol' : name,
      protocol: protocol,
      country: country,
      rawConfig: uri,
      lastSeen: DateTime.now(),
    );
  }

  bool _isShadowsocks2022(String uri) {
    final payload = uri
        .substring(uri.indexOf('://') + 3)
        .split(RegExp(r'[?#]'))
        .first;
    final at = payload.lastIndexOf('@');
    final userInfo = at < 0 ? payload : payload.substring(0, at);
    final credentials = userInfo.contains(':')
        ? userInfo
        : (_decodeBase64Str(userInfo) ?? '');
    return credentials.split(':').first.startsWith('2022-');
  }

  // ------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------

  String? _decodeBase64Str(String s) {
    try {
      final cleaned = s.replaceAll('\n', '').replaceAll('\r', '').trim();
      final normalized = cleaned.length % 4 == 0
          ? cleaned
          : cleaned.padRight(cleaned.length + (4 - cleaned.length % 4), '=');
      return utf8.decode(base64.decode(normalized), allowMalformed: true);
    } catch (_) {
      return null;
    }

    String _stableId(String namespace, String value) {
      var hash = 0x811c9dc5;
      for (final unit in value.codeUnits) {
        hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
      }
      return '${namespace}_${hash.toRadixString(16).padLeft(8, '0')}';
    }
  }

  /// Minimal CSV split that respects quoted fields.
  List<String> _splitCsv(String line) {
    final out = <String>[];
    var cur = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        inQuotes = !inQuotes;
      } else if (ch == ',' && !inQuotes) {
        out.add(cur.toString());
        cur = StringBuffer();
      } else {
        cur.write(ch);
      }
    }
    out.add(cur.toString());
    return out;
  }

  /// Rough country inference from flag emoji / hostname TLD / name text.
  String _flagToCountry(String text) {
    const flags = {
      '🇺🇸': 'United States',
      '🇬🇧': 'United Kingdom',
      '🇩🇪': 'Germany',
      '🇫🇷': 'France',
      '🇯🇵': 'Japan',
      '🇰🇷': 'South Korea',
      '🇸🇬': 'Singapore',
      '🇭🇰': 'Hong Kong',
      '🇳🇱': 'Netherlands',
      '🇨🇦': 'Canada',
      '🇦🇪': 'UAE',
      '🇵🇰': 'Pakistan',
      '🇮🇳': 'India',
      '🇷🇺': 'Russia',
      '🇧🇷': 'Brazil',
      '🇦🇺': 'Australia',
      '🇹🇷': 'Turkey',
    };
    for (final entry in flags.entries) {
      if (text.contains(entry.key)) return entry.value;
    }
    return 'Unknown';
  }

  void dispose() => _client.close();
}
