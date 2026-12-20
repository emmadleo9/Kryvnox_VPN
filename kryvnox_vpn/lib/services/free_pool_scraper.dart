import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;

import '../models/vpn_config.dart';
import '../native/kryvnox_core_ffi.dart';
import 'sources.dart';

/// Result of a scrape run for one source.
class ScrapeResult {
  final VpnSource source;
  final int fetched;
  final int stored;
  final String? error;
  final List<VpnConfig> configs;

  ScrapeResult(
    this.source, {
    this.fetched = 0,
    this.stored = 0,
    this.error,
    this.configs = const [],
  });
}

/// Scrapes every enabled [VpnSource], parses live VPN configs out of the
/// raw payloads, and returns ready-to-store [VpnConfig]s.
///
/// Each protocol has its own dedicated parser. Subscription bodies are
/// Base64-decoded as a whole before being split into individual URIs.
class FreePoolScraper {
  static const _timeout = Duration(seconds: 15);
  final http.Client _client;

  final Future<bool> Function(VpnConfig config)? onConfig;

  FreePoolScraper({this.onConfig, http.Client? client})
      : _client = client ?? http.Client();

  /// Scrape one source with an 8-second timeout.
  Future<ScrapeResult> scrapeSource(
    VpnSource source, {
    int maxPerSource = 500,
  }) async {
    if (maxPerSource < 1) {
      throw ArgumentError.value(maxPerSource, 'maxPerSource');
    }

    try {
      final resp = await _client.get(
        Uri.parse(source.url),
        headers: {'User-Agent': 'Kryvnox/1.0'},
      ).timeout(_timeout);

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
      return ScrapeResult(
        source,
        fetched: configs.length,
        stored: stored,
        configs: configs,
      );
    } on TimeoutException {
      return ScrapeResult(source, error: 'Failed - timeout');
    } on SocketException catch (e) {
      return ScrapeResult(source, error: 'network: ${e.message}');
    } catch (e) {
      return ScrapeResult(source, error: '$e');
    }
  }

  /// Scrape all enabled sources sequentially with per-source timeouts.
  /// When [forceHttps] is true, any source whose URL is not HTTPS is skipped.
  Future<List<ScrapeResult>> scrapeAll({
    int maxPerSource = 500,
    bool forceHttps = false,
  }) async {
    final results = <ScrapeResult>[];
    for (final source in VpnSources.enabled) {
      if (forceHttps && !source.url.startsWith('https://')) {
        results.add(ScrapeResult(
          source,
          error: 'skipped — non-HTTPS source (Force HTTPS enabled)',
        ));
        continue;
      }
      results.add(
        await scrapeSource(source, maxPerSource: maxPerSource),
      );
    }
    return results;
  }

  /// Concurrently probes extracted (host, port) endpoints from [configs]
  /// using the Rust/Tokio native prober via FFI. Returns a map of config id
  /// to pingMs (-1 if unreachable). This runs hundreds of socket/TLS probes
  /// concurrently in native code with zero GC overhead, far faster than
  /// per-config Dart HTTP checks.
  ///
  /// Returns an empty map if the native library is unavailable or no configs
  /// have extractable endpoints.
  Map<String, int> probeConfigs(List<VpnConfig> configs) {
    final targets = <Map<String, dynamic>>[];
    for (final c in configs) {
      final extracted = extractHostPort(c);
      if (extracted == null) continue;
      targets.add({
        'id': c.id,
        'host': extracted.$1,
        'port': extracted.$2,
      });
    }
    if (targets.isEmpty) return const {};

    final result = KryvnoxCoreFfi.instance.probeEndpoints(
      targets,
      timeoutMs: 1500,
      concurrency: 64,
    );
    return result;
  }

  // ========================================================================
  // Parsing — one dedicated parser per protocol family
  // ========================================================================

