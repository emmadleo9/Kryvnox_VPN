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
)

type DaemonMessage struct {
	Type    string          `json:"type"`
	Payload json.RawMessage `json:"payload"`
}

type ConnectRequest struct {
	Protocol string `json:"protocol"`
	Config   string `json:"config"`
}

type ConnectResponse struct {
	Success    bool   `json:"success"`
	Error      string `json:"error,omitempty"`
	GatewayIP  string `json:"gateway_ip,omitempty"`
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
		success := attemptConnection(ctx, req.Protocol, req.Config)
		connected = success
		if success {
			currentProto = req.Protocol
			startTime = time.Now()
		} else {
			currentProto = ""
			startTime = time.Time{}
		}

		resp := ConnectResponse{Success: success}
		if !success {
			resp.Error = "connection failed"
		}
		sendResponse(encoder, "connect", resp)
	}()
}

func attemptConnection(ctx context.Context, protocol, config string) bool {
	if config == "" {
		return false
	}

	if protocol == "wireguard" {
		return validateWireGuard(config)
	}

	log.Printf("protocol %s not yet implemented in daemon", protocol)
	return false
}

func validateWireGuard(config string) bool {
	hasInterface := containsSection(config, "Interface")
	hasPeer := containsSection(config, "Peer")

	if !hasInterface || !hasPeer {
		log.Printf("WireGuard config missing [Interface] or [Peer] section")
		return false
	}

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
}
