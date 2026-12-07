package main

import (
	"encoding/json"
	"fmt"
	"net"
	"strconv"
	"strings"
)

const defaultTunAlias = "kryvnox"

type tunBuildOptions struct {
	BlockIPv6 bool
	DoH       bool
	BypassApp bool
}

// buildSingBoxJSON converts a "singbox" JSON payload or a raw "wireguard" INI
// profile into a normalized sing-box v1.14.7 JSON config, migrating endpoint
// types ("wireguard", "openvpn-client") from outbounds into endpoints and
// extracting server IPs for the WFP kill switch allowlist.
func buildSingBoxJSON(protocol, rawConfig string, opts tunBuildOptions) ([]byte, []string, error) {
	var doc map[string]any

	switch strings.ToLower(strings.TrimSpace(protocol)) {
	case "singbox":
		if err := json.Unmarshal([]byte(rawConfig), &doc); err != nil {
			return nil, nil, fmt.Errorf("invalid sing-box JSON: %w", err)
		}
	case "wireguard":
		var err error
		doc, err = buildWireGuardSingBoxDoc(rawConfig, opts)
		if err != nil {
			return nil, nil, err
		}
	default:
		return nil, nil, fmt.Errorf("protocol %q must be translated to sing-box JSON before connecting", protocol)
	}

	// Ensure TUN inbound uses the Windows-friendly gvisor/system stack & known alias.
	normalizeTunInbound(doc, opts.BlockIPv6)

	// Move endpoint types ("wireguard", "openvpn-client") from outbounds to endpoints
	// as required by sing-box v1.13+/v1.14.7.
	normalizeEndpoints(doc)

	// Apply IPv6 block and optional bypass rule for the Kryvnox UI process (pool fetches).
	applyRouteRules(doc, opts)

	// Optionally adjust DNS if DoH is disabled.
	if !opts.DoH {
		applyPlainDNS(doc)
	}

	serverIPs := extractAndResolveServerIPs(doc)

	out, err := json.Marshal(doc)
	if err != nil {
		return nil, nil, fmt.Errorf("marshal sing-box config: %w", err)
	}
	return out, serverIPs, nil
}

func buildWireGuardSingBoxDoc(rawINI string, opts tunBuildOptions) (map[string]any, error) {
	sections := map[string]map[string]string{}
	current := ""
	peerIdx := 0

	for _, rawLine := range strings.Split(rawINI, "\n") {
		line := strings.TrimSpace(rawLine)
		if idx := strings.IndexAny(line, "#;"); idx >= 0 {
			line = strings.TrimSpace(line[:idx])
		}
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			name := strings.ToLower(strings.TrimSpace(line[1 : len(line)-1]))
			if name == "peer" {
				peerIdx++
				current = fmt.Sprintf("peer-%d", peerIdx)
			} else {
				current = name
			}
			if _, ok := sections[current]; !ok {
				sections[current] = map[string]string{}
			}
			continue
		}
		eq := strings.IndexByte(line, '=')
		if eq <= 0 || current == "" {
			continue
		}
		k := strings.ToLower(strings.TrimSpace(line[:eq]))
		v := strings.TrimSpace(line[eq+1:])
		sections[current][k] = v
	}

	iface := sections["interface"]
	peer := sections["peer-1"]
	if iface == nil || peer == nil {
		return nil, fmt.Errorf("WireGuard config requires [Interface] and [Peer]")
	}

	privKey := iface["privatekey"]
	addresses := splitCSV(iface["address"])
	pubKey := peer["publickey"]
	endpoint := peer["endpoint"]
	allowedIPs := splitCSV(peer["allowedips"])
	if len(allowedIPs) == 0 {
		allowedIPs = []string{"0.0.0.0/0", "::/0"}
	}
	if privKey == "" || len(addresses) == 0 || pubKey == "" || endpoint == "" {
		return nil, fmt.Errorf("WireGuard config missing PrivateKey, Address, PublicKey, or Endpoint")
	}

	host, portStr, err := net.SplitHostPort(endpoint)
	if err != nil {
		return nil, fmt.Errorf("invalid WireGuard endpoint %q: %w", endpoint, err)
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 1 || port > 65535 {
		return nil, fmt.Errorf("invalid WireGuard port %q", portStr)
	}

	mtu := 1280
	if rawMTU, ok := iface["mtu"]; ok {
		if parsed, err := strconv.Atoi(rawMTU); err == nil && parsed >= 576 && parsed <= 9000 {
			mtu = parsed
		}
	}

	peerMap := map[string]any{
		"address":     host,
		"port":        port,
		"public_key":  pubKey,
		"allowed_ips": allowedIPs,
	}
	if psk := peer["presharedkey"]; psk != "" {
		peerMap["pre_shared_key"] = psk
	}
	if ka, err := strconv.Atoi(peer["persistentkeepalive"]); err == nil && ka > 0 {
		peerMap["persistent_keepalive_interval"] = ka
	}

	dnsServers := []map[string]any{
		{
			"type":   "https",
			"tag":    "secure-dns",
			"server": "1.1.1.1",
		},
	}
	if !opts.DoH {
		dnsList := splitCSV(iface["dns"])
		dnsIP := "1.1.1.1"
		if len(dnsList) > 0 {
			dnsIP = dnsList[0]
		}
		dnsServers = []map[string]any{
			{
				"type":   "udp",
				"tag":    "secure-dns",
				"server": dnsIP,
			},
		}
	}

	return map[string]any{
		"log": map[string]any{"level": "warn"},
		"dns": map[string]any{
			"servers":  dnsServers,
			"final":    "secure-dns",
			"strategy": "prefer_ipv4",
		},
		"inbounds": []any{
			map[string]any{
				"type":           "tun",
				"tag":            "kryvnox-tun",
				"interface_name": defaultTunAlias,
				"address":        []string{"172.19.0.1/30", "fdfe:dcba:9876::1/126"},
				"mtu":            mtu,
				"auto_route":     true,
				"strict_route":   true,
				"stack":          "gvisor",
			},
		},
		"endpoints": []any{
			map[string]any{
				"type":        "wireguard",
				"tag":         "wg-out",
				"address":     addresses,
				"private_key": privKey,
				"mtu":         mtu,
				"peers":       []any{peerMap},
			},
		},
		"outbounds": []any{
			map[string]any{"type": "direct", "tag": "direct"},
		},
		"route": map[string]any{
			"auto_detect_interface": true,
			"final":                 "wg-out",
		},
	}, nil
}

