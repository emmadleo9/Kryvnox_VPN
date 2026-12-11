import 'package:flutter/material.dart';

import '../models/app_profile.dart';
import '../services/app_settings.dart';
import '../services/storage_service.dart';
import '../theme.dart';
import 'split_tunnel_sheet.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Full settings sheet: security toggles, theme, language, key rotation,
/// memory/clear-data actions, split tunneling, leak test, crash-log export.
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    required this.onBootBundleChanged,
    required this.onRunLeakTest,
    required this.onExportCrashLogs,
    required this.onRotateKeys,
    required this.onCleanMemory,
    required this.onClearData,
    super.key,
  });

  final Future<void> Function() onBootBundleChanged;
  final Future<void> Function() onRunLeakTest;
  final Future<void> Function() onExportCrashLogs;
  final Future<void> Function() onRotateKeys;
  final Future<void> Function() onCleanMemory;
  final Future<void> Function() onClearData;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  final StorageService _storage = StorageService.instance;
  final AppSettings _settings = AppSettings.instance;

  void _refresh() => setState(() {});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.settings, color: _cyan),
                  const SizedBox(width: 8),
                  const Text('Settings',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold)),
                ],
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Kill switch',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text('Block all traffic if the tunnel drops',
                    style: TextStyle(color: Colors.white38)),
                value: _storage.getBoolPreference('kill_switch',
                    defaultValue: false),
                onChanged: (value) async {
                  await _storage.setBoolPreference('kill_switch', value);
                  await widget.onBootBundleChanged();
                  _refresh();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Block IPv6',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text('Prevent IPv6 leaks outside the tunnel',
                    style: TextStyle(color: Colors.white38)),
                value:
                    _storage.getBoolPreference('ipv6_block', defaultValue: true),
                onChanged: (value) async {
                  await _storage.setBoolPreference('ipv6_block', value);
                  await widget.onBootBundleChanged();
                  _refresh();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('DNS over HTTPS',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text('Encrypt DNS queries',
                    style: TextStyle(color: Colors.white38)),
                value: _storage.getBoolPreference('doh', defaultValue: true),
                onChanged: (value) async {
                  await _storage.setBoolPreference('doh', value);
                  await widget.onBootBundleChanged();
                  _refresh();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Auto-connect on boot',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text(
                    'Restore the last manual tunnel after device restart',
                    style: TextStyle(color: Colors.white38)),
                value: _settings.autoConnectOnBoot,
                onChanged: (value) async {
                  await _settings.setAutoConnectOnBoot(value);
                  await widget.onBootBundleChanged();
                  _refresh();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Dark mode',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text(
                    'Light theme available for daylight reading',
                    style: TextStyle(color: Colors.white38)),
                value: _settings.darkMode,
                onChanged: (value) async {
                  await _settings.setDarkMode(value);
                  _refresh();
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Accent color',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text('Personalize the interface color scheme',
                    style: TextStyle(color: Colors.white38)),
                trailing: SizedBox(
                  width: 150,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      for (var i = 0; i < AppTheme.accents.length; i++)
                        GestureDetector(
                          onTap: () async {
                            await _settings.setAccent(i);
                            _refresh();
                          },
                          child: Container(
                            width: 22,
                            height: 22,
                            margin: const EdgeInsets.only(left: 4),
                            decoration: BoxDecoration(
                              color: AppTheme.accents[i].primary,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _settings.accentIndex == i
                                    ? Colors.white
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Language',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text('Interface language',
                    style: TextStyle(color: Colors.white38)),
                trailing: DropdownButton<String>(
                  value: _settings.languageCode,
                  dropdownColor: _dark,
                  style: const TextStyle(color: Colors.white),
                  items: AppStrings.supportedLanguages
                      .map((l) => DropdownMenuItem(
                            value: l.code,
                            child: Text(l.label),
                          ))
                      .toList(),
                  onChanged: (value) async {
                    if (value == null) return;
                    await _settings.setLanguage(value);
                    _refresh();
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Split tunneling',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text('Choose which apps bypass the VPN',
                    style: TextStyle(color: Colors.white38)),
                trailing: const Icon(Icons.apps, color: _cyan, size: 20),
                onTap: () => showSplitTunnel(context),
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Rotate encryption keys',
                    style: TextStyle(color: _cyan)),
                subtitle: const Text(
                    'Re-seal all stored data under a fresh master key',
                    style: TextStyle(color: Colors.white38)),
                trailing: const Icon(Icons.sync_lock, color: _cyan, size: 20),
                onTap: widget.onRotateKeys,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Memory clean',
                    style: TextStyle(color: Colors.white)),
                subtitle: const Text('Clear app cache and free memory',
                    style: TextStyle(color: Colors.white38)),
                trailing:
                    const Icon(Icons.cleaning_services, color: _cyan, size: 20),
                onTap: widget.onCleanMemory,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Clear all data',
                    style: TextStyle(color: Colors.redAccent)),
                subtitle: const Text('Delete all configs, gateways, and settings',
                    style: TextStyle(color: Colors.white38)),
                trailing: const Icon(Icons.delete_forever,
                    color: Colors.redAccent, size: 20),
                onTap: widget.onClearData,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: widget.onRunLeakTest,
                icon: const Icon(Icons.science),
                label: const Text('Run leak test'),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: widget.onExportCrashLogs,
                icon: const Icon(Icons.bug_report),
                label: const Text('Export crash logs'),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.orange.shade800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