  List<VpnConfig> parse(
    VpnSource source,
    String body, {
    int maxConfigs = 500,
  }) {
    if (maxConfigs < 1) {
      throw ArgumentError.value(maxConfigs, 'maxConfigs');
    }

    // For Base64 subscription sources, decode the whole body first,
    // then split into individual URIs.
    String toParse = body.trim();
    if (source.format == 'base64_sub') {
      final decoded = _decodeBase64Str(toParse);
      if (decoded != null && decoded.contains('://')) {
        toParse = decoded;
      }
    }

    switch (source.format) {
      case 'vpngate_csv':
        return _parseVpngateCsv(toParse, maxConfigs);
      case 'plain_links':
        return _parsePlainLinks(toParse, source, maxConfigs);
      case 'base64_sub':
        return _parsePlainLinks(toParse, source, maxConfigs);
      default:
        throw ArgumentError.value(source.format, 'source.format');
    }
  }

  // ------------------------------------------------------------------
  // VPNGate CSV — OpenVPN inline profiles with ping, score, auth, CA cert
  // ------------------------------------------------------------------

  List<VpnConfig> _parseVpngateCsv(String body, int maxConfigs) {
    final out = <VpnConfig>[];
    final lines = const LineSplitter().convert(body);
    for (final line in lines.skip(1)) {
      if (out.length >= maxConfigs) break;
      if (line.startsWith('#') || line.trim().isEmpty) continue;

      final cells = _splitCsv(line);
      if (cells.length < 15) continue;

      final host = cells[1];
      final port = cells[2];
      final ping = int.tryParse(cells[4]);
      final country = cells[5];
      final name = cells[6];
      final base64Ovpn = cells[14];

      // DISCARD dead servers: ping == 0 or ping > 5000
      if (ping == null || ping == 0 || ping > 5000) continue;

      // Untrusted feed: cap the base64 profile size before decoding.
      if (base64Ovpn.isEmpty || base64Ovpn.length > 64 * 1024) continue;

      final rawConfig = _decodeBase64Str(base64Ovpn);
      if (rawConfig == null) continue;

      // Must be a valid OpenVPN config with inline CA cert
      if (!RegExp(
        r'^remote\s+\S+\s+\d+',
        caseSensitive: false,
        multiLine: true,
      ).hasMatch(rawConfig)) {
        continue;
      }
      if (!RegExp(
        r'^<ca>\s*$',
        caseSensitive: false,
        multiLine: true,
      ).hasMatch(rawConfig)) {
        continue;
      }

      // Inject auth credentials for VPNGate
      final authInjected = _injectVpngateAuth(rawConfig);
      if (authInjected == null) continue;

      final computedScore = (100 - (ping / 10)).clamp(0, 99).round();

      final id = _stableId('vpngate', '$host:$port');
      out.add(VpnConfig(
        id: id,
        name: '$name ($country)',
        protocol: 'openvpn',
        country: country,
        rawConfig: authInjected,
        pingMs: ping,
        reputationScore: computedScore,
        lastSeen: DateTime.now(),
      ));
    }
    return out;
  }

  /// Injects username="vpn", password="vpn" auth-user-pass into a VPNGate
  /// OpenVPN config and ensures the CA cert is embedded. Skips if no CA cert.
  ///
  /// Dangerous directives that could execute code, redirect traffic to
  /// attacker-controlled paths, or alter routing are stripped before the
  /// config is ever passed to the OpenVPN engine.
  static const _bannedOvpnDirectives = <String>{
    'script-security',
    'up',
    'down',
    'ipchange',
    'route-up',
    'route-pre-down',
    'dns-updown',
    'learn-address',
    'client-connect',
    'client-disconnect',
    'tls-verify',
    'tls-crypt-v2-verify',
    'auth-user-pass-verify',
    'plugin',
    'askpass',
    'auth-retry',
    'management',
    'management-client',
    'management-external-key',
    'management-hold',
    'management-up-down',
    'engine',
    'http-proxy',
    'socks-proxy',
    'config',
    'setenv',
    'setenv-safe',
  };

