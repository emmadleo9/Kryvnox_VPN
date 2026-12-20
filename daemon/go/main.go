package main

import (
	"bufio"
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/signal"
	"strings"
	"sync"
	"syscall"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	singjson "github.com/sagernet/sing/common/json"
)

// buildTagAndroid is true when compiled for Android (no Windows elevation check).
const buildTagAndroid = false

type DaemonMessage struct {
	Type    string          `json:"type"`
	Payload json.RawMessage `json:"payload"`
}

// Service-mode globals so serveStdio can use the same IPC path whether
// launched as a console process or from the Windows service host.
var (
	connectBack *string
	token       *string
	listenAddr  *string
	tokenFile   *string
	genToken    *bool
)

type ConnectRequest struct {
	Protocol   string `json:"protocol"`
	Config     string `json:"config"`
	KillSwitch *bool  `json:"killSwitch,omitempty"`
	IPv6Block  *bool  `json:"ipv6Block,omitempty"`
	DoH        *bool  `json:"doh,omitempty"`
	Bypass     bool   `json:"bypass,omitempty"`
}

type RotateRequest struct {
	Config string `json:"config"`
}

type KillSwitchRequest struct {
	Enabled   bool `json:"enabled"`
	IPv6Block bool `json:"ipv6Block"`
}

type BypassRequest struct {
	Bypass bool `json:"bypass"`
}

type ConnectResponse struct {
	Success  bool   `json:"success"`
	Protocol string `json:"protocol,omitempty"`
	Error    string `json:"error,omitempty"`
}

type StatusResponse struct {
	Connected bool   `json:"connected"`
	Running   bool   `json:"running"`
	Protocol  string `json:"protocol,omitempty"`
	Status    string `json:"status,omitempty"`
	Uptime    string `json:"uptime,omitempty"`
}

type TrafficStatsResponse struct {
	Success bool   `json:"success"`
	RxBytes uint64 `json:"rxBytes"`
	TxBytes uint64 `json:"txBytes"`
	Error   string `json:"error,omitempty"`
}

type engineState struct {
	mu           sync.Mutex
	instance     *box.Box
	connected    bool
	currentProto string
	lastRawCfg   string
	startTime    time.Time
	killSwitch   bool
	ipv6Block    bool
	doh          bool
	bypassApp    bool
	serverIPs    []string
}

var state = &engineState{
	killSwitch: true,
	ipv6Block:  true,
	doh:        true,
}

var writeMu sync.Mutex

func main() {
	log.SetFlags(0)
	log.SetOutput(os.Stderr)

	connectBack = flag.String("connect-back", "", "loopback host:port for authenticated elevated IPC")
	token = flag.String("token", "", "legacy: session authentication token for --connect-back (prefer --token-file)")
	listenAddr = flag.String("listen", "127.0.0.1:47832", "service-mode IPC listen address")
	tokenFile = flag.String("token-file", "", "IPC token file (service mode default %ProgramData%\\Kryvnox\\ipc-token; deleted after read in --connect-back mode)")
	genToken = flag.Bool("gen-token", false, "generate the IPC token file if missing and exit")
	installSvc := flag.Bool("install-service", false, "register kryvnox as a Windows service (auto-start at boot)")
	removeSvc := flag.Bool("remove-service", false, "unregister the kryvnox Windows service")
	svcRun := flag.Bool("service", false, "internal: run as a Windows service")
	flag.Parse()

	if *genToken {
		if _, err := ensureTokenFile(); err != nil {
			log.Fatalf("gen-token: %v", err)
		}
		return
	}

	if isWindows() {
		if *installSvc {
			if err := installWindowsService(); err != nil {
				log.Fatalf("install service: %v", err)
			}
			return
		}
		if *removeSvc {
			if err := removeWindowsService(); err != nil {
				log.Fatalf("remove service: %v", err)
			}
			return
		}
		if *svcRun {
			runWindowsService()
			return
		}
	}

	serveStdio()
}

