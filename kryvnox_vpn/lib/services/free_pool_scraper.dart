import 'dart:async';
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
  static const _timeout = Duration(seconds: 30);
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
      if (configs.isEmpty) {
        return ScrapeResult(
          source,
          error: 'Feed returned no supported VPN configurations.',
        );
      }

      var stored = 0;
      if (onConfig != null) {
        for (final c in configs) {
          if (await onConfig!(c)) stored++;
        }
      }
      return ScrapeResult(source, fetched: configs.length, stored: stored);
    } on TimeoutException {
      return ScrapeResult(source, error: 'request timed out after 30 seconds');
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
        throw ArgumentError.value(source.format, 'source.format');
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
      final rawConfig = _decodeBase64Str(base64Ovpn);
      if (rawConfig == null ||
          !RegExp(
            r'^remote\s+\S+\s+\d+',
            caseSensitive: false,
            multiLine: true,
          ).hasMatch(rawConfig) ||
          !RegExp(
            r'^<ca>\s*$',
            caseSensitive: false,
            multiLine: true,
          ).hasMatch(rawConfig)) {
        continue;
      }

      final id = _stableId('vpngate', '$host:$port');
      out.add(VpnConfig(
        id: id,
        name: '$name ($country)',
        protocol: 'openvpn',
        country: country,
        rawConfig: rawConfig,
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
    final parsedUri = Uri.tryParse(uri);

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
        final host = json['add']?.toString() ?? '';
        final port = int.tryParse('${json['port']}');
        final uuid = json['id']?.toString() ?? '';
        final security = (json['scy'] ?? 'auto').toString().toLowerCase();
        final tls = (json['tls'] ?? '').toString().toLowerCase() == 'tls';
        const supportedSecurity = {
          'auto',
          'none',
          'zero',
          'aes-128-cfb',
          'aes-128-gcm',
          'chacha20-poly1305',
        };
        if (host.isEmpty ||
            port == null ||
            port < 1 ||
            port > 65535 ||
            uuid.isEmpty ||
            !supportedSecurity.contains(security) ||
            (security == 'none' && !tls)) {
          return null;
        }
        name = (json['ps'] ?? json['remark'] ?? '').toString();
        country = _flagToCountry(name);
        if (country == 'Unknown') {
          country = _flagToCountry(json['add']?.toString() ?? '');
        }
      } catch (_) {
        return null;
      }
      return _make(source, protocol, country, name, uri);
    }

    if (parsedUri == null || parsedUri.host.isEmpty || !parsedUri.hasPort) {
      return null;
    }
    late final int port;
    try {
      port = parsedUri.port;
    } on FormatException {
      return null;
    }
    if (port < 1 ||
        port > 65535 ||
        (parsedUri.userInfo.isEmpty && scheme != 'shadowtls')) {
      return null;
    }

    final query = parsedUri.queryParameters;
    if (query['insecure'] == '1' || query['allowInsecure'] == '1') {
      return null;
    }
    switch (scheme) {
      case 'vless':
        final security = (query['security'] ?? '').toLowerCase();
        if (security != 'tls' &&
            (security != 'reality' || (query['pbk'] ?? '').isEmpty)) {
          return null;
        }
        break;
      case 'ss':
        var credentials = parsedUri.userInfo;
        if (!credentials.contains(':')) {
          credentials = _decodeBase64Str(credentials) ?? '';
        }
        final separator = credentials.indexOf(':');
        const secureMethods = {
          'aes-128-gcm',
          'aes-192-gcm',
          'aes-256-gcm',
          'chacha20-ietf-poly1305',
          'xchacha20-ietf-poly1305',
          '2022-blake3-aes-128-gcm',
          '2022-blake3-aes-256-gcm',
          '2022-blake3-chacha20-poly1305',
        };
        if (separator <= 0 ||
            separator == credentials.length - 1 ||
            !secureMethods.contains(credentials.substring(0, separator))) {
          return null;
        }
        if (query.containsKey('plugin')) return null;
        break;
      case 'shadowtls':
        final version = int.tryParse(query['version'] ?? '1');
        if (version == null ||
            version < 1 ||
            version > 3 ||
            (version > 1 && parsedUri.userInfo.isEmpty)) {
          return null;
        }
        break;
      case 'tuic':
        final parts = parsedUri.userInfo.split(':');
        if (parts.length != 2 || parts.any((part) => part.isEmpty)) {
          return null;
        }
        break;
      case 'trojan':
      case 'hysteria2':
      case 'hy2':
      case 'anytls':
        break;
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
      country = _flagToCountry(name.isNotEmpty ? name : parsedUri.host);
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
    final payload =
        uri.substring(uri.indexOf('://') + 3).split(RegExp(r'[?#]')).first;
    final at = payload.lastIndexOf('@');
    final userInfo = at < 0 ? payload : payload.substring(0, at);
    final credentials =
        userInfo.contains(':') ? userInfo : (_decodeBase64Str(userInfo) ?? '');
    return credentials.split(':').first.startsWith('2022-');
  }

  // ------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------

  String? _decodeBase64Str(String s) {
    try {
      final cleaned = s
          .replaceAll('\n', '')
          .replaceAll('\r', '')
          .replaceAll('-', '+')
          .replaceAll('_', '/')
          .trim();
      final normalized = cleaned.length % 4 == 0
          ? cleaned
          : cleaned.padRight(cleaned.length + (4 - cleaned.length % 4), '=');
      return utf8.decode(base64.decode(normalized), allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  String _stableId(String namespace, String value) {
    var hash = 0x811c9dc5;
    for (final unit in value.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0xffffffff;
    }
    return '${namespace}_${hash.toRadixString(16).padLeft(8, '0')}';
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

  /// Extracts an ISO country code from a flag emoji in the config name.
  String _flagToCountry(String text) {
    const flags = {
      '🇺🇸': 'us',
      '🇬🇧': 'gb',
      '🇩🇪': 'de',
      '🇫🇷': 'fr',
      '🇯🇵': 'jp',
      '🇰🇷': 'kr',
      '🇸🇬': 'sg',
      '🇭🇰': 'hk',
      '🇳🇱': 'nl',
      '🇨🇦': 'ca',
      '🇦🇪': 'ae',
      '🇵🇰': 'pk',
      '🇮🇳': 'in',
      '🇷🇺': 'ru',
      '🇧🇷': 'br',
      '🇦🇺': 'au',
      '🇹🇷': 'tr',
      '🇻🇳': 'vn',
      '🇮🇩': 'id',
      '🇹🇭': 'th',
    };
    for (final entry in flags.entries) {
      if (text.contains(entry.key)) return entry.value;
    }
    final runes = text.runes.toList();
    for (var index = 0; index + 1 < runes.length; index++) {
      final first = runes[index];
      final second = runes[index + 1];
      if (first >= 0x1f1e6 &&
          first <= 0x1f1ff &&
          second >= 0x1f1e6 &&
          second <= 0x1f1ff) {
        return String.fromCharCodes([
          first - 0x1f1e6 + 0x41,
          second - 0x1f1e6 + 0x41,
        ]).toLowerCase();
      }
    }
    return 'Unknown';
  }

  void dispose() => _client.close();
}
