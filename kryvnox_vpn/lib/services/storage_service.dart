import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/vpn_config.dart';
import '../models/hop_config.dart';
import '../models/gateway.dart';
import '../models/app_profile.dart';
import '../native/kryvnox_core_ffi.dart';
import 'crypto_service.dart';

class StorageService {
  static StorageService? _instance;
  static StorageService get instance => _instance ??= StorageService._();

  Directory? _dir;
  int _vaultHandle = 0;
  StorageService._();

  Future<void> init() async {
    final baseDir = await getApplicationDocumentsDirectory();
    final data = Directory('${baseDir.path}/kryvnox_data');
    if (!data.existsSync()) {
      await data.create(recursive: true);
    }
    _dir = data;
    await CryptoService.instance.init();

    if (_vaultHandle <= 0 && KryvnoxCoreFfi.instance.isAvailable) {
      final vaultKey = CryptoService.instance.deriveVaultKey();
      if (vaultKey != null) {
        try {
          _vaultHandle = KryvnoxCoreFfi.instance
              .openVault('${data.path}/kryvnox_vault.db', vaultKey);
        } finally {
          CryptoService.zero(vaultKey);
        }
      }
    }
  }

  bool get usingNativeVault => _vaultHandle > 0;

  Future<void> setPreference(String key, String value) async {
    if (_vaultHandle > 0) {
      KryvnoxCoreFfi.instance.setKv(_vaultHandle, 'pref_$key', value);
      return;
    }
    final f = _file(key);
    if (f == null) return;
    try {
      await f.writeAsString(await CryptoService.instance.seal(value));
    } catch (_) {}
  }

  String getPreference(String key, {String defaultValue = ''}) {
    if (_vaultHandle > 0) {
      return KryvnoxCoreFfi.instance.getKv(_vaultHandle, 'pref_$key') ??
          defaultValue;
    }
    final f = _file(key);
    if (f == null || !f.existsSync()) return defaultValue;
    try {
      final raw = f.readAsStringSync();
      final value = _openSync(raw);
      return value ?? defaultValue;
    } catch (_) {
      return defaultValue;
    }
  }

  bool getBoolPreference(String key, {bool defaultValue = false}) {
    final value = getPreference(key);
    if (value.isEmpty) return defaultValue;
    return value == 'true';
  }

  Future<void> setBoolPreference(String key, bool value) async {
    await setPreference(key, value ? 'true' : 'false');
  }