func normalizeTunInbound(doc map[string]any, blockIPv6 bool) {
	inbounds, ok := doc["inbounds"].([]any)
	if !ok {
		return
	}
	for _, raw := range inbounds {
		m, ok := raw.(map[string]any)
		if !ok {
			continue
		}
		if m["type"] == "tun" {
			m["interface_name"] = defaultTunAlias
			// gvisor stack avoids Windows raw-socket/system-stack edge cases with Wintun.
			m["stack"] = "gvisor"
			m["auto_route"] = true
			m["strict_route"] = true
			if blockIPv6 {
				m["address"] = []string{"172.19.0.1/30"}
			}
		}
	}
}

func normalizeEndpoints(doc map[string]any) {
	rawOutbounds, ok := doc["outbounds"].([]any)
	if !ok {
		return
	}
	var endpoints []any
	if existing, ok := doc["endpoints"].([]any); ok {
		endpoints = existing
	}

	remaining := make([]any, 0, len(rawOutbounds))
	for _, item := range rawOutbounds {
		m, ok := item.(map[string]any)
		if !ok {
			remaining = append(remaining, item)
			continue
		}
		t, _ := m["type"].(string)
		if t == "wireguard" || t == "openvpn-client" {
			endpoints = append(endpoints, m)
		} else {
			remaining = append(remaining, item)
		}
	}
	if len(endpoints) > 0 {
		doc["endpoints"] = endpoints
	}
	doc["outbounds"] = remaining
}

func applyRouteRules(doc map[string]any, opts tunBuildOptions) {
	route, ok := doc["route"].(map[string]any)
	if !ok {
		route = map[string]any{"auto_detect_interface": true}
		doc["route"] = route
	}
	route["auto_detect_interface"] = true

	var rules []any
	if existing, ok := route["rules"].([]any); ok {
		rules = existing
	}

	// Standard sing-box DNS hijack rule so TUN DNS queries route through the DNS module.
	prefixRules := []any{
		map[string]any{"action": "sniff"},
		map[string]any{"protocol": "dns", "action": "hijack-dns"},
	}

	if opts.BypassApp {
		prefixRules = append(prefixRules, map[string]any{
			"process_name": []string{"kryvnox_vpn.exe"},
			"outbound":     "direct",
		})
	}

	if opts.BlockIPv6 {
		prefixRules = append(prefixRules, map[string]any{
			"ip_version": 6,
			"action":     "reject",
		})
	}

	route["rules"] = append(prefixRules, rules...)
}

func applyPlainDNS(doc map[string]any) {
	dnsMap, ok := doc["dns"].(map[string]any)
	if !ok {
		return
	}
	dnsMap["servers"] = []any{
		map[string]any{
			"type":   "udp",
			"tag":    "secure-dns",
			"server": "1.1.1.1",
		},
	}
	dnsMap["final"] = "secure-dns"
}

func extractAndResolveServerIPs(doc map[string]any) []string {
	hosts := map[string]struct{}{}
	collectHosts := func(items []any) {
		for _, item := range items {
			m, ok := item.(map[string]any)
			if !ok {
				continue
			}
			if srv, ok := m["server"].(string); ok && srv != "" {
				hosts[srv] = struct{}{}
			}
			if peers, ok := m["peers"].([]any); ok {
				for _, p := range peers {
					if pm, ok := p.(map[string]any); ok {
						if addr, ok := pm["address"].(string); ok && addr != "" {
							hosts[addr] = struct{}{}
						}
					}
				}
			}
		}
	}
	if outbounds, ok := doc["outbounds"].([]any); ok {
		collectHosts(outbounds)
	}
	if endpoints, ok := doc["endpoints"].([]any); ok {
		collectHosts(endpoints)
	}

	seen := map[string]struct{}{}
	var ips []string
	for host := range hosts {
		if ip := net.ParseIP(host); ip != nil {
			s := ip.String()
			if _, ok := seen[s]; !ok {
				seen[s] = struct{}{}
				ips = append(ips, s)
			}
			continue
		}
		resolved, err := net.LookupIP(host)
		if err == nil {
			for _, ip := range resolved {
				s := ip.String()
				if _, ok := seen[s]; !ok {
					seen[s] = struct{}{}
					ips = append(ips, s)
				}
			}
		}
	}
	return ips
}

func splitCSV(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		trimmed := strings.TrimSpace(p)
		if trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}
