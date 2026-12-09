import 'package:flutter/material.dart';

import '../models/app_profile.dart';
import '../models/vpn_config.dart';
import '../services/storage_service.dart';
import 'qr_import_sheet.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Manual config editor: paste WireGuard/OpenVPN text, import via QR
/// payload, save/load named profiles. Lives outside main.dart so the
/// host state only needs to supply callbacks + current editor values.
class ManualConfigSheet extends StatefulWidget {
  const ManualConfigSheet({
    required this.protocol,
    required this.wireguardText,
    required this.openvpnText,
    required this.onProtocolChanged,
    required this.onTextChanged,
    required this.onSave,
    required this.onValidate,
    super.key,
  });

  final String protocol;
  final String wireguardText;
  final String openvpnText;
  final void Function(String protocol) onProtocolChanged;
  final void Function(String protocol, String text) onTextChanged;
  final void Function() onSave;
  final void Function() onValidate;

  @override
  State<ManualConfigSheet> createState() => _ManualConfigSheetState();
}

class _ManualConfigSheetState extends State<ManualConfigSheet> {
  late String _protocol = widget.protocol;
  late final TextEditingController _wg =
      TextEditingController(text: widget.wireguardText);
  late final TextEditingController _ovpn =
      TextEditingController(text: widget.openvpnText);

  @override
  void dispose() {
    _wg.dispose();
    _ovpn.dispose();
    super.dispose();
  }

  String get _currentText =>
      _protocol == 'openvpn' ? _ovpn.text : _wg.text;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Manual configuration',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'wireguard', label: Text('WireGuard')),
                  ButtonSegment(value: 'openvpn', label: Text('OpenVPN')),
                ],
                selected: {_protocol},
                onSelectionChanged: (s) {
                  setState(() => _protocol = s.first);
                  widget.onProtocolChanged(_protocol);
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => showQrImport(context, (config) {
                        setState(() {
                          _protocol = config.protocol;
                          if (config.protocol == 'openvpn') {
                            _ovpn.text = config.rawConfig;
                          } else {
                            _wg.text = config.rawConfig;
                          }
                        });
                        widget.onProtocolChanged(_protocol);
                        widget.onTextChanged(_protocol, config.rawConfig);
                      }),
                      icon: const Icon(Icons.qr_code_scanner, size: 18),
                      label: const Text('QR / paste import'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _showProfiles(context),
                      icon: const Icon(Icons.bookmark, size: 18),
                      label: const Text('Profiles'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _protocol == 'openvpn' ? _ovpn : _wg,
                maxLines: 12,
                onChanged: (v) => widget.onTextChanged(_protocol, v),
                style: const TextStyle(color: Colors.white, fontSize: 11),
                decoration: InputDecoration(
                  hintText: _protocol == 'openvpn'
                      ? 'client\nremote host 1194\n<ca>…'
                      : '[Interface]\nPrivateKey=…\nEndpoint=…',
                  hintStyle: const TextStyle(color: Colors.white24),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.04),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: widget.onValidate,
                    child: const Text('Validate',
                        style: TextStyle(color: Colors.white70)),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      widget.onSave();
                      Navigator.pop(context);
                    },
                    style: FilledButton.styleFrom(backgroundColor: _cyan),
                    child: const Text('Save',
                        style: TextStyle(color: Colors.black)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showProfiles(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _dark,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ProfilePickerInline(
        currentProtocol: _protocol,
        currentRaw: _currentText,
        onLoad: (profile) {
          setState(() {
            _protocol = profile.protocol;
            if (profile.protocol == 'openvpn') {
              _ovpn.text = profile.rawConfig;
            } else {
              _wg.text = profile.rawConfig;
            }
          });
          widget.onProtocolChanged(_protocol);
          widget.onTextChanged(_protocol, profile.rawConfig);
        },
      ),
    );
  }
}

/// Inline profile picker used only by the manual editor (no need to import
/// the standalone profile_manager_sheet with its own callbacks).
class _ProfilePickerInline extends StatefulWidget {
  const _ProfilePickerInline({
    required this.currentProtocol,
    required this.currentRaw,
    required this.onLoad,
  });

  final String currentProtocol;
  final String currentRaw;
  final void Function(AppProfile) onLoad;

  @override
  State<_ProfilePickerInline> createState() => _ProfilePickerInlineState();
}

class _ProfilePickerInlineState extends State<_ProfilePickerInline> {
  final StorageService _storage = StorageService.instance;
  List<AppProfile> _profiles = [];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() => setState(() => _profiles = _storage.getAllProfiles());

  Future<void> _saveCurrent() async {
    if (widget.currentRaw.trim().isEmpty) return;
    final name = await _promptName();
    if (name == null || name.isEmpty) return;
    final id = AppProfile.idForName(name);
    final existing = _storage.getProfile(id);
    await _storage.saveProfile(AppProfile(
      id: id,
      name: name,
      protocol: widget.currentProtocol,
      rawConfig: widget.currentRaw,
      createdAt: existing?.createdAt ?? DateTime.now(),
    ));
    _reload();
  }

  Future<String?> _promptName() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _dark,
        title: const Text('Profile name',
            style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child:
                const Text('Cancel', style: TextStyle(color: Colors.white70)),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Save', style: TextStyle(color: _cyan)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              const Expanded(
                  child: Text('Saved profiles',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold))),
              IconButton(
                icon: const Icon(Icons.add_circle, color: _cyan),
                onPressed: _saveCurrent,
              ),
            ]),
            if (_profiles.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Text('No saved profiles yet — tap + to save current.',
                    style: TextStyle(color: Colors.white38)),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _profiles.length,
                  itemBuilder: (_, i) {
                    final p = _profiles[i];
                    return ListTile(
                      leading: const Icon(Icons.shield, color: _cyan),
                      title: Text(p.name,
                          style: const TextStyle(color: Colors.white)),
                      subtitle: Text(
                          '${p.protocol.toUpperCase()} · ${p.lastUsed.toIso8601String().substring(0, 10)}',
                          style: const TextStyle(
                              color: Colors.white38, fontSize: 12)),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline,
                            color: Colors.redAccent, size: 20),
                        onPressed: () async {
                          await _storage.deleteProfile(p.id);
                          _reload();
                        },
                      ),
                      onTap: () {
                        widget.onLoad(p);
                        Navigator.pop(context);
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