// serveStdio is the classic stdio JSON loop: stdin commands in, stdout
// responses out, optionally wired to an authenticated elevated IPC socket.
func serveStdio() {
	var reader io.Reader = os.Stdin
	var writer io.Writer = os.Stdout

	if connectBack != nil && *connectBack != "" {
		conn, err := net.DialTimeout("tcp", *connectBack, 10*time.Second)
		if err != nil {
			log.Fatalf("connect-back failed: %v", err)
		}
		defer conn.Close()
		reader = conn
		writer = conn

		// Authenticate immediately using the per-session random secret token.
		// Prefer --token-file so the secret never appears in process command lines.
		authToken, err := resolveConnectBackToken(tokenFile, token)
		if err != nil {
			log.Fatalf("connect-back token: %v", err)
		}
		authBytes, _ := json.Marshal(map[string]any{
			"type": "auth",
			"payload": map[string]any{
				"token":    authToken,
				"elevated": isElevated(),
			},
		})
		_, _ = fmt.Fprintln(writer, string(authBytes))
	}

	serveJSON(reader, writer, true)
}

// resolveConnectBackToken loads the one-shot IPC auth token from filePath (and
// immediately removes the file) when provided, falling back to legacyToken.
func resolveConnectBackToken(filePath, legacyToken *string) (string, error) {
	if filePath != nil && strings.TrimSpace(*filePath) != "" {
		path := strings.TrimSpace(*filePath)
		raw, err := os.ReadFile(path)
		_ = os.Remove(path)
		if err != nil {
			return "", fmt.Errorf("read token file: %w", err)
		}
		tok := strings.TrimSpace(string(raw))
		if tok == "" {
			return "", fmt.Errorf("token file is empty")
		}
		return tok, nil
	}
	if legacyToken != nil && strings.TrimSpace(*legacyToken) != "" {
		return strings.TrimSpace(*legacyToken), nil
	}
	return "", fmt.Errorf("no authentication token supplied")
}

// serveJSON processes one JSON command per line from reader and writes one
// JSON response per command to writer. Used by both console and service mode.
// When exitOnShutdown is false (service mode), a "shutdown" command only
// tears the tunnel down and ends this connection — the service keeps running.
func serveJSON(reader io.Reader, writer io.Writer, exitOnShutdown bool) {
	if exitOnShutdown {
		sigChan := make(chan os.Signal, 1)
		signal.Notify(sigChan, syscall.SIGINT, syscall.SIGTERM)
		go func() {
			<-sigChan
			stopTunnel()
			os.Exit(0)
		}()
	}

	encoder := json.NewEncoder(writer)
	scanner := bufio.NewScanner(reader)
	// Support large sing-box / OpenVPN configs (up to 4 MB per JSON line).
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)

	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var msg DaemonMessage
		if err := json.Unmarshal([]byte(line), &msg); err != nil {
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
			stopTunnel()
			sendResponse(encoder, "disconnect", ConnectResponse{Success: true})

		case "rotate":
			var req RotateRequest
			_ = json.Unmarshal(msg.Payload, &req)
			handleRotate(encoder, req)

		case "status", "singbox_status":
			resp := currentStatus()
			respType := "status"
			if msg.Type == "singbox_status" {
				respType = "singbox_status"
			}
			sendResponse(encoder, respType, resp)

		case "traffic_stats":
			rx, tx, err := getTunStats(defaultTunAlias)
			if err != nil {
				sendResponse(encoder, "traffic_stats", TrafficStatsResponse{
					Success: false,
					Error:   err.Error(),
				})
			} else {
				sendResponse(encoder, "traffic_stats", TrafficStatsResponse{
					Success: true,
					RxBytes: rx,
					TxBytes: tx,
				})
			}

		case "set_kill_switch":
			var req KillSwitchRequest
			if err := json.Unmarshal(msg.Payload, &req); err == nil {
				applyKillSwitchLive(req.Enabled, req.IPv6Block)
			}
			sendResponse(encoder, "set_kill_switch", ConnectResponse{Success: true})

		case "set_network_bypass":
			var req BypassRequest
			if err := json.Unmarshal(msg.Payload, &req); err == nil {
				handleBypassChange(req.Bypass)
			}
			sendResponse(encoder, "set_network_bypass", ConnectResponse{Success: true})

		case "shutdown":
			stopTunnel()
			sendResponse(encoder, "shutdown", ConnectResponse{Success: true})
			if exitOnShutdown {
				os.Exit(0)
			}
			return

		default:
			log.Printf("unknown message type: %s", msg.Type)
		}
	}

	// Clean up tunnel and WFP filters if IPC stream closes unexpectedly.
	stopTunnel()
}