  Map<String, dynamic>? getJsonPreference(String key) {
    final value = getPreference(key);
    if (value.isEmpty) return null;
    try {
      return jsonDecode(value) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> setJsonPreference(
      String key, Map<String, dynamic> value) async {
    await setPreference(key, jsonEncode(value));
  }

  // ---- App profiles (named saved configs) ----

  Future<bool> saveProfile(AppProfile profile) async {
    final f = _file('app_profile_${profile.id}');
    if (f == null) return false;
    try {
      await f.writeAsString(
          CryptoService.instance.sealSync(jsonEncode(profile.toJson())));
      return true;
    } catch (_) {}
    return false;
  }

  AppProfile? getProfile(String id) {
    final f = _file('app_profile_$id');
    if (f == null || !f.existsSync()) return null;
    try {
      final opened = _openSync(f.readAsStringSync());
      if (opened == null) return null;
      return AppProfile.fromJson(jsonDecode(opened) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  List<AppProfile> getAllProfiles() {
    final dir = _dir;
    if (dir == null) return [];
    try {
      if (!dir.existsSync()) return [];
      final profiles = <AppProfile>[];
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (!name.startsWith('app_profile_') || !name.endsWith('.json')) {
          continue;
        }
        try {
          final opened = _openSync(entity.readAsStringSync());
          if (opened == null) continue;
          profiles
              .add(AppProfile.fromJson(jsonDecode(opened) as Map<String, dynamic>));
        } catch (_) {
          continue;
        }
      }
      profiles.sort((a, b) => a.name.compareTo(b.name));
      return profiles;
    } catch (_) {
      return [];
    }
  }

  Future<void> deleteProfile(String id) async {
    final f = _file('app_profile_$id');
    if (f == null) return;
    try {
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  File? _file(String key) {
    final dir = _dir;
    if (dir == null) return null;
    return File('${dir.path}/$key.json');
  }

  /// Synchronously opens a stored value. Sealed envelopes are decrypted
  /// (blocking; payloads are small). Legacy plaintext passes through as-is.
  /// Tampered or wrong-key payloads return null instead of corrupted data.
  String? _openSync(String raw) {
    if (!CryptoService.isSealed(raw)) return raw; // legacy plaintext
    try {
      return CryptoService.instance.openSync(raw);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _vaultRowForConfig(VpnConfig config) => {
        'id': config.id,
        'protocol': config.protocol,
        'country': config.country,
        'pingMs': config.pingMs,
        'reputationScore': config.reputationScore,
        'failCount': config.failCount,
        'lastSeen': config.lastSeen.toIso8601String(),
        'isWarmPool': config.isWarmPool,
        'rawJson': jsonEncode(config.toJson()),
      };

  // ---- VpnConfig ----
  Future<bool> saveConfig(VpnConfig config) async {
    if (_vaultHandle > 0) {
      return KryvnoxCoreFfi.instance
              .putConfigsBatch(_vaultHandle, [_vaultRowForConfig(config)]) ==
          1;
    }
    final f = _file('vpn_config_${config.id}');
    if (f == null) {
      return false;
    }
    try {
      await f.writeAsString(
          CryptoService.instance.sealSync(jsonEncode(config.toJson())));
      return true;
    } catch (_) {}
    return false;
  }

/// Top-level isolate worker for batch-saving configs off the UI thread.
Future<int> _saveConfigsBatchIsolate(List<VpnConfig> configs) async {
  if (configs.isEmpty) return 0;
  final storage = StorageService.instance;
  var saved = 0;

  // Native vault: single batched FFI call (fast, no per-file I/O).
  if (storage._vaultHandle > 0) {
    final rows = configs.map(_vaultRowForConfigStatic).toList();
    final result =
        KryvnoxCoreFfi.instance.putConfigsBatch(
          storage._vaultHandle,
          rows,
        );
    return result < 0 ? 0 : result;
  }

  // File fallback: sequential per-file writes, still off the UI thread.
  for (final c in configs) {
    try {
      if (await storage.saveConfig(c)) saved++;
    } catch (_) {}
  }
  return saved;
}

/// Static helper to build a vault row without an instance.
Map<String, dynamic> _vaultRowForConfigStatic(VpnConfig config) => {
      'id': config.id,
      'protocol': config.protocol,
      'country': config.country,
      'pingMs': config.pingMs,
      'reputationScore': config.reputationScore,
      'failCount': config.failCount,
      'lastSeen': config.lastSeen.toIso8601String(),
      'isWarmPool': config.isWarmPool,
      'rawJson': jsonEncode(config.toJson()),
    };

  /// Batch-persists multiple configs. Runs on the main isolate to ensure
  /// StorageService is properly initialized (vault handle / directory).
  Future<int> saveConfigsBatch(List<VpnConfig> configs) async {
    if (configs.isEmpty) return 0;
    var saved = 0;
    if (_vaultHandle > 0) {
      final rows = configs.map(_vaultRowForConfig).toList();
      final result = KryvnoxCoreFfi.instance.putConfigsBatch(_vaultHandle, rows);
      return result < 0 ? 0 : result;
    }
    for (final c in configs) {
      try {
        if (await saveConfig(c)) saved++;
      } catch (_) {}
    }
    return saved;
  }

  VpnConfig? getConfig(String id) {
    if (_vaultHandle > 0) {
      final raw = KryvnoxCoreFfi.instance.getConfigJson(_vaultHandle, id);
      if (raw == null) return null;
      try {
        return VpnConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        return null;
      }
    }
    final f = _file('vpn_config_$id');
    if (f == null) return null;
    try {
      if (!f.existsSync()) return null;
      final opened = _openSync(f.readAsStringSync());
      if (opened == null) return null;
      return VpnConfig.fromJson(
        jsonDecode(opened) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  List<VpnConfig> getAllConfigs() {
    if (_vaultHandle > 0) {
      final raw = KryvnoxCoreFfi.instance.getAllConfigsJson(_vaultHandle);
      if (raw == null) return [];
      try {
        final decoded = jsonDecode(raw) as List<dynamic>;
        return decoded
            .whereType<Map<String, dynamic>>()
            .map(VpnConfig.fromJson)
            .toList();
      } catch (_) {
        return [];
      }
    }
    final dir = _dir;
    if (dir == null) return [];
    try {
      if (!dir.existsSync()) return [];
      final configs = <VpnConfig>[];
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (!name.startsWith('vpn_config_') || !name.endsWith('.json')) {
          continue;
        }
        try {
          final opened = _openSync(entity.readAsStringSync());
          if (opened == null) {
            // Sealed payload not yet decrypted, or tampered — skip.
            continue;
          }
          final json = jsonDecode(opened) as Map<String, dynamic>;
          configs.add(VpnConfig.fromJson(json));
        } catch (_) {
          // Skip unreadable, corrupted or tampered config files
        }
      }
      return configs;
    } catch (_) {
      return [];
    }
  }

  // ---------------------------------------------------------------------------
  // Public-pool disk cache (single JSON file)
  //
  // The pool used to be materialised as hundreds of individual sealed files,
  // and reading them all back synchronously on the UI thread (getAllConfigs)
  // during startup / connect / refresh was a direct ANR source. The cache
  // file holds only public, untrusted pool entries that were fetched from
  // public URLs — never manual/user configs, which stay sealed per-file.
  // ---------------------------------------------------------------------------

  File? get _poolCacheFile =>
      _dir == null ? null : File('${_dir!.path}/pool_cache.json');

  Future<String?> readPoolCacheRaw() async {
    final file = _poolCacheFile;
    if (file == null) return null;
    try {
      if (!await file.exists()) return null;
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  Future<void> writePoolCacheRaw(String raw) async {
    final file = _poolCacheFile;
    if (file == null) return;
    try {
      await file.writeAsString(raw, flush: true);
    } catch (_) {
      // Cache is best-effort; the sealed per-config files remain authoritative.
    }
  }

  Future<void> deleteConfig(String id) async {
    if (_vaultHandle > 0) {
      KryvnoxCoreFfi.instance.deleteConfig(_vaultHandle, id);
      return;
    }
    final f = _file('vpn_config_$id');
    if (f == null) return;
    try {
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  Future<void> updateReputation(String id, int score, int failCount) async {
    final config = getConfig(id);
    if (config != null) {
      config.reputationScore = score;
      config.failCount = failCount;
      config.lastSeen = DateTime.now();
      await saveConfig(config);
    }
  }

  List<VpnConfig> getWarmPool({int minScore = 60}) {
    return getAllConfigs()
        .where((c) =>
            c.isWarmPool && c.reputationScore >= minScore && c.failCount < 2)
        .toList();
  }

  // ---- Free Pool metadata ----
  DateTime? getLastPoolRefresh() {
    if (_vaultHandle > 0) {
      final raw = KryvnoxCoreFfi.instance.getKv(_vaultHandle, 'last_pool_refresh');
      if (raw == null) return null;
      return DateTime.tryParse(raw.trim());
    }
    final f = _file('last_pool_refresh');
    if (f == null || !f.existsSync()) return null;
    try {
      final opened = _openSync(f.readAsStringSync());
      if (opened == null) return null;
      return DateTime.parse(opened.trim());
    } catch (_) {
      return null;
    }
  }

  Future<void> setLastPoolRefresh(DateTime time) async {
    if (_vaultHandle > 0) {
      KryvnoxCoreFfi.instance
          .setKv(_vaultHandle, 'last_pool_refresh', time.toIso8601String());
      return;
    }
    final f = _file('last_pool_refresh');
    if (f == null) return;
    try {
      await f.writeAsString(CryptoService.instance.sealSync(
        time.toIso8601String(),
      ));
    } catch (_) {}
  }

  // ---- Gateway ----
  Future<void> saveGateway(Gateway gateway) async {
    if (_vaultHandle > 0) {
      KryvnoxCoreFfi.instance.setKv(
          _vaultHandle, 'active_gateway', jsonEncode(gateway.toJson()));
      return;
    }
    final f = _file('active_gateway');
    if (f == null) return;
    try {
      await f.writeAsString(
          CryptoService.instance.sealSync(jsonEncode(gateway.toJson())));
    } catch (_) {}
  }

  Gateway? getActiveGateway() {
    if (_vaultHandle > 0) {
      final raw = KryvnoxCoreFfi.instance.getKv(_vaultHandle, 'active_gateway');
      if (raw == null) return null;
      try {
        return Gateway.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        return null;
      }
    }
    final f = _file('active_gateway');
    if (f == null) return null;
    try {
      if (!f.existsSync()) return null;
      final opened = _openSync(f.readAsStringSync());
      if (opened == null) return null;
      return Gateway.fromJson(
        jsonDecode(opened) as Map<String, dynamic>,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> rotateGateway() async {
    if (_vaultHandle > 0) {
      KryvnoxCoreFfi.instance.deleteKv(_vaultHandle, 'active_gateway');
      return;
    }
    final f = _file('active_gateway');
    if (f == null) return;
    try {
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  // ---- HopConfig ----
  Future<void> saveHop(HopConfig hop) async {
    if (_vaultHandle > 0) {
      KryvnoxCoreFfi.instance
          .setKv(_vaultHandle, 'hop_${hop.id}', jsonEncode(hop.toJson()));
      return;
    }
    final f = _file('hop_config_${hop.id}');
    if (f == null) return;
    try {
      await f.writeAsString(
          CryptoService.instance.sealSync(jsonEncode(hop.toJson())));
    } catch (_) {}
  }

  /// Re-seals all stored configs and preferences under a fresh master key.
  Future<int> rotateKeys() async {
    var count = 0;
    if (_vaultHandle > 0) {
      final configs = getAllConfigs();
      const kvKeys = [
        'pref_connection_mode',
        'pref_preset',
        'pref_kill_switch',
        'pref_doh',
        'pref_ipv6_block',
        'pref_rotation_paused',
        'pref_manual_protocol',
        'last_pool_refresh',
        'active_gateway',
      ];
      final kvSnapshot = <String, String>{};
      for (final k in kvKeys) {
        final v = KryvnoxCoreFfi.instance.getKv(_vaultHandle, k);
        if (v != null) kvSnapshot[k] = v;
      }

      KryvnoxCoreFfi.instance.wipeVault(_vaultHandle);
      KryvnoxCoreFfi.instance.closeVault(_vaultHandle);
      _vaultHandle = 0;

      await CryptoService.instance.rotateMasterKey();
      final newKey = CryptoService.instance.deriveVaultKey();
      final dir = _dir;
      if (newKey != null && dir != null) {
        try {
          _vaultHandle = KryvnoxCoreFfi.instance
              .openVault('${dir.path}/kryvnox_vault.db', newKey);
        } finally {
          CryptoService.zero(newKey);
        }
      }
      if (_vaultHandle > 0) {
        count += await saveConfigsBatch(configs);
        for (final entry in kvSnapshot.entries) {
          if (KryvnoxCoreFfi.instance
              .setKv(_vaultHandle, entry.key, entry.value)) {
            count++;
          }
        }
      }
      return count;
    }

    final dir = _dir;
    if (dir == null || !dir.existsSync()) {
      await CryptoService.instance.rotateMasterKey();
      return 0;
    }
    final plaintexts = <File, String>{};
    for (final entity in dir.listSync()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final opened = _openSync(entity.readAsStringSync());
        if (opened != null) {
          plaintexts[entity] = opened;
        }
      } catch (_) {}
    }
    await CryptoService.instance.rotateMasterKey();
    for (final entry in plaintexts.entries) {
      try {
        await entry.key
            .writeAsString(CryptoService.instance.sealSync(entry.value));
        count++;
      } catch (_) {}
    }
    return count;
  }

  /// Clears all persisted configs, preferences, keys, and SQLite vault data.
  Future<void> wipeAll() async {
    if (_vaultHandle > 0) {
      KryvnoxCoreFfi.instance.wipeVault(_vaultHandle);
      KryvnoxCoreFfi.instance.closeVault(_vaultHandle);
      _vaultHandle = 0;
    }
    final dir = _dir;
    if (dir != null && dir.existsSync()) {
      for (final entity in dir.listSync()) {
        try {
          if (entity is File) {
            await entity.delete();
          } else if (entity is Directory) {
            await entity.delete(recursive: true);
          }
        } catch (_) {}
      }
    }
    await CryptoService.instance.wipe();
  }
}