  static final _ovpnWhitespace = RegExp(r'\s+');

  /// Extracts the normalized OpenVPN directive name from a config line,
  /// stripping an optional leading `--`. Returns empty for blank/comment lines.
  static String _ovpnDirectiveToken(String trimmedLine) {
    if (trimmedLine.isEmpty ||
        trimmedLine.startsWith('#') ||
        trimmedLine.startsWith(';')) {
      return '';
    }
    var token = trimmedLine.split(_ovpnWhitespace).first.toLowerCase();
    if (token.startsWith('--')) {
      token = token.substring(2);
    }
    return token;
  }

  String? _injectVpngateAuth(String ovpn) {
    final lines = <String>[];
    var hasCa = false;
    var hasAuthUserPass = false;
    for (final line in const LineSplitter().convert(ovpn)) {
      final trimmed = line.trim();
      final lower = trimmed.toLowerCase();
      if (lower.startsWith('<ca>')) {
        hasCa = true;
      }
      final directive = _ovpnDirectiveToken(trimmed);
      if (directive.isNotEmpty && _bannedOvpnDirectives.contains(directive)) {
        // Drop attacker-controlled script/proxy/management/env directives.
        continue;
      }
      if (directive == 'auth-user-pass') {
        hasAuthUserPass = true;
      }
      lines.add(line);
    }
    if (!hasCa) return null;

    if (!hasAuthUserPass) {
      lines.add('auth-user-pass');
    }
    lines.add('username vpn');
    lines.add('password vpn');
    return lines.join('\n');
  }

  // ------------------------------------------------------------------
  // Plain links — one URI per line, routed to per-protocol parsers
  // ------------------------------------------------------------------

  List<VpnConfig> _parsePlainLinks(
      String body, VpnSource source, int maxConfigs) {
    final out = <VpnConfig>[];
    for (final line in const LineSplitter().convert(body)) {
      if (out.length >= maxConfigs) break;
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      try {
        final config = _parseLink(trimmed, source);
        if (config != null) out.add(config);
      } catch (_) {
        // Skip individual link failures, never crash the whole list
        continue;
      }
    }
    return out;
  }

  /// Parse one URI into a VpnConfig using a dedicated parser per scheme.
  ///
  /// Enforces a hard size limit: server feeds are untrusted input, and an
  /// oversized payload could exhaust memory or smuggle extra config text.
  VpnConfig? _parseLink(String uri, VpnSource source) {
    // Reject oversized / hostile URIs before any parsing work.
    if (uri.length > 4096) return null;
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
      case 'amneziawg':
      case 'awg':
        protocol = 'amneziawg';
        break;
      case 'wireguard':
      case 'wg':
        protocol = 'wireguard';
        break;
      case 'socks':
      case 'socks5':
        return null;
      default:
        return null;
    }

