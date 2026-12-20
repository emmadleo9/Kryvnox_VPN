import 'package:flutter/material.dart';

import '../theme.dart';

/// DNS + WebRTC leak test results sheet, shown while the tunnel is up.
class LeakTestSheet extends StatelessWidget {
  final String dnsIp;
  final String dnsCountry;
  final String tunnelIp;
  final String preConnectIp;
  final bool webrtcAvailable;
  final List<String> webrtcIps;
  final bool webrtcLeak;

  const LeakTestSheet({
    super.key,
    required this.dnsIp,
    required this.dnsCountry,
    required this.tunnelIp,
    required this.preConnectIp,
    required this.webrtcAvailable,
    required this.webrtcIps,
    required this.webrtcLeak,
  });

  @override
  Widget build(BuildContext context) {
    // Verdict rules:
    // - FAILED / tunnel not routing: the DNS-test egress is unavailable,
    //   or it still equals the real IP captured before connect (traffic
    //   never entered the tunnel).
    // - LEAK: DNS egress differs from the tunnel's verified egress IP.
    // - NO LEAKS: DNS egress matches the tunnel IP (and changed vs the
    //   pre-connect IP when that was captured) and no WebRTC leak.
    const badIps = {'Offline', 'Unknown', 'Blocked', '-', ''};
    final dnsBad = badIps.contains(dnsIp);
    final ipUnchanged = !badIps.contains(preConnectIp) && dnsIp == preConnectIp;
    final tunnelNotRouting = dnsBad || ipUnchanged;
    final dnsThroughTunnel =
        !tunnelNotRouting && !badIps.contains(tunnelIp) && dnsIp == tunnelIp;
    final dnsLeak = !tunnelNotRouting && !dnsThroughTunnel;
    final anyLeak = dnsLeak || webrtcLeak;
    final allClear = dnsThroughTunnel && !anyLeak;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Leak Test',
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: kBrandCyan)),
            const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: tunnelNotRouting
                        ? Colors.redAccent.withValues(alpha: 0.2)
                        : anyLeak
                            ? Colors.redAccent.withValues(alpha: 0.2)
                            : kBrandCyan.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: tunnelNotRouting
                          ? Colors.redAccent
                          : anyLeak
                              ? Colors.redAccent
                              : kBrandCyan,
                      width: 1,
                    ),
                  ),
                  child: Text(
                    tunnelNotRouting
                        ? 'FAILED - TUNNEL NOT ROUTING'
                        : allClear
                            ? 'NO LEAKS'
                            : 'LEAK DETECTED',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: tunnelNotRouting
                          ? Colors.redAccent
                          : anyLeak
                              ? Colors.redAccent
                              : kBrandCyan,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            LeakRow(
              label: 'Tunnel',
              value: tunnelIp,
              leaked: tunnelNotRouting,
              detail: 'IP before connect: $preConnectIp',
            ),
            const SizedBox(height: 10),
            LeakRow(
              label: 'DNS',
              value: '$dnsIp · $dnsCountry',
              leaked: tunnelNotRouting || dnsLeak,
              detail: dnsBad
                  ? (dnsIp == 'Blocked'
                      ? 'DNS lookup refused'
                      : 'Tunnel not routing DNS')
                  : ipUnchanged
                      ? 'Exit IP unchanged ($dnsIp) — tunnel not routing'
                      : dnsLeak
                          ? 'DNS egress differs from tunnel IP ($tunnelIp)'
                          : 'DNS egress matches tunnel IP',
            ),
            const SizedBox(height: 10),
            LeakRow(
              label: 'WebRTC',
              value: webrtcAvailable
                  ? (webrtcIps.isNotEmpty
                      ? webrtcIps.join(', ')
                      : 'none detected')
                  : 'N/A (mobile)',
              leaked: webrtcLeak,
              detail: webrtcAvailable && webrtcLeak
                  ? 'Public WebRTC IP exposed — tunnel bypassed'
                  : webrtcAvailable
                      ? 'No WebRTC leak detected'
                      : 'Not Tested',
            ),
            const SizedBox(height: 16),
            const Divider(color: Colors.white12),
            const SizedBox(height: 12),
            const Text(
              'A "leak" means a DNS resolver or WebRTC candidate reveals an IP '
              'outside the VPN tunnel. DNS results reflect the resolver the '
              'tunnel uses; WebRTC only applies when a WebView with '
              'RTCPeerConnection is in use.',
              style: TextStyle(fontSize: 11, color: Colors.white38),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => Navigator.pop(context),
                style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: kBrandCyan)),
                child: const Text('Close'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class LeakRow extends StatelessWidget {
  final String label;
  final String value;
  final bool leaked;
  final String? detail;

  const LeakRow({
    super.key,
    required this.label,
    required this.value,
    required this.leaked,
    this.detail,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 70,
          child: Text(label,
              style: const TextStyle(fontSize: 12, color: Colors.white38)),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: leaked ? Colors.redAccent : kBrandCyan,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(value,
                        style: const TextStyle(
                            fontSize: 13,
                            color: Colors.white,
                            fontFamily: 'monospace')),
                  ),
                ],
              ),
              if (detail != null) ...[
                const SizedBox(height: 2),
                Text(detail!,
                    style:
                        const TextStyle(fontSize: 10, color: Colors.white54)),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
