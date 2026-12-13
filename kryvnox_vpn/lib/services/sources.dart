/// Public configuration feeds read by [FreePoolScraper].
class VpnSource {
  final String id;
  final String name;
  final String url;
  final String format;
  final int share;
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

  /// VPNGate (University of Tsukuba) provides inline OpenVPN profiles.
  static const vpngate = VpnSource(
    id: 'vpngate',
    name: 'VPNGate',
    url: 'https://www.vpngate.net/api/iphone/',
    format: 'vpngate_csv',
    share: 60,
  );

  /// Public VLESS, VMess, Trojan, Shadowsocks, and other supported links.
  static const v2rayCollector = VpnSource(
    id: 'v2ray_collector',
    name: 'V2ray Collector',
    url:
        'https://raw.githubusercontent.com/MohammadBahemmat/V2ray-Collector/main/all_servers.txt',
    format: 'plain_links',
    share: 10,
  );

  /// Public subscription maintained by the mfuu/FreeProxies project.
  static const mfuuFreeProxies = VpnSource(
    id: 'mfuu_freeproxies',
    name: 'mfuu FreeProxies',
    url: 'https://raw.githubusercontent.com/mfuu/FreeProxies/master/sub',
    format: 'base64_sub',
    share: 5,
  );

  static const soliSpiritVless = VpnSource(
    id: 'solispirit_vless',
    name: 'SoliSpirit VLESS',
    url:
        'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/vless.txt',
    format: 'plain_links',
    share: 5,
  );

  static const soliSpiritVmess = VpnSource(
    id: 'solispirit_vmess',
    name: 'SoliSpirit VMess',
    url:
        'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/vmess.txt',
    format: 'plain_links',
    share: 5,
  );

  static const soliSpiritTrojan = VpnSource(
    id: 'solispirit_trojan',
    name: 'SoliSpirit Trojan',
    url:
        'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/trojan.txt',
    format: 'plain_links',
    share: 5,
  );

  static const soliSpiritShadowsocks = VpnSource(
    id: 'solispirit_shadowsocks',
    name: 'SoliSpirit Shadowsocks',
    url:
        'https://raw.githubusercontent.com/SoliSpirit/v2ray-configs/main/Protocols/ss.txt',
    format: 'plain_links',
    share: 5,
  );

  /// Public WireGuard links (mostly Cloudflare WARP), one wireguard://
  /// URI per line. Desktop sing-box verified plain (reserved/wnoise
  /// stripped) handshakes against these endpoints.
  static const warpWireguard = VpnSource(
    id: 'warp_wireguard',
    name: 'WireGuard WARP pool',
    url:
        'https://raw.githubusercontent.com/ndsphonemy/proxy-sub/refs/heads/main/wg.txt',
    format: 'plain_links',
    share: 10,
  );

  /// Backup VPNGate endpoint; disabled unless the primary source is unavailable.
  static const vpngateMirror1 = VpnSource(
    id: 'vpngate_mirror1',
    name: 'VPNGate Mirror (backup)',
    url: 'https://www.vpngate.net/api/iphone/?host=1',
    format: 'vpngate_csv',
    enabled: false,
  );

  /// Additional fallback feeds for when primary sources are down.
  static const freeVpnOrg = VpnSource(
    id: 'free_vpn_org',
    name: 'FreeVPN.org',
    url: 'https://www.freevpn.org/downloads/OpenVPN-Config.zip',
    format: 'plain_links',
    enabled: false,
  );

  /// VPNBook free OpenVPN profiles.
  static const vpnbook = VpnSource(
    id: 'vpnbook',
    name: 'VPNBook',
    url:
        'https://www.vpnbook.com/free-openvpn-account/VPNBook.com-OpenVPN-Euro1.txt',
    format: 'plain_links',
    enabled: false,
  );

  static const List<VpnSource> all = [
    vpngate,
    v2rayCollector,
    mfuuFreeProxies,
    soliSpiritVless,
    soliSpiritVmess,
    soliSpiritTrojan,
    soliSpiritShadowsocks,
    warpWireguard,
    vpngateMirror1,
    freeVpnOrg,
    vpnbook,
  ];

  static List<VpnSource> get enabled =>
      all.where((source) => source.enabled).toList();
}
