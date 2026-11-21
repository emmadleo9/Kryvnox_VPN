import 'dart:convert';
import 'package:http/http.dart' as http;

class IpService {
  static Future<Map<String, String>> getCurrentIp() async {
    try {
      final res = await http.get(
        Uri.parse('https://ipapi.co/json/'),
      ).timeout(const Duration(seconds: 10));
      final data = jsonDecode(res.body);
      return {
        'ip': data['ip']?.toString() ?? 'Unknown',
        'country': data['country_name']?.toString() ?? 'Unknown',
        'city': data['city']?.toString() ?? 'Unknown',
      };
    } catch (_) {
      return {'ip': 'Offline', 'country': '-', 'city': '-'};
    }
  }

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
