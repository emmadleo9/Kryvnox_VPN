package main

import (
	"encoding/json"
	"testing"
)

const sampleWireGuardINI = `
[Interface]
PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
Address = 10.0.0.2/32, fd00::2/128
DNS = 9.9.9.9
MTU = 1420

[Peer]
PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
Endpoint = 198.51.100.10:51820
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
`

func TestBuildWireGuardSingBoxDocAndOptions(t *testing.T) {
	out, ips, err := buildSingBoxJSON("wireguard", sampleWireGuardINI, tunBuildOptions{
		BlockIPv6: true,
		DoH:       false,
		BypassApp: true,
	})
	if err != nil {
		t.Fatalf("buildSingBoxJSON returned error: %v", err)
	}
	if len(ips) != 1 || ips[0] != "198.51.100.10" {
		t.Fatalf("unexpected server IPs: %v", ips)
	}

	var doc map[string]any
	if err := json.Unmarshal(out, &doc); err != nil {
		t.Fatalf("invalid output JSON: %v", err)
	}

	endpoints, ok := doc["endpoints"].([]any)
	if !ok || len(endpoints) != 1 {
		t.Fatalf("expected 1 wireguard endpoint, got %#v", doc["endpoints"])
	}
	ep := endpoints[0].(map[string]any)
	if ep["type"] != "wireguard" {
		t.Fatalf("expected endpoint type wireguard, got %v", ep["type"])
	}

	inbounds := doc["inbounds"].([]any)
	tun := inbounds[0].(map[string]any)
	if tun["interface_name"] != defaultTunAlias || tun["stack"] != "gvisor" {
		t.Fatalf("unexpected tun inbound: %#v", tun)
	}
	addrs := tun["address"].([]any)
	if len(addrs) != 1 || addrs[0] != "172.19.0.1/30" {
		t.Fatalf("expected IPv4-only TUN address when BlockIPv6=true, got %#v", addrs)
	}

	dnsMap := doc["dns"].(map[string]any)
	servers := dnsMap["servers"].([]any)
	if servers[0].(map[string]any)["type"] != "udp" {
		t.Fatalf("expected plain UDP DNS when DoH=false, got %#v", servers)
	}

	route := doc["route"].(map[string]any)
	rules := route["rules"].([]any)
	var sawBypass, sawRejectV6 bool
	for _, raw := range rules {
		r := raw.(map[string]any)
		if _, ok := r["process_name"]; ok {
			sawBypass = true
		}
		if r["ip_version"] == float64(6) && r["action"] == "reject" {
			sawRejectV6 = true
		}
	}
	if !sawBypass {
		t.Fatal("expected process_name bypass rule when BypassApp=true")
	}
	if !sawRejectV6 {
		t.Fatal("expected IPv6 reject rule when BlockIPv6=true")
	}
}

func TestNormalizeEndpointsMovesWireGuardAndOpenVPN(t *testing.T) {
	doc := map[string]any{
		"outbounds": []any{
			map[string]any{"type": "wireguard", "tag": "wg"},
			map[string]any{"type": "openvpn-client", "tag": "ovpn"},
			map[string]any{"type": "direct", "tag": "direct"},
		},
	}

	normalizeEndpoints(doc)

	endpoints, ok := doc["endpoints"].([]any)
	if !ok || len(endpoints) != 2 {
		t.Fatalf("expected 2 endpoints, got %#v", doc["endpoints"])
	}
	outbounds, ok := doc["outbounds"].([]any)
	if !ok || len(outbounds) != 1 {
		t.Fatalf("expected 1 remaining outbound, got %#v", doc["outbounds"])
	}
	if outbounds[0].(map[string]any)["tag"] != "direct" {
		t.Fatalf("expected direct outbound to remain, got %#v", outbounds[0])
	}
}

func TestBuildWireGuardErrors(t *testing.T) {
	if _, _, err := buildSingBoxJSON("wireguard", "[Interface]\nPrivateKey=x\n", tunBuildOptions{}); err == nil {
		t.Fatal("expected error for incomplete WireGuard config")
	}
	if _, _, err := buildSingBoxJSON("trojan", "trojan://example", tunBuildOptions{}); err == nil {
		t.Fatal("expected error for unsupported raw protocol")
	}
}

func TestSplitCSV(t *testing.T) {
	if got := splitCSV("  "); got != nil {
		t.Fatalf("expected nil for empty input, got %#v", got)
	}
	got := splitCSV(" 10.0.0.2/32 , , fd00::2/128 ")
	if len(got) != 2 || got[0] != "10.0.0.2/32" || got[1] != "fd00::2/128" {
		t.Fatalf("unexpected splitCSV result: %#v", got)
	}
}
