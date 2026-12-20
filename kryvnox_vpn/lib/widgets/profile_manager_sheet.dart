import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../models/app_profile.dart';
import '../services/storage_service.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Bottom sheet listing saved profiles; tap to load into the manual editor,
/// long-press to delete. Add via the + button (prompts for name, saves the
/// current editor content).
class ProfileManagerSheet extends StatefulWidget {
  const ProfileManagerSheet({
    required this.currentProtocol,
    required this.currentRaw,
    required this.onLoad,
    super.key,
  });

  final String currentProtocol;
  final String currentRaw;
  final void Function(AppProfile profile) onLoad;

  @override
  State<ProfileManagerSheet> createState() => _ProfileManagerSheetState();
}

class _ProfileManagerSheetState extends State<ProfileManagerSheet> {
  final StorageService _storage = StorageService.instance;
  List<AppProfile> _profiles = [];
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    setState(() {
      _profiles = _storage.getAllProfiles();
      _loaded = true;
    });
  }

  Future<void> _saveCurrent() async {
    final raw = widget.currentRaw.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Nothing to save — editor is empty')));
      return;
    }
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _dark,
        title: const Text('Profile name',
            style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'e.g. Home server',
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel',
                style: TextStyle(color: Colors.white70)),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Save', style: TextStyle(color: _cyan)),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final protocol = widget.currentProtocol;
    final id = AppProfile.idForName(name);
    final existing = _storage.getProfile(id);
    final profile = AppProfile(
      id: id,
      name: name,
      protocol: protocol,
      rawConfig: raw,
      createdAt: existing?.createdAt ?? DateTime.now(),
      lastUsed: DateTime.now(),
    );
    await _storage.saveProfile(profile);
    _reload();
  }

  void _purgeStaleExports(Directory exportDir) {
    try {
      for (final entity in exportDir.listSync()) {
        if (entity is File &&
            entity.uri.pathSegments.last.startsWith('kryvnox_profiles_')) {
          try {
            entity.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<void> _exportProfiles() async {
    if (_profiles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No profiles to export')));
      return;
    }
    File? file;
    try {
      final exportDir =
          Directory('${Directory.systemTemp.path}/kryvnox_profile_exports');
      if (!exportDir.existsSync()) {
        await exportDir.create(recursive: true);
      } else {
        _purgeStaleExports(exportDir);
      }
      final json = jsonEncode(_profiles.map((p) => p.toJson()).toList());
      file = File(
          '${exportDir.path}/kryvnox_profiles_${DateTime.now().millisecondsSinceEpoch}.json');
      await file.writeAsString(json, flush: true);
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          text: 'Kryvnox VPN Profiles Export',
        ),
      );
      if (result.status == ShareResultStatus.dismissed) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    } catch (e) {
      try {
        if (file != null && await file.exists()) await file.delete();
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Export failed: $e')));
    }
  }

  Future<void> _importProfiles() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (result.isEmpty) return;
      final file = result.first;
      String jsonText;
      if (file.path != null) {
        jsonText = await File(file.path!).readAsString();
      } else {
        final bytes = await file.readAsBytes();
        jsonText = utf8.decode(bytes);
      }
      final List<dynamic> decoded = jsonDecode(jsonText) as List<dynamic>;
      var imported = 0;
      for (final item in decoded) {
        try {
          final profile = AppProfile.fromJson(item as Map<String, dynamic>);
          await _storage.saveProfile(profile);
          imported++;
        } catch (_) {}
      }
      if (!mounted) return;
      _reload();
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported $imported profile(s)')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('Saved profiles',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold)),
                ),
                IconButton(
                  icon: const Icon(Icons.add_circle, color: _cyan),
                  tooltip: 'Save current config',
                  onPressed: _saveCurrent,
                ),
                IconButton(
                  icon: const Icon(Icons.upload_outlined, color: _cyan),
                  tooltip: 'Export profiles',
                  onPressed: _exportProfiles,
                ),
                IconButton(
                  icon: const Icon(Icons.download_outlined, color: _cyan),
                  tooltip: 'Import profiles',
                  onPressed: _importProfiles,
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (!_loaded)
              const Center(child: CircularProgressIndicator())
            else if (_profiles.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text('No saved profiles yet.\n'
                    'Tap + to save the current config.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white38)),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _profiles.length,
                  itemBuilder: (_, index) {
                    final p = _profiles[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        p.protocol == 'wireguard'
                            ? Icons.shield
                            : Icons.security,
                        color: _cyan,
                      ),
                      title: Text(p.name,
                          style: const TextStyle(color: Colors.white)),
                      subtitle: Text(
                          '${p.protocol.toUpperCase()} · saved '
                          '${_fmtDate(p.createdAt)}',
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

  String _fmtDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// Opens the sheet and returns nothing; caller supplies the load callback.
Future<void> showProfileManager(
  BuildContext context, {
  required String currentProtocol,
  required String currentRaw,
  required void Function(AppProfile) onLoad,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: _dark,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => ProfileManagerSheet(
      currentProtocol: currentProtocol,
      currentRaw: currentRaw,
      onLoad: onLoad,
    ),
  );
}
