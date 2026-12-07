import 'dart:convert';
import 'package:http/http.dart' as http;

/// Public-IP and DNS-leak lookups.
///
/// PRIVACY: by default, lookups run only while the VPN tunnel is up, so the
/// exit node's IP (not the user's real IP) reaches these third-party
/// services. Set [allowWhenDisconnected] explicitly (e.g. from a button the
/// user taps) to permit a raw-IP lookup — it is never done silently.
class IpService {
  static const _ipifyUrl = 'https://api.ipify.org?format=json';
  static const _ipapiUrl = 'https://ipapi.co/json/';
  static const _dnsLeakUrl = 'https://dnsleaktest.com/json';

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

  /// Single source of truth for current public IP + country.
  ///
  /// Calls ipify.org for the IP, then ipapi.co for country/city. When the
  /// user has not explicitly opted in ([allowWhenDisconnected] is false),
  /// the call is refused while disconnected so the real IP never leaks to
  /// these endpoints in the background.
  static Future<Map<String, String>> fetchCurrentIP({
    bool allowWhenDisconnected = false,
  }) async {
    if (!_privacyGuard(allowWhenDisconnected: allowWhenDisconnected)) {
      return {'ip': 'Offline', 'country': '-', 'city': '-'};
    }

    String ip = 'Offline';
    String country = '-';
    String city = '-';

    try {
      final ipRes = await http
          .get(Uri.parse(_ipifyUrl))
          .timeout(const Duration(seconds: 8));
      final ipData = jsonDecode(ipRes.body);
      ip = ipData['ip']?.toString() ?? 'Offline';
    } catch (_) {
      ip = 'Offline';
    }

    if (ip == 'Offline' && !allowWhenDisconnected) {
      // Lookup failed while not opted-in — report offline rather than
      // falling back to additional third-party calls.
      return {'ip': ip, 'country': country, 'city': city};
    }

    if (ip != 'Offline') {
      try {
        final apiRes = await http
            .get(Uri.parse(_ipapiUrl))
            .timeout(const Duration(seconds: 8));
        final apiData = jsonDecode(apiRes.body);
        country = apiData['country_name']?.toString() ?? '-';
        city = apiData['city']?.toString() ?? '-';
      } catch (_) {
        country = '-';
        city = '-';
      }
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
      return {
        'dns_ip': data['ip']?.toString() ?? 'Unknown',
        'dns_country': data['country_name']?.toString() ?? 'Unknown',
      };
    } catch (_) {
      return {'dns_ip': 'Offline', 'dns_country': '-'};
    }
  }
}
