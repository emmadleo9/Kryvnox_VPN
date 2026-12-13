import 'dart:convert';
import 'dart:io';

import '../models/app_profile.dart';
import '../models/vpn_config.dart';

class SingBoxConfigException implements Exception {
  SingBoxConfigException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SingBoxConfigBuilder {
  static const _middleProtocols = {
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
  static const _exitProtocols = {'trojan', 'shadowtls'};

  /// Per-app split-tunnel rules carried on the builder instance so they are
  /// available to both buildGateway() and buildSingleHop().
  List<String> splitTunnelBypass = const [];
  List<String> splitTunnelOnly = const [];

  /// DNS section for the bundled libbox (sing-box >= 1.12 typed format):
  /// the `server` of an https DNS server is a bare IP/host — passing a
  /// full URL makes sing-box treat it as a domain name and fail with
  /// "missing domain resolver for domain server address".
  static Map<String, dynamic> _dnsSection() => {
        'servers': [
          {
            'type': 'https',
            'tag': 'secure-dns',
            'server': '1.1.1.1',
            'path': '/dns-query',
          },
        ],
        'final': 'secure-dns',
        'strategy': 'prefer_ipv4',
      };

  /// Hijacks DNS traffic entering the TUN into sing-box's own DNS section
  /// (DoH to 1.1.1.1) instead of forwarding UDP/53 to the exit server,
  /// which many free proxies cannot relay. Without this, name resolution
  /// through the tunnel hangs and egress-IP verification always fails.
  static const _dnsHijackRules = [
    {'protocol': 'dns', 'action': 'hijack-dns'},
  ];

  /// Builds the gateway config. [splitTunnelBypass] / [splitTunnelOnly]
  /// carry the per-app routing rules: when [splitTunnelOnly] is non-empty
  /// only those Android packages route through the tun; otherwise packages
  /// in [splitTunnelBypass] are excluded from it. Empty lists (the default)
  /// leave the tun unrestricted.
  Map<String, dynamic> buildGateway(
    List<VpnConfig> hops, {
    List<String> splitTunnelBypass = const [],
    List<String> splitTunnelOnly = const [],
  }) {
    if (hops.length != 3) {
      throw SingBoxConfigException(
          'A gateway must contain exactly three hops.');
    }
    if (hops.map((hop) => hop.id).toSet().length != 3) {
      throw SingBoxConfigException(
          'Gateway hops must use three different configs.');
    }
    if (hops.any((hop) => hop.rawConfig.trim().isEmpty)) {
      throw SingBoxConfigException('A gateway hop has an empty config.');
    }

    final firstProtocol = hops[0].protocol.toLowerCase();
    if (firstProtocol != 'wireguard' &&
        firstProtocol != 'amneziawg' &&
        firstProtocol != 'openvpn') {
      throw SingBoxConfigException(
        'Hop 1 currently requires a WireGuard or supported OpenVPN config.',
      );
    }
    if (!_middleProtocols.contains(hops[1].protocol.toLowerCase())) {
      throw SingBoxConfigException(
        'Hop 2 protocol "${hops[1].protocol}" is not supported by this engine.',
      );
    }
    if (!_exitProtocols.contains(hops[2].protocol.toLowerCase())) {
      throw SingBoxConfigException(
        'Hop 3 protocol "${hops[2].protocol}" is not supported by this engine.',
      );
    }

    final isWireGuardHop =
        firstProtocol == 'wireguard' || firstProtocol == 'amneziawg';
    final firstOutbound = isWireGuardHop
        ? _wireGuardEndpoint(
            normalizeWireGuardConfig(hops[0].rawConfig), 'hop-1')
        : _openVpnEndpoint(hops[0]);
    final outbounds = <Map<String, dynamic>>[
      if (!isWireGuardHop) firstOutbound,
      _proxyOutbound(hops[1], 'hop-2', 'hop-1'),
      _proxyOutbound(hops[2], 'hop-3', 'hop-2'),
      {'type': 'direct', 'tag': 'direct'},
    ];

    return {
      'log': {'level': 'warn'},
      'dns': _dnsSection(),
      // sing-box >= 1.11: WireGuard is an endpoint, not an outbound
      // (outbounds[].address is rejected as an unknown field).
      if (isWireGuardHop) 'endpoints': [firstOutbound],
      'inbounds': [
        {
          'type': 'tun',
          'tag': 'kryvnox-tun',
          'interface_name': 'kryvnox',
          'address': ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
          'mtu': 1280,
          'auto_route': true,
          'strict_route': true,
          'stack': 'system',
          // Per-app routing (Android keys; ignored elsewhere).
          if (splitTunnelOnly.isNotEmpty) 'include_package': splitTunnelOnly,
          if (splitTunnelOnly.isEmpty && splitTunnelBypass.isNotEmpty)
            'exclude_package': splitTunnelBypass,
        },
      ],
      'outbounds': outbounds,
      'route': {
        'rules': _dnsHijackRules,
        'auto_detect_interface': true,
        'default_domain_resolver': 'secure-dns',
        'final': 'hop-3',
      },
    };
  }

  Map<String, dynamic> _openVpnEndpoint(VpnConfig config) {
    final directives = <String, List<String>>{};
    final inline = <String, String>{};
    String? inlineTag;
    final inlineBody = StringBuffer();

    for (final sourceLine in const LineSplitter().convert(config.rawConfig)) {
      final line = sourceLine.trim();
      if (inlineTag != null) {
        if (line.toLowerCase() == '</$inlineTag>') {
          inline[inlineTag] = inlineBody.toString();
          inlineTag = null;
        } else {
          inlineBody.writeln(sourceLine);
        }
        continue;
      }
      final opening = RegExp(r'^<([a-zA-Z0-9_-]+)>$').firstMatch(line);
      if (opening != null) {
        inlineTag = opening.group(1)!.toLowerCase();
        inlineBody.clear();
        continue;
      }
      if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
        continue;
      }
      final parts = line.split(RegExp(r'\s+'));
      directives.putIfAbsent(parts.first.toLowerCase(), () => []).addAll(
        [parts.skip(1).join(' ')],
      );
    }
    if (inlineTag != null) {
      throw SingBoxConfigException(
          'OpenVPN config has an unclosed <$inlineTag> block.');
    }
    final remotes = directives['remote'] ?? const <String>[];
    if (remotes.isEmpty) {
      throw SingBoxConfigException(
          'OpenVPN config is missing a remote server.');
    }
    final remoteParts = remotes.first.split(RegExp(r'\s+'));
    if (remoteParts.length < 2) {
      throw SingBoxConfigException('OpenVPN remote must include a port.');
    }
    final port = int.tryParse(remoteParts[1]);
    if (port == null || port < 1 || port > 65535) {
      throw SingBoxConfigException('OpenVPN remote port is invalid.');
    }
    final proto = (remoteParts.length > 2
            ? remoteParts[2]
            : ((directives['proto']?.isNotEmpty ?? false)
                ? directives['proto']!.first
                : 'udp'))
        .toLowerCase();
    final network = proto.startsWith('tcp')
        ? 'tcp'
        : proto.startsWith('udp')
            ? 'udp'
            : '';
    if (network.isEmpty) {
      throw SingBoxConfigException(
          'OpenVPN transport "$proto" is unsupported.');
    }
    final certificate = inline['ca'];
    if (certificate == null || certificate.trim().isEmpty) {
      throw SingBoxConfigException(
        'OpenVPN config needs an inline CA certificate; external paths are unsupported.',
      );
    }

    final tls = <String, dynamic>{
      'certificate': [certificate.trim()]
    };
    final wrapType = inline.containsKey('tls-crypt')
        ? 'tls_crypt'
        : inline.containsKey('tls-auth')
            ? 'tls_auth'
            : null;
    if (wrapType != null) {
      final key = inline[wrapType == 'tls_crypt' ? 'tls-crypt' : 'tls-auth'];
      if (key == null || key.trim().isEmpty) {
        throw SingBoxConfigException('OpenVPN control-wrap key is empty.');
      }
      tls['control_wrap'] = {
        'type': wrapType,
        'key': [key.trim()],
        if (wrapType == 'tls_auth')
          'direction':
              directives['key-direction']?.first == '0' ? 'server' : 'client',
      };
    } else if (inline.containsKey('tls-crypt-v2')) {
      throw SingBoxConfigException('OpenVPN tls-crypt-v2 is not supported.');
    }

    final authUserPass = directives.containsKey('auth-user-pass');
    final isVpnGate = config.id.startsWith('vpngate_');
    if (authUserPass && !isVpnGate) {
      throw SingBoxConfigException(
        'OpenVPN config requires credentials that are not embedded.',
      );
    }
    if ((directives.containsKey('tls-auth') &&
            !inline.containsKey('tls-auth')) ||
        (directives.containsKey('tls-crypt') &&
            !inline.containsKey('tls-crypt'))) {
      throw SingBoxConfigException(
        'OpenVPN control-wrap key must be embedded in the config.',
      );
    }
    return {
      'type': 'openvpn-client',
      'tag': 'hop-1',
      'mode': 'tls',
      'server': remoteParts[0],
      'server_port': port,
      'network': network,
      'route_no_pull': true,
      'tls': tls,
      if (authUserPass) 'username': 'vpn',
      if (authUserPass) 'password': 'vpn',
      if (directives['cipher']?.isNotEmpty == true)
        'data_ciphers': [
          directives['cipher']!.first,
        ],
    };
  }

  String encodeGateway(
    List<VpnConfig> hops, {
    List<String> splitTunnelBypass = const [],
    List<String> splitTunnelOnly = const [],
  }) =>
      const JsonEncoder.withIndent('  ').convert(
        buildGateway(
          hops,
          splitTunnelBypass: splitTunnelBypass,
          splitTunnelOnly: splitTunnelOnly,
        ),
      );

  /// Builds a single-hop sing-box TUN configuration for any supported protocol
  /// (WireGuard, OpenVPN, VLESS, VMess, Shadowsocks, Trojan, Hysteria2, TUIC,
  /// AnyTLS, ShadowTLS). Used by desktop/Windows single-hop connections.
  Map<String, dynamic> buildSingleHop(VpnConfig config) {
    final raw = config.rawConfig.trim();
    if (raw.isEmpty) {
      throw SingBoxConfigException('Config "${config.name}" is empty.');
    }
    final proto = config.protocol.toLowerCase();
    final isWireGuard = proto == 'wireguard' || proto == 'amneziawg';
    final Map<String, dynamic> hopOutbound;
    if (isWireGuard) {
      hopOutbound = _wireGuardEndpoint(normalizeWireGuardConfig(raw), 'hop-1');
    } else if (proto == 'openvpn') {
      hopOutbound = _openVpnEndpoint(config);
    } else {
      hopOutbound = _proxyOutbound(config, 'hop-1', null);
    }

    return {
      'log': {'level': 'warn'},
      'dns': _dnsSection(),
      'inbounds': [
        {
          'type': 'tun',
          'tag': 'kryvnox-tun',
          'interface_name': 'kryvnox',
          'address': ['172.19.0.1/30', 'fdfe:dcba:9876::1/126'],
          'mtu': 1280,
          'auto_route': true,
          'strict_route': true,
          'stack': 'system',
          // Per-app routing (Android keys; ignored elsewhere).
          if (splitTunnelOnly.isNotEmpty) 'include_package': splitTunnelOnly,
          if (splitTunnelOnly.isEmpty && splitTunnelBypass.isNotEmpty)
            'exclude_package': splitTunnelBypass,
        },
      ],
      if (isWireGuard) 'endpoints': [hopOutbound],
      'outbounds': <Map<String, dynamic>>[
        if (!isWireGuard) hopOutbound,
        {'type': 'direct', 'tag': 'direct'},
      ],
      'route': {
        'rules': _dnsHijackRules,
        'auto_detect_interface': true,
        'default_domain_resolver': 'secure-dns',
        'final': 'hop-1',
      },
    };
  }

  String encodeSingleHop(VpnConfig config) =>
      const JsonEncoder.withIndent('  ').convert(buildSingleHop(config));

  static const _awgKeys = {
    'jc',
    'jmin',
    'jmax',
    's1',
    's2',
    's3',
    's4',
    'h1',
    'h2',
    'h3',
    'h4',
    'i1',
    'i2',
    'i3',
    'i4',
    'i5',
    'headerprotectionkey',
    'contentpaddingaddition',
    'randomtrailers',
    'disablecookies',
    'rekeyaftertime',
    'rekeytimeout',
    'rejectaftertime',
    'keepalivetimeout',
    'maxhandshakeattempts',
  };

  static String normalizeWireGuardConfig(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      throw SingBoxConfigException('WireGuard config is empty.');
    }
    if (text.toLowerCase().contains('[interface]')) {
      _rejectAmneziawgKeys(text);
      return text;
    }
    final schemeEnd = text.indexOf('://');
    if (schemeEnd <= 0) {
      throw SingBoxConfigException(
          'WireGuard config must be INI text or a wireguard:// URI.');
    }
    var rest = text.substring(schemeEnd + 3);
    final hashIndex = rest.indexOf('#');
    if (hashIndex >= 0) rest = rest.substring(0, hashIndex);
    final queryIndex = rest.indexOf('?');
    final authority = queryIndex >= 0 ? rest.substring(0, queryIndex) : rest;
    final queryString = queryIndex >= 0 ? rest.substring(queryIndex + 1) : '';
    final query = <String, String>{};
    if (queryString.isNotEmpty) {
      // Manual split + decodeComponent: Uri.splitQueryString decodes '+'
      // as a space, which corrupts base64 keys containing a literal '+'.
      for (final pair in queryString.split('&')) {
        final eq = pair.indexOf('=');
        if (eq <= 0) continue;
        query[_decodeComponent(pair.substring(0, eq)).toLowerCase()] =
            _decodeComponent(pair.substring(eq + 1));
      }
    }
    for (final key in _awgKeys) {
      if ((query[key] ?? '').isNotEmpty) {
        throw SingBoxConfigException(
            'AmneziaWG obfuscation parameter "$key" is not supported by the bundled engine.');
      }
    }
    // 'reserved' (WARP) and 'wnoise*' params are intentionally dropped:
    // desktop sing-box tests showed plain handshakes succeed without
    // them, while stale reserved values from scraped lists break the
    // handshake when sent.

    String? privateKey;
    String hostPort;
    final atIndex = authority.lastIndexOf('@');
    if (atIndex >= 0) {
      privateKey = _decodeComponent(authority.substring(0, atIndex));
      hostPort = authority.substring(atIndex + 1);
    } else if ((query['privatekey'] ?? '').isNotEmpty) {
      privateKey = query['privatekey'];
      hostPort = authority;
    } else {
      final decoded = _tryDecodeBase64Conf(authority);
      if (decoded == null) {
        throw SingBoxConfigException(
            'WireGuard URI is missing the private key.');
      }
      _rejectAmneziawgKeys(decoded);
      return decoded;
    }

    final endpoint = _parseHostPort(hostPort);
    final publicKey = query['publickey'] ?? '';
    final address = query['address'] ?? '';
    if ((privateKey ?? '').isEmpty || publicKey.isEmpty || address.isEmpty) {
      throw SingBoxConfigException(
          'WireGuard URI is missing the private key, public key, or address.');
    }
    final allowedIps = (query['allowedips'] ?? '').isNotEmpty
        ? query['allowedips']!
        : '0.0.0.0/0, ::/0';
    final buffer = StringBuffer()
      ..writeln('[Interface]')
      ..writeln('PrivateKey = $privateKey')
      ..writeln('Address = $address');
    if ((query['dns'] ?? '').isNotEmpty) {
      buffer.writeln('DNS = ${query['dns']}');
    }
    if ((query['mtu'] ?? '').isNotEmpty) {
      buffer.writeln('MTU = ${query['mtu']}');
    }
    buffer
      ..writeln()
      ..writeln('[Peer]')
      ..writeln('PublicKey = $publicKey')
      ..writeln('Endpoint = $endpoint');
    if ((query['presharedkey'] ?? '').isNotEmpty) {
      buffer.writeln('PresharedKey = ${query['presharedkey']}');
    }
    buffer.writeln('AllowedIPs = $allowedIps');
    final keepalive = (query['persistentkeepalive'] ?? query['keepalive'] ?? '')
        .split('-')
        .first
        .trim();
    if (keepalive.isNotEmpty) {
      buffer.writeln('PersistentKeepalive = $keepalive');
    }
    return buffer.toString().trim();
  }

