import 'dart:convert';
import 'dart:io';
import '../models/vpn_config.dart';
import '../models/hop_config.dart';
import '../models/gateway.dart';

class StorageService {
  static StorageService? _instance;
  static StorageService get instance => _instance ??= StorageService._();

  Directory? _dir;
  StorageService._();

  Future<void> init() async {
    _dir = Directory.current;
    final data = Directory('${_dir!.path}/kryvnox_data');
    if (!data.existsSync()) await data.create(recursive: true);
    _dir = data;
  }

  File _file(String key) => File('${_dir!.path}/$key.json');

  // ---- VpnConfig ----
  Future<void> saveConfig(VpnConfig config) async {
    await _file('vpn_config_${config.id}').writeAsString(jsonEncode(config.toJson()));
  }

  VpnConfig? getConfig(String id) {
    final f = _file('vpn_config_$id');
    if (!f.existsSync()) return null;
    return VpnConfig.fromJson(jsonDecode(f.readAsStringSync()));
  }

  List<VpnConfig> getAllConfigs() {
    final dir = _dir!;
    if (!dir.existsSync()) return [];
    return dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.startsWith('${dir.path}/vpn_config_'))
        .map((f) => VpnConfig.fromJson(jsonDecode(f.readAsStringSync())))
        .toList();
  }

  Future<void> deleteConfig(String id) async {
    final f = _file('vpn_config_$id');
    if (f.existsSync()) await f.delete();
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
        .where((c) => c.isWarmPool && c.reputationScore >= minScore && c.failCount < 2)
        .toList();
  }

  // ---- Gateway ----
  Future<void> saveGateway(Gateway gateway) async {
    await _file('active_gateway').writeAsString(jsonEncode(gateway.toJson()));
  }

  Gateway? getActiveGateway() {
    final f = _file('active_gateway');
    if (!f.existsSync()) return null;
    return Gateway.fromJson(jsonDecode(f.readAsStringSync()));
  }

  Future<void> rotateGateway() async {
    final f = _file('active_gateway');
    if (f.existsSync()) await f.delete();
  }

  // ---- HopConfig ----
  Future<void> saveHop(HopConfig hop) async {
    await _file('hop_config_${hop.id}').writeAsString(jsonEncode(hop.toJson()));
  }
}
