class VpnConfig {
  String id;
  String name;
  String protocol;
  String country;
  String rawConfig;
  int pingMs;
  double speedMbps;
  int uptimeMinutes;
  int failCount;
  int reputationScore;
  DateTime lastSeen;
  bool isWarmPool;

  VpnConfig({
    required this.id,
    required this.name,
    required this.protocol,
    required this.country,
    required this.rawConfig,
    this.pingMs = 9999,
    this.speedMbps = 0.0,
    this.uptimeMinutes = 0,
    this.failCount = 0,
    this.reputationScore = 0,
    required this.lastSeen,
    this.isWarmPool = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'protocol': protocol,
        'country': country,
        'rawConfig': rawConfig,
        'pingMs': pingMs,
        'speedMbps': speedMbps,
        'uptimeMinutes': uptimeMinutes,
        'failCount': failCount,
        'reputationScore': reputationScore,
        'lastSeen': lastSeen.toIso8601String(),
        'isWarmPool': isWarmPool,
      };

  factory VpnConfig.fromJson(Map<String, dynamic> json) => VpnConfig(
        id: json['id'],
        name: json['name'],
        protocol: json['protocol'],
        country: json['country'],
        rawConfig: json['rawConfig'],
        pingMs: json['pingMs'],
        speedMbps: json['speedMbps'],
        uptimeMinutes: json['uptimeMinutes'],
        failCount: json['failCount'],
        reputationScore: json['reputationScore'],
        lastSeen: DateTime.parse(json['lastSeen']),
        isWarmPool: json['isWarmPool'],
      );
}
