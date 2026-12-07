import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../models/vpn_config.dart';
import '../models/hop_config.dart';
import '../models/gateway.dart';
import 'crypto_service.dart';

class StorageService {
  static StorageService? _instance;
  static StorageService get instance => _instance ??= StorageService._();

  Directory? _dir;
  StorageService._();

  Future<void> init() async {
    final baseDir = await getApplicationDocumentsDirectory();
    final data = Directory('${baseDir.path}/kryvnox_data');
    if (!data.existsSync()) {
      await data.create(recursive: true);
    }
    _dir = data;
    await CryptoService.instance.init();
  }

  Future<void> setPreference(String key, String value) async {
    final f = _file(key);
    if (f == null) return;
    try {
      await f.writeAsString(await CryptoService.instance.seal(value));
    } catch (_) {}
  }

  String getPreference(String key, {String defaultValue = ''}) {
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

  File? _file(String key) {
    final dir = _dir;
    if (dir == null) return null;
    return File('${dir.path}/$key.json');
  }

  /// Synchronously opens a stored value. Sealed envelopes are decrypted
  /// (blocking; payloads are small). Legacy plaintext is upgraded in place:
  /// the value is re-sealed with the current envelope format and rewritten to
  /// disk, so pre-crypto files do not remain readable forever. Tampered or
  /// wrong-key payloads return null instead of corrupted data.
  String? _openSync(String raw) {
    if (!CryptoService.isSealed(raw)) {
      _upgradeLegacyPlaintext(raw);
      return raw; // legacy plaintext
    }
    try {
      return CryptoService.instance.openSync(raw);
    } catch (_) {
      return null;
    }
  }

  /// Best-effort in-place upgrade of a legacy plaintext file to a sealed
  /// envelope. Failures are ignored — the value is still returned this time
  /// and the next read retries the upgrade.
  void _upgradeLegacyPlaintext(String raw) {
    final dir = _dir;
    if (dir == null) return;
    final f = _fileForUpgrade(raw);
    if (f == null) return;
    try {
      f.writeAsStringSync(CryptoService.instance.sealSync(raw), flush: true);
    } catch (_) {
      // Upgrade failed; plaintext passes through again until a later read.
    }
  }

  /// Finds which storage file currently contains [raw] so the lazy legacy
  /// upgrade can rewrite exactly that file. Scans the data dir only when the
  /// caller did not supply a known file (the sync read path has no file arg).
  File? _fileForUpgrade(String raw) {
    final dir = _dir;
    if (dir == null) return null;
    try {
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        try {
          if (entity.readAsStringSync() == raw) return entity;
        } catch (_) {
          continue;
        }
      }
    } catch (_) {}
    return null;
  }

  // ---- VpnConfig ----
  Future<bool> saveConfig(VpnConfig config) async {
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

  VpnConfig? getConfig(String id) {
    final f = _file('vpn_config_$id');
    if (f == null) return null;
    try {
      if (!f.existsSync()) return null;
      final opened = _openSync(f.readAsStringSync());
      if (opened == null) return null;
      final json = jsonDecode(opened) as Map<String, dynamic>;
      return VpnConfig.fromJson(json);
    } catch (_) {
      return null;
    }
  }

  List<VpnConfig> getAllConfigs() {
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

  Future<void> deleteConfig(String id) async {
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
    final f = _file('active_gateway');
    if (f == null) return;
    try {
      await f.writeAsString(
          CryptoService.instance.sealSync(jsonEncode(gateway.toJson())));
    } catch (_) {}
  }

  Gateway? getActiveGateway() {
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
    final f = _file('active_gateway');
    if (f == null) return;
    try {
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }

  // ---- HopConfig ----
  Future<void> saveHop(HopConfig hop) async {
    final f = _file('hop_config_${hop.id}');
    if (f == null) return;
    try {
      await f.writeAsString(
          CryptoService.instance.sealSync(jsonEncode(hop.toJson())));
    } catch (_) {}
  }

  // ---- Panic wipe & key rotation ----

  /// Deletes every file in the data directory AND destroys the master key.
  /// After this returns, no key material or sealed data survives on device.
  /// Used by the "Clear all data" / panic-wipe action.
  Future<void> wipeAll() async {
    final dir = _dir;
    if (dir != null && dir.existsSync()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
    _dir = null;
    await CryptoService.instance.wipe();
  }

  /// Rotates the master key and re-seals every stored value under it.
  /// Values that cannot be opened (corrupted/tampered) are deleted rather
  /// than carried over. Returns the number of values re-sealed.
  Future<int> rotateKeys() async {
    final dir = _dir;
    if (dir == null || !dir.existsSync()) {
      await CryptoService.instance.rotateMasterKey();
      return 0;
    }

    // Read everything under the CURRENT key first.
    final readable = <String, String>{}; // filename -> plaintext
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isNotEmpty
          ? entity.uri.pathSegments.last
          : '';
      if (!name.endsWith('.json')) continue;
      try {
        final raw = entity.readAsStringSync();
        if (!CryptoService.isSealed(raw)) {
          readable[name] = raw; // legacy plaintext carries over as-is
          continue;
        }
        final opened = CryptoService.instance.openSync(raw);
        if (opened == null) {
          // Unreadable under the old key: not trustworthy, drop it.
          try {
            entity.deleteSync();
          } catch (_) {}
          continue;
        }
        readable[name] = opened;
      } catch (_) {
        continue;
      }
    }

    // Swap the key, then re-seal everything under the new one.
    await CryptoService.instance.rotateMasterKey();
    var count = 0;
    for (final entry in readable.entries) {
      try {
        final f = File('${dir.path}/${entry.key}');
        await f.writeAsString(
            CryptoService.instance.sealSync(entry.value), flush: true);
        count++;
      } catch (_) {}
    }
    return count;
  }
}