  static Future<String> resolveWireGuardEndpoint(
    String ini, {
    Future<List<InternetAddress>> Function(String host)? lookup,
  }) async {
    final resolve = lookup ?? InternetAddress.lookup;
    final endpointPattern =
        RegExp(r'^(\s*Endpoint\s*=\s*)(\S+)(.*)$', caseSensitive: false);
    final lines = ini.split('\n');
    var changed = false;
    for (var i = 0; i < lines.length; i++) {
      final match = endpointPattern.firstMatch(lines[i]);
      if (match == null) continue;
      final raw = match.group(2)!;
      final String host;
      final String portSuffix;
      if (raw.startsWith('[')) {
        final close = raw.indexOf(']');
        if (close < 0) continue;
        host = raw.substring(1, close);
        portSuffix = raw.substring(close + 1);
      } else {
        final colon = raw.lastIndexOf(':');
        if (colon > 0 && raw.indexOf(':') == colon) {
          host = raw.substring(0, colon);
          portSuffix = raw.substring(colon);
        } else {
          host = raw;
          portSuffix = '';
        }
      }
      if (InternetAddress.tryParse(host) != null) continue;
      final List<InternetAddress> results;
      try {
        results = await resolve(host);
      } catch (error) {
        throw SingBoxConfigException(
            'Cannot resolve WireGuard endpoint host "$host": $error');
      }
      if (results.isEmpty) {
        throw SingBoxConfigException(
            'Cannot resolve WireGuard endpoint host "$host".');
      }
      final chosen = results.firstWhere(
        (address) => address.type == InternetAddressType.IPv4,
        orElse: () => results.first,
      );
      final formatted = chosen.type == InternetAddressType.IPv6
          ? '[${chosen.address}]'
          : chosen.address;
      lines[i] = '${match.group(1)}$formatted$portSuffix${match.group(3)}';
      changed = true;
    }
    return changed ? lines.join('\n') : ini;
  }

