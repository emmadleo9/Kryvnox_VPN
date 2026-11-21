import 'package:hive/hive.dart';

part 'gateway.g.dart';

@HiveType(typeId: 2)
class Gateway extends HiveObject {
  @HiveField(0)
  String id;

  @HiveField(1)
  List<HopConfig> hops;

  @HiveField(2)
  DateTime createdAt;

  @HiveField(3)
  DateTime expiresAt;

  @HiveField(4)
  bool isActive;

  Gateway({
    required this.id,
    required this.hops,
    required this.createdAt,
    required this.expiresAt,
    this.isActive = false,
  });
}
