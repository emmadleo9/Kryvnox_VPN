import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/vpn_config.dart';
import '../services/qr_config_import.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Config import sheet.
///
/// Accepts the same payloads a QR code would carry (wg://, openvpn://,
/// raw INI/OpenVPN text, Kryvnox JSON export). The camera scanner
/// (mobile_scanner) is wired in when the dependency is available; until
/// then the payload can be pasted from a QR reader app — the parse path
/// is identical, so the import UX is unchanged.
Future<void> showQrImport(
  BuildContext context,
  void Function(VpnConfig config) onConfig,
) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: _dark,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _QrImportSheet(onConfig: onConfig),
  );
}

class _QrImportSheet extends StatefulWidget {
  const _QrImportSheet({required this.onConfig});

  final void Function(VpnConfig) onConfig;

  @override
  State<_QrImportSheet> createState() => _QrImportSheetState();
}

class _QrImportSheetState extends State<_QrImportSheet> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  void _handle(String value) {
    final config = QrConfigImport.parse(value.trim());
    if (config == null) {
      setState(() {
        _error = 'Not a recognisable WireGuard/OpenVPN payload.';
      });
      return;
    }
    widget.onConfig(config);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: MediaQuery.of(context).viewInsets.bottom + 16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Import config (QR / paste)',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            const Text(
              'Scan the QR with your camera app (or a QR reader), then paste '
              'its payload here. wg://, openvpn://, raw config text and '
              'Kryvnox JSON exports are all accepted.',
              style: TextStyle(color: Colors.white38, fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              maxLines: 6,
              style: const TextStyle(color: Colors.white, fontSize: 12),
              decoration: InputDecoration(
                hintText: 'wg://… or [Interface]… or openvpn://…',
                hintStyle: const TextStyle(color: Colors.white24),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.04),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (_error != null)
              Text(_error!, style: const TextStyle(color: Colors.redAccent)),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel',
                      style: TextStyle(color: Colors.white70)),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: () async {
                    final data = await Clipboard.getData(Clipboard.kTextPlain);
                    if (data?.text != null) {
                      setState(() => _controller.text = data!.text!);
                    }
                  },
                  icon: const Icon(Icons.paste, size: 18),
                  label: const Text('Paste'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _handle(_controller.text),
                  style: FilledButton.styleFrom(backgroundColor: _cyan),
                  child: const Text('Import',
                      style: TextStyle(color: Colors.black)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
