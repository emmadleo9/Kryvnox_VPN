import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/app_settings.dart';
import '../services/storage_service.dart';
import '../theme.dart';
import 'split_tunnel_sheet.dart';

const _cyan = Color(0xFF00E5FF);
const _dark = Color(0xFF0A0E14);

/// Full settings sheet: security toggles, theme, language, key rotation,
/// memory/clear-data actions, split tunneling, leak test, crash-log export.
///
/// All labels resolve through [AppLocalizations] so switching the language
/// in the dropdown instantly re-localizes every entry (MaterialApp rebuilds
/// via AppSettings listener; this sheet rebuilds via its own setState).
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

  @override
  void initState() {
    super.initState();
    // Rebuild reactively when any setting changes (theme, language, accent…)
    _settings.addListener(_onSettingsChanged);
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  TextStyle get _titleStyle => const TextStyle(color: Colors.white);
  TextStyle get _subtitleStyle => const TextStyle(color: Colors.white38);

  /// A kill-switch-style toggle persisted directly in [StorageService];
  /// `onBootBundleChanged` re-syncs the native boot bundle after a change.
  Widget _rawToggle({
    required String key,
    required bool defaultValue,
    required String title,
    required String subtitle,
  }) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: _titleStyle),
      subtitle: Text(subtitle, style: _subtitleStyle),
      value: _storage.getBoolPreference(key, defaultValue: defaultValue),
      onChanged: (value) async {
        await _storage.setBoolPreference(key, value);
        await widget.onBootBundleChanged();
        _onSettingsChanged();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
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
                  Text(l.settings,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold)),
                ],
              ),
              const SizedBox(height: 16),
              _rawToggle(
                key: 'kill_switch',
                defaultValue: false,
                title: l.killSwitch,
                subtitle: l.killSwitchSubtitle,
              ),
              _rawToggle(
                key: 'ipv6_block',
                defaultValue: true,
                title: l.blockIpv6,
                subtitle: l.blockIpv6Subtitle,
              ),
              _rawToggle(
                key: 'doh',
                defaultValue: true,
                title: l.doh,
                subtitle: l.dohSubtitle,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.autoConnectOnBoot, style: _titleStyle),
                subtitle:
                    Text(l.autoConnectOnBootSubtitle, style: _subtitleStyle),
                value: _settings.autoConnectOnBoot,
                onChanged: (value) async {
                  await _settings.setAutoConnectOnBoot(value);
                  await widget.onBootBundleChanged();
                  _onSettingsChanged();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.darkModeText, style: _titleStyle),
                subtitle: Text(l.darkModeSubtitle, style: _subtitleStyle),
                value: _settings.darkMode,
                onChanged: (value) async {
                  await _settings.setDarkMode(value);
                  _onSettingsChanged();
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.accentColor, style: _titleStyle),
                subtitle: Text(l.accentColorSubtitle, style: _subtitleStyle),
                trailing: SizedBox(
                  width: 150,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      for (var i = 0; i < AppTheme.accents.length; i++)
                        GestureDetector(
                          onTap: () async {
                            await _settings.setAccent(i);
                            _onSettingsChanged();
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
                title: Text(l.language, style: _titleStyle),
                subtitle: Text(l.languageSubtitle, style: _subtitleStyle),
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
                    _onSettingsChanged();
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.splitTunneling, style: _titleStyle),
                subtitle:
                    Text(l.splitTunnelingSubtitle, style: _subtitleStyle),
                trailing: const Icon(Icons.apps, color: _cyan, size: 20),
                onTap: () => showSplitTunnel(context),
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title:
                    Text(l.rotateKeys, style: TextStyle(color: _cyan)),
                subtitle: Text(l.rotateKeysSubtitle, style: _subtitleStyle),
                trailing: const Icon(Icons.sync_lock, color: _cyan, size: 20),
                onTap: widget.onRotateKeys,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.memoryClean, style: _titleStyle),
                subtitle: Text(l.memoryCleanSubtitle, style: _subtitleStyle),
                trailing:
                    const Icon(Icons.cleaning_services, color: _cyan, size: 20),
                onTap: widget.onCleanMemory,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(l.clearAllData,
                    style: const TextStyle(color: Colors.redAccent)),
                subtitle: Text(l.clearAllDataSubtitle, style: _subtitleStyle),
                trailing: const Icon(Icons.delete_forever,
                    color: Colors.redAccent, size: 20),
                onTap: widget.onClearData,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: widget.onRunLeakTest,
                icon: const Icon(Icons.science),
                label: Text(l.runLeakTest),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: widget.onExportCrashLogs,
                icon: const Icon(Icons.bug_report),
                label: Text(l.exportCrashLogs),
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