  static void _rejectAmneziawgKeys(String ini) {
    for (final line in const LineSplitter().convert(ini)) {
      final trimmed = line.split('#').first.split(';').first.trim();
      final separator = trimmed.indexOf('=');
      if (separator <= 0) continue;
      final key = trimmed.substring(0, separator).trim().toLowerCase();
      if (_awgKeys.contains(key)) {
        throw SingBoxConfigException(
            'AmneziaWG obfuscation parameter "$key" is not supported by the bundled engine.');
      }
    }
  }

  static String _parseHostPort(String hostPort) {
    final value = hostPort.trim();
    if (value.startsWith('[')) {
      final close = value.indexOf(']');
      if (close < 0) {
        throw SingBoxConfigException('WireGuard URI endpoint is invalid.');
      }
      final host = value.substring(1, close);
      final rest = value.substring(close + 1);
      final port =
          rest.startsWith(':') ? int.tryParse(rest.substring(1)) : null;
      return '[$host]:${port ?? 51820}';
    }
    if (value.split(':').length > 2) {
      throw SingBoxConfigException('WireGuard URI endpoint is invalid.');
    }
    final colon = value.lastIndexOf(':');
    if (colon > 0) {
      final port = int.tryParse(value.substring(colon + 1));
      if (port != null && port >= 1 && port <= 65535) {
        return '${value.substring(0, colon)}:$port';
      }
    }
    if (value.isEmpty) {
      throw SingBoxConfigException('WireGuard URI endpoint is invalid.');
    }
    return '$value:51820';
  }