    // VMess: decode base64 JSON payload
    if (scheme == 'vmess') {
      final payload = uri.substring('vmess://'.length).split('#').first.trim();
      try {
        final decoded = _decodeBase64Str(payload) ?? '';
        final json = jsonDecode(decoded) as Map<String, dynamic>;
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
          country = _flagToCountry(host);
        }
      } catch (_) {
        return null;
      }
      return _make(source, protocol, country, name, uri);
    }

    // WireGuard-family links: either a key@host:port?params URI (kept
    // as-is; converted to INI at connect time) or a base64 whole-.conf
    // blob (decoded now so downstream INI parsers can use it).
    if (protocol == 'wireguard' || protocol == 'amneziawg') {
      final fragmentIndex = uri.indexOf('#');
      final rawName =
          fragmentIndex >= 0 ? uri.substring(fragmentIndex + 1) : '';
      String decodedName = rawName;
      try {
        decodedName = Uri.decodeComponent(rawName);
      } catch (_) {}
      final authority = uri
          .substring(uri.indexOf('://') + 3,
              fragmentIndex >= 0 ? fragmentIndex : uri.length)
          .split('?')
          .first;
      if (!authority.contains('@') &&
          RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(authority)) {
        final decoded = _decodeBase64Str(authority);
        if (decoded != null && decoded.toLowerCase().contains('[interface]')) {
          return _make(source, protocol, _flagToCountry(decodedName),
              decodedName, decoded.trim());
        }
        return null;
      }
      final parsedUri = Uri.tryParse(uri);
      if (parsedUri == null || parsedUri.host.isEmpty) return null;
      int wgPort;
      try {
        wgPort = parsedUri.hasPort ? parsedUri.port : 51820;
      } on FormatException {
        return null;
      }
      if (wgPort < 1 || wgPort > 65535) return null;
      final wgQuery = <String, String>{
        for (final entry in parsedUri.queryParameters.entries)
          entry.key.toLowerCase(): entry.value,
      };
      if ((parsedUri.userInfo.isEmpty &&
              (wgQuery['privatekey'] ?? '').isEmpty) ||
          (wgQuery['publickey'] ?? '').isEmpty ||
          (wgQuery['address'] ?? '').isEmpty) {
        return null;
      }
      return _make(
          source, protocol, _flagToCountry(decodedName), decodedName, uri);
    }

    // All other URI schemes: userinfo@host:port?params#name
    final parsedUri = Uri.tryParse(uri);
    if (parsedUri == null || parsedUri.host.isEmpty || !parsedUri.hasPort) {
      return null;
    }
    int port;
    try {
      port = parsedUri.port;
    } on FormatException {
      return null;
    }
    if (port < 1 || port > 65535) return null;

    // Skip insecure configs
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
        if (version == null || version < 1 || version > 3) return null;
        if (version > 1 && parsedUri.userInfo.isEmpty) return null;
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

    // Extract name from fragment
    final hash = uri.indexOf('#');
    if (hash > 0) {
      final encodedName = uri.substring(hash + 1);
      if (encodedName.length > 256) {
        // Hostile/unreasonably long fragment — drop the config.
        return null;
      }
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

  // ========================================================================
  // Helpers
  // ========================================================================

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

  /// Extracts (host, port) from a parsed [VpnConfig] for latency probing.
  static (String, int)? extractHostPort(VpnConfig config) {
    final raw = config.rawConfig.trim();
    final proto = config.protocol.toLowerCase();
    if (proto == 'openvpn') {
      final m =
          RegExp(r'^remote\s+(\S+)\s+(\d+)', multiLine: true).firstMatch(raw);
      if (m != null) {
        final port = int.tryParse(m.group(2)!);
        if (port != null && port > 0 && port <= 65535) {
          return (m.group(1)!, port);
        }
      }
      return null;
    }
    if (proto == 'wireguard') {
      final m = RegExp(r'^Endpoint\s*=\s*([^\s:#;]+):(\d+)',
              multiLine: true, caseSensitive: false)
          .firstMatch(raw);
      if (m != null) {
        final port = int.tryParse(m.group(2)!);
        if (port != null && port > 0 && port <= 65535) {
          return (m.group(1)!, port);
        }
      }
      return null;
    }
    if (proto == 'vmess') {
      try {
        final payload = raw.substring(raw.indexOf('://') + 3).split('#').first;
        final decoded =
            utf8.decode(base64Url.decode(base64Url.normalize(payload)));
        final map = jsonDecode(decoded);
        if (map is Map<String, dynamic>) {
          final host = '${map['add'] ?? ''}'.trim();
          final port = int.tryParse('${map['port']}');
          if (host.isNotEmpty && port != null && port > 0 && port <= 65535) {
            return (host, port);
          }
        }
      } catch (_) {}
      return null;
    }
    final uri = Uri.tryParse(raw);
    if (uri != null && uri.host.isNotEmpty && uri.hasPort) {
      return (uri.host, uri.port);
    }
    return null;
  }

  void dispose() => _client.close();
}
