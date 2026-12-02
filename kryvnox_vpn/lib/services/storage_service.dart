import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../models/vpn_config.dart';
import '../models/hop_config.dart';
import '../models/gateway.dart';

class StorageService {
  static StorageService? _instance;
  static StorageService get instance => _instance ??= StorageService._();

  Directory? _dir;
  StorageService._();

  Future<void> init() async {
    try {
      final baseDir = await getApplicationDocumentsDirectory();
      final data = Directory('${baseDir.path}/kryvnox_data');
      if (!data.existsSync()) {
        await data.create(recursive: true);
      }
      _dir = data;
    } catch (_) {
      _dir = null;
    }
  }

  Future<void> setPreference(String key, String value) async {
    final f = _file(key);
    if (f == null) return;
    await f.writeAsString(value);
  }

  String getPreference(String key, {String defaultValue = ''}) {
    final f = _file(key);
    if (f == null || !f.existsSync()) return defaultValue;
    try {
      return f.readAsStringSync();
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

  // ---- VpnConfig ----
  Future<bool> saveConfig(VpnConfig config) async {
    final f = _file('vpn_config_${config.id}');
    if (f == null) {
      return false;
    }
    try {
      await f.writeAsString(jsonEncode(config.toJson()));
      return true;
    } catch (_) {}
    return false;
  }

  VpnConfig? getConfig(String id) {
    final f = _file('vpn_config_$id');
    if (f == null) return null;
    try {
      if (!f.existsSync()) return null;
      return VpnConfig.fromJson(
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
      );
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
          final json =
              jsonDecode(entity.readAsStringSync()) as Map<String, dynamic>;
          configs.add(VpnConfig.fromJson(json));
        } catch (_) {
          // Skip unreadable or corrupted config files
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
      return DateTime.parse(f.readAsStringSync().trim());
    } catch (_) {
      return null;
    }
  }

  Future<void> setLastPoolRefresh(DateTime time) async {
    final f = _file('last_pool_refresh');
    if (f == null) return;
    try {
      await f.writeAsString(time.toIso8601String());
    } catch (_) {}
  }

  // ---- Gateway ----
  Future<void> saveGateway(Gateway gateway) async {
    final f = _file('active_gateway');
    if (f == null) return;
    try {
      await f.writeAsString(jsonEncode(gateway.toJson()));
    } catch (_) {}
  }

  Gateway? getActiveGateway() {
    final f = _file('active_gateway');
    if (f == null) return null;
    try {
      if (!f.existsSync()) return null;
      return Gateway.fromJson(
        jsonDecode(f.readAsStringSync()) as Map<String, dynamic>,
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
      await f.writeAsString(jsonEncode(hop.toJson()));
    } catch (_) {}
  }
}
