class HopConfig {
  String id;
  int hopNumber;
  String protocol;
  String country;
  String configId;
  DateTime createdAt;

  HopConfig({
    required this.id,
    required this.hopNumber,
    required this.protocol,
    required this.country,
    required this.configId,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'hopNumber': hopNumber,
        'protocol': protocol,
        'country': country,
        'configId': configId,
        'createdAt': createdAt.toIso8601String(),
      };

  factory HopConfig.fromJson(Map<String, dynamic> json) => HopConfig(
        id: json['id'],
        hopNumber: json['hopNumber'],
        protocol: json['protocol'],
        country: json['country'],
        configId: json['configId'],
        createdAt: DateTime.parse(json['createdAt']),
      );
}
