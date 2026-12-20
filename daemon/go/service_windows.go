//go:build windows

package main

import (
	"bufio"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows/svc"
)

// ---- Windows service lifecycle (auto-start at boot) -------------------
//
// kryvnox-daemon.exe --install-service
// kryvnox-daemon.exe --remove-service
// kryvnox-daemon.exe --service            (started by SCM)
//
// In service mode the daemon runs as SYSTEM and listens on a loopback
// TCP socket (default 127.0.0.1:47832). The unprivileged UI authenticates
// with a per-install token stored in %ProgramData%\Kryvnox\ipc-token
// (created by the installer, or on first service start). No UAC is needed
// for day-to-day connect/disconnect.

const serviceName = "KryvnoxDaemon"

func isWindows() bool { return true }

type daemonService struct {
	listener net.Listener
}

func (s *daemonService) Execute(_ []string, r <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	const cmdsAccepted = svc.AcceptStop | svc.AcceptShutdown
	changes <- svc.Status{State: svc.StartPending}

	logPath := serviceLogPath()
	if err := os.MkdirAll(filepath.Dir(logPath), 0o755); err == nil {
		if f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600); err == nil {
			defer f.Close()
			log.SetOutput(f)
		}
	}

	tokenStr, err := loadOrCreateToken()
	if err != nil {
		log.Printf("service: token: %v", err)
		changes <- svc.Status{State: svc.StopPending}
		return true, 1
	}

	ln, err := net.Listen("tcp", *listenAddr)
	if err != nil {
		log.Printf("service: listen %s: %v", *listenAddr, err)
		changes <- svc.Status{State: svc.StopPending}
		return true, 1
	}
	s.listener = ln
	go serveServiceListener(ln, tokenStr)
	log.Printf("service: listening on %s", *listenAddr)

	changes <- svc.Status{State: svc.Running, Accepts: cmdsAccepted}
	for {
		c := <-r
		switch c.Cmd {
		case svc.Interrogate:
			changes <- c.CurrentStatus
		case svc.Stop, svc.Shutdown:
			changes <- svc.Status{State: svc.StopPending}
			stopTunnel()
			_ = ln.Close()
			return false, 0
		}
	}
}

func runWindowsService() {
	if err := svc.Run(serviceName, &daemonService{}); err != nil {
		log.Printf("service: %v", err)
	}
}

func serveServiceListener(ln net.Listener, tokenStr string) {
	for {
		conn, err := ln.Accept()
		if err != nil {
			return // listener closed (stop)
		}
		go serveServiceConn(conn, tokenStr)
	}
}

func serveServiceConn(conn net.Conn, tokenStr string) {
	defer conn.Close()
	// Authenticate: first line must be {"type":"auth","payload":{"token":...}}.
	_ = conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	br := bufio.NewReader(conn)
	line, err := br.ReadString('\n')
	if err != nil {
		return
	}
	var msg DaemonMessage
	if json.Unmarshal([]byte(strings.TrimSpace(line)), &msg) != nil || msg.Type != "auth" {
		return
	}
	var payload struct {
		Token string `json:"token"`
	}
	_ = json.Unmarshal(msg.Payload, &payload)
	if subtle.ConstantTimeCompare([]byte(payload.Token), []byte(tokenStr)) != 1 {
		return
	}
	_ = conn.SetReadDeadline(time.Time{})
	ack, _ := json.Marshal(DaemonMessage{
		Type:    "auth_ok",
		Payload: json.RawMessage(`{"success":true}`),
	})
	_, _ = fmt.Fprintln(conn, string(ack))
	serveJSON(br, conn, false)
}

func ipcTokenPath() string {
	if tokenFile != nil && *tokenFile != "" {
		return *tokenFile
	}
	base := os.Getenv("ProgramData")
	if base == "" {
		base = `C:\ProgramData`
	}
	return filepath.Join(base, "Kryvnox", "ipc-token")
}

func loadOrCreateToken() (string, error) {
	return ensureTokenFile()
}

func ensureTokenFile() (string, error) {
	path := ipcTokenPath()
	if b, err := os.ReadFile(path); err == nil {
		if t := strings.TrimSpace(string(b)); t != "" {
			return t, nil
		}
	}
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return "", err
	}
	tok := hex.EncodeToString(raw)
	if err := os.WriteFile(path, []byte(tok), 0o600); err != nil {
		return "", err
	}
	// Go's 0o600 mode does not restrict NTFS ACLs on Windows. Limit access to
	// SYSTEM (full), Administrators (full), and Interactive Users (read-only)
	// so the unprivileged desktop UI can authenticate without granting write
	// or non-interactive/guest access to the token.
	_ = restrictTokenACL(path)
	return tok, nil
}

func restrictTokenACL(path string) error {
	cmd := exec.Command(
		"icacls",
		path,
		"/inheritance:r",
		"/grant:r",
		"*S-1-5-18:(F)",
		"*S-1-5-32-544:(F)",
		"*S-1-5-4:(R)",
	)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	return cmd.Run()
}

