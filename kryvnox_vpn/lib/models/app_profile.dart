/// A named, saved tunnel configuration profile.
///
/// Profiles let users store multiple WireGuard/OpenVPN configs (or pasted
/// raw text) under friendly names and switch between them without retyping.
/// Stored through [StorageService] as sealed envelopes, like other secrets.
class AppProfile {
  String id;
  String name;
  String protocol; // 'wireguard' | 'openvpn'
  String rawConfig;
  DateTime createdAt;
  DateTime lastUsed;

  AppProfile({
    required this.id,
    required this.name,
    required this.protocol,
    required this.rawConfig,
    required this.createdAt,
    DateTime? lastUsed,
  }) : lastUsed = lastUsed ?? createdAt;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'protocol': protocol,
        'rawConfig': rawConfig,
        'createdAt': createdAt.toIso8601String(),
        'lastUsed': lastUsed.toIso8601String(),
      };

  factory AppProfile.fromJson(Map<String, dynamic> json) => AppProfile(
        id: json['id'] as String,
        name: json['name'] as String,
        protocol: json['protocol'] as String,
        rawConfig: json['rawConfig'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String),
        lastUsed: DateTime.parse(json['lastUsed'] as String),
      );

  /// Derives a profile id from a name so the same name maps to the same
  /// file across restarts (one profile per name).
  static String idForName(String name) => 'profile_' +
      name.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_');
}

/// Per-app split tunneling rules.
///
/// `bypass` lists Android package names that must NOT route through the
/// tunnel (banking apps, local services). `only` (empty by default) lists
/// the inverse: only these apps use the tunnel.
class SplitTunnelRules {
  List<String> bypass;
  List<String> only;

  SplitTunnelRules({
    List<String>? bypass,
    List<String>? only,
  })  : bypass = bypass ?? [],
        only = only ?? [];

  bool get isEmpty => bypass.isEmpty && only.isEmpty;

  Map<String, dynamic> toJson() => {'bypass': bypass, 'only': only};

  factory SplitTunnelRules.fromJson(Map<String, dynamic> json) =>
      SplitTunnelRules(
        bypass: (json['bypass'] as List<dynamic>? ?? [])
            .map((e) => e.toString())
            .toList(),
        only: (json['only'] as List<dynamic>? ?? [])
            .map((e) => e.toString())
            .toList(),
      );
}

/// Number of named accent palettes (see lib/theme.dart). Kept here so the
/// settings service can clamp the persisted index without importing Flutter.
class AppTheme {
  static const accentCount = 5;
}
