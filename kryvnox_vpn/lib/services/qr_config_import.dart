import 'dart:convert';

import '../models/vpn_config.dart';

/// Parses a QR payload into a [VpnConfig].
///
/// Supported payloads:
///   * `wg://<base64 config>`  — WireGuard QR convention ( WG app exports )
///   * raw INI text starting with `[Interface]` — WireGuard
///   * `openvpn://<url-encoded or base64>` — OpenVPN QR convention
///   * plain OpenVPN text starting with `client` or `<ca>` or containing
///     `remote <host> <port>`
///   * a JSON bundle `{"protocol": ..., "raw": ...}` from our own export
class QrConfigImport {
  static VpnConfig? parse(String payload, {String? nameHint}) {
    final text = payload.trim();
    if (text.isEmpty) return null;

    // JSON export from Kryvnox itself.
    if (text.startsWith('{')) {
      try {
        final obj = jsonDecode(text) as Map<String, dynamic>;
        final raw = obj['raw']?.toString() ?? '';
        if (raw.isNotEmpty) {
          final protocol =
              obj['protocol']?.toString() ?? detectProtocol(raw) ?? '';
          if (protocol.isNotEmpty) {
            return _build(protocol, raw, nameHint);
          }
        }
      } catch (_) {}
    }

    // wg:// scheme (sometimes url-encoded).
    if (text.toLowerCase().startsWith('wg://')) {
      final body = text.substring(5).trim();
      final decoded = tryBase64(body) ?? tryUriDecode(body) ?? body;
      return _build('wireguard', decoded, nameHint);
    }

    // openvpn:// scheme.
    if (text.toLowerCase().startsWith('openvpn://')) {
      final body = text.substring(10).trim();
      final decoded = tryBase64(body) ?? tryUriDecode(body) ?? body;
      return _build('openvpn', decoded, nameHint);
    }

    final detected = detectProtocol(text);
    if (detected != null) {
      return _build(detected, text, nameHint);
    }
    return null;
  }

  static String? detectProtocol(String text) {
    final t = text.trim().toLowerCase();
    if (t.startsWith('[interface]') || t.contains('[peer]')) {
      return 'wireguard';
    }
    if (t.startsWith('client') || t.contains('<ca>') ||
        RegExp(r'^\s*remote\s+\S+\s+\d+', multiLine: true)
            .hasMatch(text)) {
      return 'openvpn';
    }
    return null;
  }

  static String? tryBase64(String s) {
    try {
      final cleaned = s.replaceAll(RegExp(r'\s+'), '');
      final decoded = utf8.decode(base64Decode(cleaned), allowMalformed: false);
      return detectProtocol(decoded) != null ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static String? tryUriDecode(String s) {
    try {
      return Uri.decodeComponent(s);
    } catch (_) {
      return null;
    }
  }

  static VpnConfig _build(
      String protocol, String raw, String? nameHint) {
    return VpnConfig(
      id: 'qr_${DateTime.now().millisecondsSinceEpoch}',
      name: nameHint ?? 'QR import ($protocol)',
      protocol: protocol,
      country: '-',
      rawConfig: raw.trim(),
      lastSeen: DateTime.now(),
    );
  }
}