type preparedSingBox struct {
	instance  *box.Box
	serverIPs []string
}

func prepareSingBoxInstance(protocol, rawConfig string, opts tunBuildOptions) (*preparedSingBox, error) {
	configBytes, serverIPs, err := buildSingBoxJSON(protocol, rawConfig, opts)
	if err != nil {
		return nil, err
	}

	ctx := include.Context(context.Background())
	parsedOpts, err := singjson.UnmarshalExtendedContext[option.Options](ctx, configBytes)
	if err != nil {
		return nil, fmt.Errorf("parse sing-box options: %w", err)
	}

	instance, err := box.New(box.Options{
		Context: ctx,
		Options: parsedOpts,
	})
	if err != nil {
		return nil, fmt.Errorf("create sing-box engine: %w", err)
	}

	return &preparedSingBox{instance: instance, serverIPs: serverIPs}, nil
}

func activateSingBoxInstance(protocol, rawConfig string, prepared *preparedSingBox) error {
	if err := prepared.instance.Start(); err != nil {
		_ = prepared.instance.Close()
		return fmt.Errorf("start sing-box engine: %w", err)
	}

	state.mu.Lock()
	state.instance = prepared.instance
	state.connected = true
	state.currentProto = protocol
	state.lastRawCfg = rawConfig
	state.startTime = time.Now()
	state.serverIPs = prepared.serverIPs
	ks := state.killSwitch
	v6 := state.ipv6Block
	state.mu.Unlock()

	if ks {
		if err := enableKillSwitch(defaultTunAlias, strings.Join(prepared.serverIPs, ","), v6); err != nil {
			log.Printf("kill switch warning: %v", err)
		}
	}
	return nil
}

func startSingBoxInstance(protocol, rawConfig string, opts tunBuildOptions) error {
	prepared, err := prepareSingBoxInstance(protocol, rawConfig, opts)
	if err != nil {
		return err
	}
	return activateSingBoxInstance(protocol, rawConfig, prepared)
}

func stopTunnel() {
	state.mu.Lock()
	inst := state.instance
	state.instance = nil
	state.connected = false
	state.currentProto = ""
	state.startTime = time.Time{}
	state.serverIPs = nil
	state.mu.Unlock()

	if err := disableKillSwitch(); err != nil {
		log.Printf("kill switch disable warning: %v", err)
	}
	if inst != nil {
		_ = inst.Close()
	}
}

func handleConnect(encoder *json.Encoder, req ConnectRequest) {
	stopTunnel()

	ks := true
	if req.KillSwitch != nil {
		ks = *req.KillSwitch
	}
	v6 := true
	if req.IPv6Block != nil {
		v6 = *req.IPv6Block
	}
	doh := true
	if req.DoH != nil {
		doh = *req.DoH
	}

	state.mu.Lock()
	state.killSwitch = ks
	state.ipv6Block = v6
	state.doh = doh
	state.bypassApp = req.Bypass
	state.mu.Unlock()

	if !buildTagAndroid && !isElevated() {
		sendResponse(encoder, "connect", ConnectResponse{
			Success: false,
			Error:   "Administrator privileges are required to create the Windows TUN adapter.",
		})
		return
	}

	opts := tunBuildOptions{
		BlockIPv6: v6,
		DoH:       doh,
		BypassApp: req.Bypass,
	}
	if err := startSingBoxInstance(req.Protocol, req.Config, opts); err != nil {
		stopTunnel()
		sendResponse(encoder, "connect", ConnectResponse{
			Success: false,
			Error:   err.Error(),
		})
		return
	}

	sendResponse(encoder, "connect", ConnectResponse{
		Success:  true,
		Protocol: req.Protocol,
	})
}

