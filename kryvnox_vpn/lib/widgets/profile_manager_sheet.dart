import 'dart:convert';
import 'dart:io';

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

  Future<void> _exportProfiles() async {
    if (_profiles.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('No profiles to export')));
      return;
    }
    try {
      final json = jsonEncode(_profiles.map((p) => p.toJson()).toList());
      final tempDir = Directory.systemTemp;
      final file = File('${tempDir.path}/kryvnox_profiles_${DateTime.now().millisecondsSinceEpoch}.json');
      await file.writeAsString(json);
      await Share.shareXFiles([XFile(file.path)],
          text: 'Kryvnox VPN Profiles Export');
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e')));
    }
  }

  Future<void> _importProfiles() async {
    try {
      final result = await Share.shareXFiles([], text: ''); // placeholder, actual import uses file picker
      // On Android, we'd use file_picker, but for simplicity we'll use a text-based import
      final controller = TextEditingController();
      final text = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: _dark,
          title: const Text('Import Profiles (JSON)',
              style: TextStyle(color: Colors.white)),
          content: SizedBox(
            width: 400,
            child: TextField(
              controller: controller,
              maxLines: 10,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                hintText: 'Paste exported JSON array here',
                hintStyle: TextStyle(color: Colors.white38),
              ),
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
              child: const Text('Import', style: TextStyle(color: _cyan)),
            ),
          ],
        ),
      );
      if (text == null || text.isEmpty) return;
      final List<dynamic> decoded = jsonDecode(text) as List<dynamic>;
      var imported = 0;
      for (final item in decoded) {
        try {
          final profile = AppProfile.fromJson(item as Map<String, dynamic>);
          await _storage.saveProfile(profile);
          imported++;
        } catch (_) {}
      }
      _reload();
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported $imported profile(s)')));
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Import failed: $e')));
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
