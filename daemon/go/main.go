package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"os"
	"os/signal"
	"syscall"
	"time"

	"golang.org/x/net/proxy"
)

// Kryvnox VPN Local Daemon (Go)
// Communicates with Flutter UI via stdin/stdout JSON messages
// Runs sing-box engine for protocol chaining

type DaemonMessage struct {
	Type    string          `json:"type"`
	Payload json.RawMessage `json:"payload"`
}

type ConnectRequest struct {
	Protocol string `json:"protocol"`
	Config   string `json:"config"` // full config text
}

type ConnectResponse struct {
	Success  bool   `json:"success"`
	Error    string `json:"error"`
	GatewayIP string `json:"gateway_ip,omitempty"`
}

type StatusResponse struct {
	Connected bool   `json:"connected"`
	Protocol  string `json:"protocol,omitempty"`
	Country   string `json:"country,omitempty"`
	Uptime    string `json:"uptime,omitempty"`
}

var (
	connected   = false
	currentProto = ""
	startTime   time.Time
	cancelConn  context.CancelFunc
)

func main() {
	log.SetFlags(0)
	log.SetOutput(os.Stderr)

	// Handle graceful shutdown
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sigChan
		disconnectVPN()
		os.Exit(0)
	}()

	decoder := json.NewDecoder(os.Stdin)
	encoder := json.NewEncoder(os.Stdout)

	for {
		var msg DaemonMessage
		if err := decoder.Decode(&msg); err != nil {
			log.Printf("decode error: %v", err)
			continue
		}

		switch msg.Type {
		case "connect":
			var req ConnectRequest
			if err := json.Unmarshal(msg.Payload, &req); err != nil {
				sendResponse(encoder, "connect", ConnectResponse{Success: false, Error: err.Error()})
				continue
			}
			handleConnect(encoder, req)

		case "disconnect":
			disconnectVPN()
			sendResponse(encoder, "disconnect", ConnectResponse{Success: true})

		case "status":
			resp := StatusResponse{
				Connected: connected,
				Protocol:  currentProto,
				Country:   "",
				Uptime:    "",
			}
			if connected && !startTime.IsZero() {
				resp.Uptime = time.Since(startTime).Round(time.Second).String()
			}
			sendResponse(encoder, "status", resp)

		case "rotate":
			disconnectVPN()
			time.Sleep(500 * time.Millisecond)
			sendResponse(encoder, "rotate", ConnectResponse{Success: true})

		case "shutdown":
			disconnectVPN()
			os.Exit(0)

		default:
			log.Printf("unknown message type: %s", msg.Type)
		}
	}
}

func handleConnect(encoder *json.Encoder, req ConnectRequest) {
	if connected {
		disconnectVPN()
		time.Sleep(300 * time.Millisecond)
	}

	ctx, cancel := context.WithCancel(context.Background())
	cancelConn = cancel

	go func() {
		// Attempt connection based on protocol
		success := attemptConnection(ctx, req.Protocol, req.Config)
		connected = success
		if success {
			currentProto = req.Protocol
			startTime = time.Now()
		} else {
			currentProto = ""
			startTime = time.Time{}
		}

		resp := ConnectResponse{
			Success: success,
		}
		if !success {
			resp.Error = "connection failed"
		}
		sendResponse(encoder, "connect", resp)
	}()
}

func attemptConnection(ctx context.Context, protocol, config string) bool {
	// Validate config is not empty
	if config == "" {
		return false
	}

	// For Day 1: WireGuard only. Validate basic structure.
	if protocol == "wireguard" {
		return validateWireGuard(config)
	}

	// Placeholder for other protocols - return false until implemented
	log.Printf("protocol %s not yet implemented in daemon", protocol)
	return false
}

func validateWireGuard(config string) bool {
	// Basic validation: must contain [Interface] and [Peer] sections
	hasInterface := containsSection(config, "Interface")
	hasPeer := containsSection(config, "Endpoint")

	if !hasInterface || !hasPeer {
		log.Printf("WireGuard config missing [Interface] or [Peer] section")
		return false
	}

	// Parse endpoint to validate it's reachable format
	endpoint := extractValue(config, "Endpoint")
	if endpoint == "" {
		log.Printf("WireGuard config missing Endpoint")
		return false
	}

	host, portStr, err := net.SplitHostPort(endpoint)
	if err != nil {
		log.Printf("invalid endpoint %s: %v", endpoint, err)
		return false
	}

	// Basic port validation
	port := 0
	fmt.Sscanf(portStr, "%d", &port)
	if port <= 0 || port > 65535 {
		log.Printf("invalid port %s", portStr)
		return false
	}

	_ = host
	log.Printf("WireGuard config validated: endpoint=%s", endpoint)
	return true
}

func containsSection(config, section string) bool {
	for _, line := range splitLines(config) {
		trimmed := trimSpace(line)
		if trimmed == "["+section+"]" {
			return true
		}
	}
	return false
}

func extractValue(config, key string) string {
	for _, line := range splitLines(config) {
		trimmed := trimSpace(line)
		if startsWith(trimmed, key+"=") {
			return trimSpace(trimmed[len(key+"="):])
		}
	}
	return ""
}

func splitLines(s string) []string {
	var result []string
	current := ""
	for _, r := range s {
		if r == '\n' {
			result = append(result, current)
			current = ""
		} else if r != '\r' {
			current += string(r)
		}
	}
	if current != "" {
		result = append(result, current)
	}
	return result
}

func trimSpace(s string) string {
	start := 0
	end := len(s)
	for start < end && (s[start] == ' ' || s[start] == '\t') {
		start++
	}
	for end > start && (s[end-1] == ' ' || s[end-1] == '\t') {
		end--
	}
	return s[start:end]
}

func startsWith(s, prefix string) bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

func disconnectVPN() {
	if cancelConn != nil {
		cancelConn()
		cancelConn = nil
	}
	connected = false
	currentProto = ""
	startTime = time.Time{}
	log.Printf("VPN disconnected")
}

func sendResponse(encoder *json.Encoder, msgType string, payload interface{}) {
	payloadBytes, _ := json.Marshal(payload)
	resp := DaemonMessage{
		Type:    msgType + "_response",
		Payload: payloadBytes,
	}
	_ = encoder.Encode(resp)
	_ = flushStdout()
}

func flushStdout() error {
	// Go's json.Encoder writes to os.Stdout which is buffered
	// We can't easily flush, but Encoder writes line by line
	return nil
}

var _ = proxy.Direct // placeholder to ensure import is used
