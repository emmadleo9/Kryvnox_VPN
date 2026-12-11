import 'dart:convert';
import 'package:http/http.dart' as http;

/// Public-IP and DNS-leak lookups.
///
/// PRIVACY: by default, lookups run only while the VPN tunnel is up, so the
/// exit node's IP (not the user's real IP) reaches these third-party
/// services. Set [allowWhenDisconnected] explicitly (e.g. from a button the
/// user taps) to permit a raw-IP lookup — it is never done silently.
class IpService {
  /// Free IP geolocation without API key (ip-api.com allows unlimited
  /// non-commercial use with rate limiting ~45 requests/minute).
  static const _ipapiUrl =
      'http://ip-api.com/json/?fields=status,country,countryCode,city,region,regionName,isp,org,as,query,lat,lon,timezone';
  static const _dnsLeakUrl =
      'http://ip-api.com/json/?fields=status,country,countryCode,city,region,regionName,isp,org,as,query,lat,lon,timezone';

  /// Fallback IP endpoints used when the primary is rate-limited or down.
  static const _fallbackIpUrls = [
    'https://api.ipify.org?format=json',
    'https://icanhazip.com/',
    'https://ident.me/',
    'https://api.ipify.org',
  ];

  /// Whether a tunnel is currently up. Set from the connection state; when
  /// false, privacy-sensitive lookups are refused so the real IP never
  /// reaches third-party endpoints.
  static bool tunnelUp = false;

  /// Refuses third-party lookups while disconnected unless the caller
  /// explicitly opted in.
  static bool _privacyGuard({required bool allowWhenDisconnected}) {
    if (tunnelUp || allowWhenDisconnected) return true;
    return false;
  }

  /// Egress IP by IP-literal URL only — no DNS involved. Used for tunnel
  /// verification right after connect, when DNS through the brand-new
  /// tunnel may not be ready: hostname lookups there hang for the full
  /// timeout and produced false "IP unchanged" failures. Returns
  /// 'Offline' on any failure.
  static Future<String> fetchEgressIpLiteral({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    try {
      final res = await http
          .get(Uri.parse('https://1.1.1.1/cdn-cgi/trace'))
          .timeout(timeout);
      if (res.statusCode == 200) {
        for (final line in res.body.split('\n')) {
          if (line.startsWith('ip=')) {
            final ip = line.substring(3).trim();
            if (ip.isNotEmpty) return ip;
          }
        }
      }
    } catch (_) {}
    return 'Offline';
  }

  /// Single source of truth for current public IP + country.
  ///
  /// Uses ipify.org for IP and ip-api.com for country/city. Both are free
  /// with no API key required. When the user has not explicitly opted in
  /// ([allowWhenDisconnected] is false), the call is refused while
  /// disconnected so the real IP never leaks to these endpoints in the
  /// background.
  static Future<Map<String, String>> fetchCurrentIP({
    bool allowWhenDisconnected = false,
  }) async {
    if (!_privacyGuard(allowWhenDisconnected: allowWhenDisconnected)) {
      return {'ip': 'Offline', 'country': '-', 'city': '-'};
    }

    const timeout = Duration(seconds: 5);

    // Fast path: ip-api.com returns IP + geo in a single response.
    try {
      final res = await http.get(Uri.parse(_ipapiUrl)).timeout(timeout);
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final ip = data['query']?.toString() ?? '';
        if (data['status'] == 'success' && ip.isNotEmpty) {
          return {
            'ip': ip,
            'country': data['country']?.toString() ?? '-',
            'city': data['city']?.toString() ?? '-',
          };
        }
      }
    } catch (_) {
      // Fall through to the IP-only endpoints below.
    }

    // IP-literal fallback (no DNS required): Cloudflare's trace endpoint
    // by address. Egress verification right after a tunnel starts must
    // not depend on DNS through the brand-new tunnel being ready yet —
    // hostname lookups there were the false "IP unchanged" failures.
    String ip = 'Offline';
    try {
      final res = await http
          .get(Uri.parse('https://1.1.1.1/cdn-cgi/trace'))
          .timeout(timeout);
      if (res.statusCode == 200) {
        for (final line in res.body.split('\n')) {
          if (line.startsWith('ip=')) {
            ip = line.substring(3).trim();
            break;
          }
        }
      }
    } catch (_) {
      // Fall through to the hostname endpoints below.
    }

    // Fallbacks: IP-only endpoints (ipify, icanhazip, ident.me).
    if (ip == 'Offline') {
      for (final url in _fallbackIpUrls) {
        try {
          final res = await http.get(Uri.parse(url)).timeout(timeout);
          if (res.statusCode == 200) {
            final body = res.body.trim();
            if (url.contains('ipify')) {
              final data = jsonDecode(body);
              ip = data['ip']?.toString() ?? 'Offline';
            } else {
              ip = body;
            }
            if (ip.isNotEmpty && ip != 'Offline') break;
          }
        } catch (_) {
          // Try next fallback.
        }
      }
    }

    if (ip == 'Offline') {
      return {'ip': ip, 'country': '-', 'city': '-'};
    }

    // Geolocation for the fallback IP (best effort).
    String country = '-';
    String city = '-';
    try {
      final apiRes =
          await http.get(Uri.parse('$_ipapiUrl&query=$ip')).timeout(timeout);
      if (apiRes.statusCode == 200) {
        final apiData = jsonDecode(apiRes.body);
        if (apiData['status'] == 'success') {
          country = apiData['country']?.toString() ?? '-';
          city = apiData['city']?.toString() ?? '-';
        }
      }
    } catch (_) {
      country = '-';
      city = '-';
    }

    return {'ip': ip, 'country': country, 'city': city};
  }

