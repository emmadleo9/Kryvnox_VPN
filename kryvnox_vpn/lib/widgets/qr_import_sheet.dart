import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/qr_config_import.dart';
import '../models/vpn_config.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Live camera QR scanner; calls [onConfig] with the parsed config.
/// Includes a manual-paste fallback for users without a camera permission.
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
  MobileScannerController? _controller;
  bool _handled = false;
  String? _error;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _handle(String? value) {
    if (_handled || value == null || value.trim().isEmpty) return;
    final config = QrConfigImport.parse(value.trim());
    if (config == null) {
      setState(() => _error = 'QR does not contain a WireGuard or OpenVPN '
          'config I can read.');
      return;
    }
    _handled = true;
    _controller?.stop();
    widget.onConfig(config);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Scan config QR',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            SizedBox(
              height: 320,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: MobileScanner(
                  controller: (_controller ??= MobileScannerController()),
                  errorBuilder: (_, error) => Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'Camera unavailable.\nUse "Paste payload" below.\n\n'
                        '$error',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white54),
                      ),
                    ),
                  ),
                  onDetect: (capture) {
                    for (final barcode in capture.barcodes) {
                      _handle(barcode.rawValue);
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(_error!,
                    style: const TextStyle(color: Colors.redAccent)),
              ),
            TextButton(
              onPressed: () async {
                final data = await ClipboardGetData.get();
                if (!mounted || data == null) return;
                _handle(data);
              },
              child: const Text('Paste payload instead',
                  style: TextStyle(color: _cyan)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Clipboard read wrapper (needs Clipboard.getData from services).
class ClipboardGetData {
  static Future<String?> get() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    return data?.text;
  }
}
