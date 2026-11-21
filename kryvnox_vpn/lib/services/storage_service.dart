import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/vpn_config.dart';
import '../models/hop_config.dart';
import '../models/gateway.dart';

class StorageService {
  static StorageService? _instance;
  static StorageService get instance => _instance ??= StorageService._();

  SharedPreferences? _prefs;
  StorageService._();

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
  }

  // ---- VpnConfig ----
  Future<void> saveConfig(VpnConfig config) async {
    final key = 'vpn_config_${config.id}';
    await _prefs?.setString(key, jsonEncode(config.toJson()));
  }

  VpnConfig? getConfig(String id) {
    final key = 'vpn_config_$id';
    final json = _prefs?.getString(key);
    if (json == null) return null;
    return VpnConfig.fromJson(jsonDecode(json));
  }

  List<VpnConfig> getAllConfigs() {
    final keys = _prefs?.getKeys().where((k) => k.startsWith('vpn_config_')).toList() ?? [];
    return keys.map((k) => VpnConfig.fromJson(jsonDecode(_prefs!.getString(k)!))).toList();
  }

  Future<void> deleteConfig(String id) async {
    final key = 'vpn_config_$id';
    await _prefs?.remove(key);
  }

  // ---- Reputation / scoring ----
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
        .where((c) => c.isWarmPool && c.reputationScore >= minScore && c.failCount < 2)
        .toList();
  }

  // ---- Gateway ----
  Future<void> saveGateway(Gateway gateway) async {
    await _prefs?.setString('active_gateway', jsonEncode(gateway.toJson()));
  }

  Gateway? getActiveGateway() {
    final json = _prefs?.getString('active_gateway');
    if (json == null) return null;
    return Gateway.fromJson(jsonDecode(json));
  }

  Future<void> rotateGateway() async {
    await _prefs?.remove('active_gateway');
  }

  // ---- HopConfig ----
  Future<void> saveHop(HopConfig hop) async {
    final key = 'hop_config_${hop.id}';
    await _prefs?.setString(key, jsonEncode(hop.toJson()));
  }
}
