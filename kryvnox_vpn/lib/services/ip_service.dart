import 'dart:convert';
import 'package:http/http.dart' as http;

class IpService {
  static const _ipifyUrl = 'https://api.ipify.org?format=json';
  static const _ipapiUrl = 'https://ipapi.co/json/';

  /// Single source of truth for current public IP + country.
  /// Calls ipify.org for IP, then ipapi.co for country/city.
  static Future<Map<String, String>> fetchCurrentIP() async {
    String ip = 'Offline';
    String country = '-';
    String city = '-';

    try {
      final ipRes = await http.get(Uri.parse(_ipifyUrl)).timeout(const Duration(seconds: 8));
      final ipData = jsonDecode(ipRes.body);
      ip = ipData['ip']?.toString() ?? 'Offline';
    } catch (_) {
      ip = 'Offline';
    }

    if (ip != 'Offline') {
      try {
        final apiRes = await http.get(Uri.parse(_ipapiUrl)).timeout(const Duration(seconds: 8));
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

  /// DNS leak test only — does NOT update dashboard IP.
  static Future<Map<String, String>> getDnsLeak() async {
    try {
      final res = await http.get(
        Uri.parse('https://dnsleaktest.com/json'),
      ).timeout(const Duration(seconds: 10));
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