  static String _decodeComponent(String value) {
    try {
      return Uri.decodeComponent(value);
    } catch (_) {
      return value;
    }
  }

  static String? _tryDecodeBase64Conf(String authority) {
    if (!RegExp(r'^[A-Za-z0-9+/=_-]+$').hasMatch(authority)) return null;
    try {
      final cleaned = authority.replaceAll('-', '+').replaceAll('_', '/');
      final padded = cleaned.padRight((cleaned.length + 3) ~/ 4 * 4, '=');
      final decoded = utf8.decode(base64.decode(padded));
      if (decoded.toLowerCase().contains('[interface]')) {
        return decoded.trim();
      }
    } catch (_) {}
    return null;
  }

  Map<String, dynamic> _wireGuardEndpoint(String raw, String tag) {
    final sections = <String, Map<String, String>>{};
    var section = '';
    var peerCount = 0;
    for (final sourceLine in const LineSplitter().convert(raw)) {
      final line = sourceLine.split('#').first.split(';').first.trim();
      if (line.isEmpty) continue;
      final header = RegExp(r'^\[([^\]]+)\]$').firstMatch(line);
      if (header != null) {
        final name = header.group(1)!.toLowerCase();
        if (name == 'peer') {
          peerCount++;
          section = 'peer-$peerCount';
        } else {
          section = name;
        }
        sections.putIfAbsent(section, () => {});
        continue;
      }
      final separator = line.indexOf('=');
      if (separator <= 0 || section.isEmpty) continue;
      sections[section]![line.substring(0, separator).trim().toLowerCase()] =
          line.substring(separator + 1).trim();
    }

    final interface = sections['interface'];
    final peers = sections.entries
        .where((entry) => entry.key.startsWith('peer-'))
        .map((entry) => entry.value)
        .toList();
    if (interface == null || peers.length != 1) {
      throw SingBoxConfigException(
        'WireGuard config must have one Interface and exactly one Peer section.',
      );
    }
    final privateKey = interface['privatekey'];
    final addresses = _csv(interface['address']);
    final peer = peers.single;
    final endpoint = _splitHostPort(peer['endpoint'] ?? '');
    final publicKey = peer['publickey'];
    final allowedIps = _csv(peer['allowedips']);
    if (privateKey == null ||
        privateKey.isEmpty ||
        addresses.isEmpty ||
        endpoint == null ||
        publicKey == null ||
        publicKey.isEmpty ||
        allowedIps.isEmpty) {
      throw SingBoxConfigException(
        'WireGuard config is missing a key, address, peer endpoint, or allowed IP.',
      );
    }

    final peerOptions = <String, dynamic>{
      'address': endpoint.$1,
      'port': endpoint.$2,
      'public_key': publicKey,
      'allowed_ips': allowedIps,
    };
    final presharedKey = peer['presharedkey'];
    if (presharedKey != null && presharedKey.isNotEmpty) {
      peerOptions['pre_shared_key'] = presharedKey;
    }
    final keepalive = int.tryParse(peer['persistentkeepalive'] ?? '');
    if (keepalive != null && keepalive > 0) {
      peerOptions['persistent_keepalive_interval'] = keepalive;
    }

    return {
      'type': 'wireguard',
      'tag': tag,
      'address': addresses,
      'private_key': privateKey,
      'mtu': 1280,
      'peers': [peerOptions],
    };
  }