func serviceLogPath() string {
	base := os.Getenv("ProgramData")
	if base == "" {
		base = `C:\ProgramData`
	}
	return filepath.Join(base, "Kryvnox", "daemon-service.log")
}

// installWindowsService registers an auto-start service pointing at this
// executable in --service mode. Requires elevation.
func installWindowsService() error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	args := fmt.Sprintf(`create "%s" binPath= "\"%s\" --service" start= auto DisplayName= "Kryvnox VPN Daemon"`,
		serviceName, exe)
	if out, err := sc(args); err != nil {
		return fmt.Errorf("sc.exe create: %v (%s)", err, strings.TrimSpace(out))
	}
	if out, err := sc(fmt.Sprintf(`description "%s" "Kryvnox VPN background daemon (auto-start)"`, serviceName)); err != nil {
		return fmt.Errorf("sc.exe description: %v (%s)", err, strings.TrimSpace(out))
	}
	// Let interactive users start/stop/query the service without UAC.
	_ = grantServiceControl(serviceName)
	return nil
}

// grantServiceControl allows Authenticated Users to query/start/stop the
// service (default DACL denies start/stop to non-admins).
func grantServiceControl(name string) error {
	const sddl = `D:(A;;CCLCSWRPWPDTLOCRRC;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWRPWPDTLOCRRC;;;AU)`
	_, err := sc(fmt.Sprintf(`sdset "%s" %s`, name, sddl))
	return err
}

// removeWindowsService unregisters the service. Requires elevation.
func removeWindowsService() error {
	if out, err := sc(fmt.Sprintf(`stop "%s"`, serviceName)); err != nil {
		// Stop is best-effort: a stopped service still deletes fine.
		_ = out
	}
	if out, err := sc(fmt.Sprintf(`delete "%s"`, serviceName)); err != nil {
		return fmt.Errorf("sc.exe delete: %v (%s)", err, strings.TrimSpace(out))
	}
	return nil
}

func sc(args string) (string, error) {
	cmd := exec.Command("sc.exe")
	// Pass the exact command line through SysProcAttr.CmdLine so Windows
	// preserves inner quotes inside sc.exe's `binPath= "\"<exe>\" --service"`
	// syntax even when <exe> contains spaces (e.g. C:\Program Files\...).
	cmd.SysProcAttr = &syscall.SysProcAttr{
		HideWindow: true,
		CmdLine:    "sc.exe " + args,
	}
	out, err := cmd.CombinedOutput()
	return string(out), err
}

// ---- WFP per-app block rules -------------------------------------------
//
// Split tunneling on Windows is implemented by asking the Rust core to add
// WFP block filters for specific application paths (banking apps, local
// services). The core already owns the kill-switch filter session, so
// per-app rules piggyback on the same session and are torn down with it.
//
// FFI contract (implemented in native/kryvnox_core/src/wfp.rs):
//   kryvnox_win_app_rule_add(exe_path_utf8, block_or_allow: c_int) -> c_int
//   kryvnox_win_app_rule_clear() -> c_int
//
// Rules survive until clear or process exit; the daemon re-applies them on
// every tunnel start so a reboot or crash restores the desired posture.

var (
	procAppRuleAdd   *syscall.LazyProc
	procAppRuleClear *syscall.LazyProc
)

func ensureWfpAppProcs() error {
	if err := initCoreDLL(); err != nil {
		return err
	}
	if procAppRuleAdd == nil {
		procAppRuleAdd = coreDLL.NewProc("kryvnox_win_app_rule_add")
		procAppRuleClear = coreDLL.NewProc("kryvnox_win_app_rule_clear")
	}
	return nil
}

// AddAppRule adds a per-app WFP rule. block=true blocks the app's traffic
// outright (used by kill-switch posture for excluded apps); block=false
// marks it allowed regardless of other filters.
func AddAppRule(exePath string, block bool) error {
	if err := ensureWfpAppProcs(); err != nil {
		return err
	}
	b := uintptr(0)
	if block {
		b = 1
	}
	pathBytes, err := syscall.BytePtrFromString(exePath)
	if err != nil {
		return err
	}
	var pinner runtime.Pinner
	pinner.Pin(pathBytes)
	defer pinner.Unpin()
	r, _, _ := procAppRuleAdd.Call(
		uintptr(unsafe.Pointer(pathBytes)),
		b,
	)
	if int32(r) != 0 {
		return fmt.Errorf("WFP app rule failed for %s (requires Administrator)", exePath)
	}
	return nil
}

// ClearAppRules removes every per-app rule this process installed.
func ClearAppRules() error {
	if err := ensureWfpAppProcs(); err != nil {
		return err
	}
	r, _, _ := procAppRuleClear.Call()
	if int32(r) != 0 {
		return fmt.Errorf("WFP app rule clear failed")
	}
	return nil
}
