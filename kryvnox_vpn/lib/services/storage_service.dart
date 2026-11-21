import 'dart:io';
import 'package:hive/hive.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import '../models/vpn_config.dart';
import '../models/hop_config.dart';
import '../models/gateway.dart';

class StorageService {
  static StorageService? _instance;
  static StorageService get instance => _instance ??= StorageService._();

  Box<VpnConfig>? _configBox;
  Box<HopConfig>? _hopBox;
  Box<Gateway>? _gatewayBox;

  StorageService._();

  Future<void> init() async {
    final dir = await getApplicationDocumentsDirectory();
    Hive.init(dir.path);
    Hive.registerAdapter(VpnConfigAdapter());
    Hive.registerAdapter(HopConfigAdapter());
    Hive.registerAdapter(GatewayAdapter());

    _configBox = await Hive.openBox<VpnConfig>('vpn_configs');
    _hopBox = await Hive.openBox<HopConfig>('hop_configs');
    _gatewayBox = await Hive.openBox<Gateway>('gateways');
  }

  Future<void> saveConfig(VpnConfig config) async {
    await _configBox!.put(config.id, config);
  }

  VpnConfig? getConfig(String id) => _configBox?.get(id);

  List<VpnConfig> getAllConfigs() => _configBox?.values.toList() ?? [];

  Future<void> deleteConfig(String id) async {
    await _configBox?.delete(id);
  }

  Future<void> updateReputation(String id, int score, int failCount) async {
    final config = _configBox?.get(id);
    if (config != null) {
      config.reputationScore = score;
      config.failCount = failCount;
      config.lastSeen = DateTime.now();
      await config.save();
    }
  }

  List<VpnConfig> getWarmPool({int minScore = 60}) {
    return _configBox?.values
        .where((c) => c.isWarmPool && c.reputationScore >= minScore && c.failCount < 2)
        .toList() ?? [];
  }

  Future<void> saveGateway(Gateway gateway) async {
    await _gatewayBox!.put(gateway.id, gateway);
  }

  Gateway? getActiveGateway() => _gatewayBox?.values.firstWhere(
        (g) => g.isActive,
        orElse: () => throw StateError('No active gateway'),
      );

  Future<void> rotateGateway() async {
    final current = getActiveGateway();
    if (current != null) {
      current.isActive = false;
      await current.save();
    }
  }

  Future<void> saveHop(HopConfig hop) async {
    await _hopBox!.put(hop.id, hop);
  }
}