  Map<String, dynamic> _proxyOutbound(
      VpnConfig config, String tag, String? detour) {
    final raw = config.rawConfig.trim();
    final scheme = raw.split('://').first.toLowerCase();
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        (scheme != 'vmess' && (uri.host.isEmpty || !uri.hasPort))) {
      throw SingBoxConfigException('Invalid ${config.protocol} server URI.');
    }
    final query = uri.queryParameters;
    final common = <String, dynamic>{
      'tag': tag,
      'server': uri.host,
      'server_port': uri.port,
      if (detour != null && detour.isNotEmpty) 'detour': detour,
    };

    switch (scheme) {
      case 'vless':
        final security = (query['security'] ?? '').toLowerCase();
        if (security != 'tls' && security != 'reality') {
          throw SingBoxConfigException('VLESS must use TLS or REALITY.');
        }
        final vlessTransport = query['type'] != null ? _transport(query) : null;
        common.addAll({
          'type': 'vless',
          'uuid': uri.userInfo,
          if ((query['flow'] ?? '').isNotEmpty) 'flow': query['flow'],
          'tls': _tlsOptions(
            query,
            reality: security == 'reality',
            fallbackServerName: uri.host,
          ),
          if (vlessTransport != null) 'transport': vlessTransport,
        });
        break;
      case 'vmess':
        final settings = _decodeVmess(raw);
        final vmessHost = (settings['add'] ?? '').toString();
        final vmessPort = int.tryParse('${settings['port']}');
        final uuid = (settings['id'] ?? '').toString();
        final network = (settings['net'] ?? 'tcp').toString().toLowerCase();
        final vmessSecurity = _vmessSecurity('${settings['scy'] ?? 'auto'}');
        final vmessTls = '${settings['tls'] ?? ''}'.toLowerCase() == 'tls';
        if (vmessHost.isEmpty || vmessPort == null || uuid.isEmpty) {
          throw SingBoxConfigException(
              'VMess config is missing server fields.');
        }
        if (vmessSecurity == 'none' && !vmessTls) {
          throw SingBoxConfigException(
            'VMess config has neither TLS nor VMess payload encryption.',
          );
        }
        common
          ..['server'] = vmessHost
          ..['server_port'] = vmessPort
          ..['type'] = 'vmess'
          ..['uuid'] = uuid
          ..['security'] = vmessSecurity;
        if (vmessTls) {
          common['tls'] = _tlsOptions({
            'sni': '${settings['sni'] ?? settings['host'] ?? vmessHost}',
            'alpn': '${settings['alpn'] ?? ''}',
            'insecure': settings['allowInsecure']?.toString() ?? '',
          }, fallbackServerName: vmessHost);
        }
        if (network != 'tcp') {
          final vmessTransport = _transport({
            'type': network,
            'path': '${settings['path'] ?? ''}',
            'host': '${settings['host'] ?? ''}',
            'serviceName': '${settings['path'] ?? ''}',
          });
          if (vmessTransport != null) {
            common['transport'] = vmessTransport;
          }
        }
        break;
      case 'trojan':
        final trojanTransport =
            query['type'] != null ? _transport(query) : null;
        common.addAll({
          'type': 'trojan',
          'password': uri.userInfo,
          'tls': _tlsOptions(query, fallbackServerName: uri.host),
          if (trojanTransport != null) 'transport': trojanTransport,
        });
        break;
      case 'ss':
        if (query.containsKey('plugin')) {
          throw SingBoxConfigException(
            'Shadowsocks plugin options are not supported.',
          );
        }
        final credentials = _shadowsocksCredentials(uri);
        common.addAll({
          'type': 'shadowsocks',
          'method': credentials.$1,
          'password': credentials.$2,
        });
        break;
      case 'hy2':
      case 'hysteria2':
        final password = uri.userInfo.contains(':')
            ? uri.userInfo.substring(uri.userInfo.indexOf(':') + 1)
            : uri.userInfo;
        if (query['insecure'] == '1' || query['allowInsecure'] == '1') {
          throw SingBoxConfigException(
            'Hysteria2 config disables certificate verification.',
          );
        }
        common.addAll({
          'type': 'hysteria2',
          'password': password,
          'tls': _tlsOptions(query, fallbackServerName: uri.host),
          if (query['obfs'] != null)
            'obfs': {
              'type': query['obfs'],
              'password': query['obfs-password'] ?? '',
            },
        });
        break;
      case 'anytls':
        if (query['insecure'] == '1' || query['allowInsecure'] == '1') {
          throw SingBoxConfigException(
            'AnyTLS config disables certificate verification.',
          );
        }
        common.addAll({
          'type': 'anytls',
          'password': uri.userInfo,
          'tls': _tlsOptions(query, fallbackServerName: uri.host),
        });
        break;
      case 'shadowtls':
        final version = int.tryParse(query['version'] ?? '1');
        if (version == null || version < 1 || version > 3) {
          throw SingBoxConfigException('Unsupported ShadowTLS version.');
        }
        common.addAll({
          'type': 'shadowtls',
          'version': version,
          if (version > 1) 'password': uri.userInfo,
          'tls':
              _tlsOptions(query, fallbackServerName: query['host'] ?? uri.host),
        });
        break;
      case 'tuic':
        final parts = uri.userInfo.split(':');
        if (parts.length != 2 || parts.any((part) => part.isEmpty)) {
          throw SingBoxConfigException('TUIC requires a UUID and password.');
        }
        common.addAll({
          'type': 'tuic',
          'uuid': parts[0],
          'password': parts[1],
          'tls': _tlsOptions(query, fallbackServerName: uri.host),
          'congestion_control': query['congestion_control'] ?? 'cubic',
          'udp_relay_mode': query['udp_relay_mode'] ?? 'native',
        });
        break;
      default:
        throw SingBoxConfigException(
          'URI scheme "$scheme" is not supported for a proxy hop.',
        );
    }