func handleRotate(encoder *json.Encoder, req RotateRequest) {
	if strings.TrimSpace(req.Config) == "" {
		stopTunnel()
		sendResponse(encoder, "rotate", ConnectResponse{Success: true})
		return
	}

	state.mu.Lock()
	opts := tunBuildOptions{
		BlockIPv6: state.ipv6Block,
		DoH:       state.doh,
		BypassApp: state.bypassApp,
	}
	ks := state.killSwitch
	v6 := state.ipv6Block
	state.mu.Unlock()

	// Validate, parse, and resolve the replacement config before tearing down
	// the running tunnel or altering the kill switch. Invalid configs leave
	// the existing tunnel untouched with zero leak window.
	prepared, err := prepareSingBoxInstance("singbox", req.Config, opts)
	if err != nil {
		sendResponse(encoder, "rotate", ConnectResponse{
			Success: false,
			Error:   err.Error(),
		})
		return
	}

	state.mu.Lock()
	oldInst := state.instance
	state.instance = nil
	state.connected = false
	state.currentProto = ""
	state.startTime = time.Time{}
	state.serverIPs = nil
	state.mu.Unlock()

	// Keep the kill switch enabled across the Wintun adapter swap; update
	// the allowlist to the new server IPs instead of disabling WFP.
	if ks {
		if err := enableKillSwitch(defaultTunAlias, strings.Join(prepared.serverIPs, ","), v6); err != nil {
			log.Printf("kill switch update during rotate warning: %v", err)
		}
	}
	if oldInst != nil {
		_ = oldInst.Close()
		time.Sleep(150 * time.Millisecond)
	}

	if err := activateSingBoxInstance("singbox", req.Config, prepared); err != nil {
		if ks {
			_ = enableKillSwitch(defaultTunAlias, "", v6)
		}
		sendResponse(encoder, "rotate", ConnectResponse{
			Success: false,
			Error:   err.Error(),
		})
		return
	}

	sendResponse(encoder, "rotate", ConnectResponse{
		Success:  true,
		Protocol: "singbox",
	})
}

func applyKillSwitchLive(enabled, blockIPv6 bool) {
	state.mu.Lock()
	state.killSwitch = enabled
	state.ipv6Block = blockIPv6
	connected := state.connected
	ips := append([]string(nil), state.serverIPs...)
	state.mu.Unlock()

	if !connected {
		return
	}
	if enabled {
		if err := enableKillSwitch(defaultTunAlias, strings.Join(ips, ","), blockIPv6); err != nil {
			log.Printf("enable kill switch live error: %v", err)
		}
	} else {
		_ = disableKillSwitch()
	}
}

func handleBypassChange(bypass bool) {
	state.mu.Lock()
	changed := state.bypassApp != bypass
	state.bypassApp = bypass
	connected := state.connected
	proto := state.currentProto
	rawCfg := state.lastRawCfg
	opts := tunBuildOptions{
		BlockIPv6: state.ipv6Block,
		DoH:       state.doh,
		BypassApp: bypass,
	}
	ks := state.killSwitch
	v6 := state.ipv6Block
	state.mu.Unlock()

	if !changed || !connected || rawCfg == "" {
		return
	}

	prepared, err := prepareSingBoxInstance(proto, rawCfg, opts)
	if err != nil {
		log.Printf("bypass reload prepare failed: %v", err)
		return
	}

	state.mu.Lock()
	inst := state.instance
	state.instance = nil
	state.connected = false
	state.currentProto = ""
	state.startTime = time.Time{}
	state.serverIPs = nil
	state.mu.Unlock()

	if inst != nil {
		_ = inst.Close()
		time.Sleep(100 * time.Millisecond)
	}
	if err := activateSingBoxInstance(proto, rawCfg, prepared); err != nil {
		log.Printf("bypass reload failed: %v", err)
		if ks {
			_ = enableKillSwitch(defaultTunAlias, "", v6)
		}
	}
}

func currentStatus() StatusResponse {
	state.mu.Lock()
	defer state.mu.Unlock()
	running := state.connected && state.instance != nil
	statusStr := "STOPPED"
	if running {
		statusStr = "RUNNING"
	}
	uptime := ""
	if running && !state.startTime.IsZero() {
		uptime = time.Since(state.startTime).Round(time.Second).String()
	}
	return StatusResponse{
		Connected: running,
		Running:   running,
		Protocol:  state.currentProto,
		Status:    statusStr,
		Uptime:    uptime,
	}
}

func sendResponse(encoder *json.Encoder, msgType string, payload any) {
	payloadBytes, _ := json.Marshal(payload)
	resp := DaemonMessage{
		Type:    msgType + "_response",
		Payload: payloadBytes,
	}
	writeMu.Lock()
	defer writeMu.Unlock()
	_ = encoder.Encode(resp)
}
