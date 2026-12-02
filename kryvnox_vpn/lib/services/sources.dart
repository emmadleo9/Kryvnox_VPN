/// Kryvnox Free Pool — live public VPN configuration sources.
///
/// Each entry is a live URL whose contents are fetched, parsed into
/// [VpnConfig]s by `FreePoolScraper`, and stored via `StorageService`.
class VpnSource {
  final String id;
  final String name;
  final String url;
  final String
      format; // 'vpngate_csv' | 'base64_sub' | 'plain_links' | 'openvpn_inline'
  final int share; // % of the pool this source represents (per PLAN_V2.md)
  final bool enabled;

  const VpnSource({
    required this.id,
    required this.name,
    required this.url,
    required this.format,
    this.share = 0,
    this.enabled = true,
  });
}

class VpnSources {
  VpnSources._();

  /// VPNGate (University of Tsukuba) — public OpenVPN mirror list.
  /// The API endpoint returns CSV with inline base64 OpenVPN .ovpn files.
  static const vpngate = VpnSource(
    id: 'vpngate',
    name: 'VPNGate',
    url: 'https://www.vpngate.net/api/iphone/',
    format: 'vpngate_csv',
    share: 60,
  );

  /// VPNGate mirrors (in case the main endpoint is unreachable).
  static const vpngateMirror1 = VpnSource(
    id: 'vpngate_mirror1',
    name: 'VPNGate Mirror (backup)',
    url: 'https://www.vpngate.net/api/iphone/?host=1',
    format: 'vpngate_csv',
    enabled: false,
  );

  /// GitHub v2rayfree-style aggregate lists (VLESS / VMess / Trojan / SS).
  /// barry-far's repo is updated hourly with split protocol lists.
  static const v2rayfreeMain = VpnSource(
    id: 'v2rayfree_main',
    name: 'GitHub v2rayfree (all configs)',
    url:
        'https://raw.githubusercontent.com/barry-far/V2ray-Configs/main/All_Configs_Sub.txt',
    format: 'base64_sub',
    share: 15,
  );

  static const v2rayfreeVless = VpnSource(
    id: 'v2rayfree_vless',
    name: 'GitHub v2rayfree (VLESS)',
    url:
        'https://raw.githubusercontent.com/barry-far/V2ray-Configs/main/Splitted-By-Protocol/vless.txt',
    format: 'plain_links',
    share: 5,
  );

  static const v2rayfreeTrojan = VpnSource(
    id: 'v2rayfree_trojan',
    name: 'GitHub v2rayfree (Trojan)',
    url:
        'https://raw.githubusercontent.com/barry-far/V2ray-Configs/main/Splitted-By-Protocol/trojan.txt',
    format: 'plain_links',
    share: 3,
  );

  static const v2rayfreeSS = VpnSource(
    id: 'v2rayfree_ss',
    name: 'GitHub v2rayfree (Shadowsocks)',
    url:
        'https://raw.githubusercontent.com/barry-far/V2ray-Configs/main/Splitted-By-Protocol/ss.txt',
    format: 'plain_links',
    share: 2,
  );

  /// v2ray-sub backup subscription list.
  static const v2raySub = VpnSource(
    id: 'v2ray_sub',
    name: 'GitHub v2ray-sub (backup)',
    url: 'https://raw.githubusercontent.com/mfuu/v2ray/master/v2ray',
    format: 'base64_sub',
    share: 10,
  );

  /// PublicVPNList — emergency backup, plain OpenVPN/WireGuard link lists.
  static const publicVpnList = VpnSource(
    id: 'publicvpnlist',
    name: 'PublicVPNList (emergency)',
    url:
        'https://raw.githubusercontent.com/khosen/V2Ray-Config/main/Splitted-By-Protocol/mixed.txt',
    format: 'plain_links',
    share: 5,
  );

  /// All sources, in pool-share order (matches PLAN_V2.md section 5).
  static const List<VpnSource> all = [
    vpngate,
    v2rayfreeMain,
    v2raySub,
    v2rayfreeVless,
    v2rayfreeTrojan,
    v2rayfreeSS,
    publicVpnList,
    vpngateMirror1,
  ];

  static List<VpnSource> get enabled => all.where((s) => s.enabled).toList();
}