    if ((common['uuid'] as String?)?.isEmpty == true ||
        (common['password'] as String?)?.isEmpty == true) {
      throw SingBoxConfigException('Config is missing proxy credentials.');
    }
    return common;
  }

  Map<String, dynamic> _tlsOptions(
    Map<String, String> query, {
    bool reality = false,
    String? fallbackServerName,
  }) {
    if (query['insecure'] == '1' || query['allowInsecure'] == '1') {
      throw SingBoxConfigException(
        'Config disables TLS certificate verification.',
      );
    }
    final tls = <String, dynamic>{
      'enabled': true,
      'server_name': query['sni'] ?? query['peer'] ?? fallbackServerName ?? '',
    };
    final alpn = query['alpn'];
    if (alpn != null && alpn.isNotEmpty) {
      tls['alpn'] = alpn.split(',');
    }
    final fingerprint = query['fp'];
    if (fingerprint != null && fingerprint.isNotEmpty) {
      tls['utls'] = {'enabled': true, 'fingerprint': fingerprint};
    }
    if (reality) {
      final publicKey = query['pbk'];
      if (publicKey == null || publicKey.isEmpty) {
        throw SingBoxConfigException('VLESS REALITY config is missing pbk.');
      }
      tls['reality'] = {
        'enabled': true,
        'public_key': publicKey,
        if ((query['sid'] ?? '').isNotEmpty) 'short_id': query['sid'],
      };
    }
    return tls;
  }

  /// Returns null for plain TCP (the sing-box default): emitting
  /// `{'type': 'tcp'}` is rejected with "unknown transport type: tcp".
  Map<String, dynamic>? _transport(Map<String, String> query) {
    final type = (query['type'] ?? '').toLowerCase();
    switch (type) {
      case 'ws':
        final host = query['host'];
        return {
          'type': 'ws',
          if ((query['path'] ?? '').isNotEmpty) 'path': query['path'],
          if (host != null && host.isNotEmpty) 'headers': {'Host': host},
        };
      case 'grpc':
        final path = query['serviceName'] ?? query['service_name'] ?? '';
        return {'type': 'grpc', if (path.isNotEmpty) 'service_name': path};
      case 'http':
      case 'h2':
        final host = query['host'];
        return {
          'type': 'http',
          if ((query['path'] ?? '').isNotEmpty) 'path': [query['path']],
          if (host != null && host.isNotEmpty) 'host': [host],
        };
      case 'tcp':
      case '':
        return null;
      default:
        throw SingBoxConfigException('Unsupported transport "$type".');
    }
  }

  Map<String, dynamic> _decodeVmess(String raw) {
    final payload = raw.substring(raw.indexOf('://') + 3).split('#').first;
    try {
      final decoded =
          utf8.decode(base64Url.decode(base64Url.normalize(payload)));
      final value = jsonDecode(decoded);
      if (value is Map<String, dynamic>) return value;
    } on FormatException {
      // Try standard base64 below.
    }
    try {
      final decoded = utf8.decode(base64.decode(base64.normalize(payload)));
      final value = jsonDecode(decoded);
      if (value is Map<String, dynamic>) return value;
    } catch (_) {
      // Invalid VMess payload is reported consistently below.
    }
    throw SingBoxConfigException('VMess config is not valid base64 JSON.');
  }

  String _vmessSecurity(String value) {
    switch (value.toLowerCase()) {
      case 'auto':
      case 'none':
      case 'zero':
      case 'aes-128-cfb':
      case 'aes-128-gcm':
      case 'chacha20-poly1305':
        return value.toLowerCase();
      default:
        throw SingBoxConfigException('Unsupported VMess cipher "$value".');
    }
  }

  (String, String) _shadowsocksCredentials(Uri uri) {
    var userInfo = uri.userInfo;
    if (userInfo.isEmpty) {
      throw SingBoxConfigException('Shadowsocks URI is missing credentials.');
    }
    if (!userInfo.contains(':')) {
      try {
        userInfo = utf8.decode(
          base64Url.decode(base64Url.normalize(userInfo)),
        );
      } catch (_) {
        throw SingBoxConfigException('Invalid Shadowsocks credentials.');
      }
    }
    final separator = userInfo.indexOf(':');
    if (separator <= 0 || separator == userInfo.length - 1) {
      throw SingBoxConfigException('Invalid Shadowsocks method or password.');
    }
    final method = userInfo.substring(0, separator);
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
    if (!secureMethods.contains(method)) {
      throw SingBoxConfigException(
        'Shadowsocks method "$method" is not an allowed AEAD cipher.',
      );
    }
    return (method, userInfo.substring(separator + 1));
  }

  List<String> _csv(String? value) => (value ?? '')
      .split(',')
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList();

  (String, int)? _splitHostPort(String value) {
    final match = RegExp(r'^\[([^\]]+)\]:(\d+)$').firstMatch(value) ??
        RegExp(r'^([^:]+):(\d+)$').firstMatch(value);
    if (match == null) return null;
    final port = int.tryParse(match.group(2)!);
    if (port == null || port < 1 || port > 65535) return null;
    return (match.group(1)!, port);
  }
}
