import 'hop_config.dart';

class Gateway {
  String id;
  List<HopConfig> hops;
  DateTime createdAt;
  DateTime expiresAt;
  bool isActive;

  Gateway({
    required this.id,
    required this.hops,
    required this.createdAt,
    required this.expiresAt,
    this.isActive = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'hops': hops.map((h) => h.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
        'expiresAt': expiresAt.toIso8601String(),
        'isActive': isActive,
      };

  factory Gateway.fromJson(Map<String, dynamic> json) => Gateway(
        id: json['id'],
        hops: (json['hops'] as List).map((h) => HopConfig.fromJson(h)).toList(),
        createdAt: DateTime.parse(json['createdAt']),
        expiresAt: DateTime.parse(json['expiresAt']),
        isActive: json['isActive'],
      );
}
