import 'package:flutter/foundation.dart';

import '../models/app_profile.dart';
import 'storage_service.dart';

/// App-wide user preferences, persisted as sealed preferences via
/// [StorageService]. Exposed as ChangeNotifier so MaterialApp rebuilds
/// when theme/locale change.
class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final AppSettings instance = AppSettings._();

  final StorageService _storage = StorageService.instance;

  // ---- Theme ----
  bool _darkMode = true;
  bool get darkMode => _darkMode;

  int _accentIndex = 0; // index into AppTheme.accents (see lib/theme.dart)
  int get accentIndex => _accentIndex;

  // ---- Language ----
  String _languageCode = 'system'; // 'system' | 'en' | 'ur' | 'hi' | 'ar' | 'es'
  String get languageCode => _languageCode;

  // ---- Behaviour ----
  bool _autoConnectOnBoot = false;
  bool get autoConnectOnBoot => _autoConnectOnBoot;

  int _rotationIntervalMinutes = 7;
  int get rotationIntervalMinutes => _rotationIntervalMinutes;

  SplitTunnelRules _splitTunnel = SplitTunnelRules();
  SplitTunnelRules get splitTunnel => _splitTunnel;

  Future<void> load() async {
    try {
      _darkMode = _storage.getBoolPreference('dark_mode', defaultValue: true);
      _accentIndex = int.tryParse(_storage.getPreference('accent_index')) ?? 0;
      _languageCode =
          _storage.getPreference('language', defaultValue: 'system');
      _autoConnectOnBoot = _storage.getBoolPreference('auto_connect_on_boot');
      _rotationIntervalMinutes =
          int.tryParse(_storage.getPreference('rotation_interval_minutes')) ?? 7;
      _splitTunnel = SplitTunnelRules.fromJson(
        _storage.getJsonPreference('split_tunnel') ?? {},
      );
    } catch (_) {
      // Storage unavailable — keep defaults so the UI still renders.
    }
  }

  Future<void> setDarkMode(bool value) async {
    _darkMode = value;
    notifyListeners();
    await _storage.setBoolPreference('dark_mode', value);
  }

  Future<void> setAccent(int index) async {
    _accentIndex = index.clamp(0, kAccentCount - 1);
    notifyListeners();
    await _storage.setPreference('accent_index', '$_accentIndex');
  }

  Future<void> setLanguage(String code) async {
    _languageCode = code;
    notifyListeners();
    await _storage.setPreference('language', code);
  }

  Future<void> setAutoConnectOnBoot(bool value) async {
    _autoConnectOnBoot = value;
    notifyListeners();
    await _storage.setBoolPreference('auto_connect_on_boot', value);
  }

  Future<void> setRotationIntervalMinutes(int minutes) async {
    _rotationIntervalMinutes = minutes.clamp(1, 120);
    notifyListeners();
    await _storage.setPreference('rotation_interval_minutes', '$_rotationIntervalMinutes');
  }

  Future<void> setSplitTunnel(SplitTunnelRules rules) async {
    _splitTunnel = rules;
    notifyListeners();
    await _storage.setJsonPreference('split_tunnel', rules.toJson());
  }
}