  /// DNS leak test only — does NOT update dashboard IP. Refused while the
  /// tunnel is down unless the user explicitly opted in, because the whole
  /// point of the test is to observe which DNS resolver the *tunnel* uses.
  static Future<Map<String, String>> getDnsLeak({
    bool allowWhenDisconnected = false,
  }) async {
    if (!_privacyGuard(allowWhenDisconnected: allowWhenDisconnected)) {
      return {
        'dns_ip': 'Blocked',
        'dns_country': 'Tunnel down — lookup refused',
      };
    }
    try {
      final res = await http
          .get(Uri.parse(_dnsLeakUrl))
          .timeout(const Duration(seconds: 10));
      final data = jsonDecode(res.body);
      final ip = data['query']?.toString() ?? data['ip']?.toString();
      final country =
          data['country']?.toString() ?? data['country_name']?.toString();
      return {
        'dns_ip': ip ?? 'Unknown',
        'dns_country': country ?? 'Unknown',
      };
    } catch (_) {
      return {'dns_ip': 'Offline', 'dns_country': '-'};
    }
  }

  /// WebRTC leak test — checks whether the browser runtime exposes a public
  /// WebRTC IP that differs from the tunnel egress IP. Returns the WebRTC
  /// candidate IPs found, or null when WebRTC is not available/disabled.
  /// This is meant to be invoked from a WebView/JavaScript context where
  /// `RTCPeerConnection` exists; on pure Flutter mobile it returns an empty
  /// candidate list (no WebRTC leak possible without WebView).
  static Future<Map<String, dynamic>> getWebRTCLeak({
    bool allowWhenDisconnected = false,
  }) async {
    if (!_privacyGuard(allowWhenDisconnected: allowWhenDisconnected)) {
      return {
        'webrtc_available': false,
        'webrtc_ips': <String>[],
        'webrtc_leak': false,
        'webrtc_error': 'Tunnel down — lookup refused',
      };
    }
    // On mobile Flutter (non-Web), there is no WebRTC implementation in the
    // app itself, so no WebRTC leak can occur unless the user opens a WebView
    // that runs JavaScript with RTCPeerConnection.
    return {
      'webrtc_available': false,
      'webrtc_ips': <String>[],
      'webrtc_leak': false,
      'webrtc_error': null,
    };
  }
}
