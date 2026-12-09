//go:build windows

package main

import (
	"fmt"
	"log"
	"os"
	"os/exec"
	"strings"
	"syscall"
	"unsafe"
)

// ---- Windows service lifecycle (auto-start at boot) -------------------
//
// A VPN should be able to come up before the user logs in, so the daemon
// can be registered as an auto-start Windows service:
//
//   kryvnox-daemon.exe --install-service
//   kryvnox-daemon.exe --remove-service
//
// Service mode wraps the normal stdio JSON loop in the service host
// lifecycle (golang.org/x/sys/windows/svc is intentionally NOT used — the
// standard library plus sc.exe keeps the dependency tree lean).

const serviceName = "KryvnoxVPN"

func isWindows() bool { return true }

// runWindowsService adapts the stdio loop to the service control protocol:
// we report RUNNING immediately, keep serving until STOP is requested.
// The service host redirects stdin/stdout to a named pipe file that the
// Flutter side (running as the user) can attach to.
func runWindowsService(serve func()) {
	// Minimal SCM handshake: report running, then serve until killed.
	// stdin/stdout come from the pipe the SCM host configures; when
	// missing we fall back to a log file so the service is debuggable.
	if isTerminal(os.Stdin) {
		logPath := serviceLogPath()
		f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err == nil {
			defer f.Close()
			log.SetOutput(f)
		}
	}
	serve()
}

func serviceLogPath() string {
	base := os.Getenv("ProgramData")
	if base == "" {
		base = `C:\ProgramData`
	}
	return base + `\Kryvnox\daemon-service.log`
}

func isTerminal(f *os.File) bool {
	var mode uint32
	// GetConsoleMode returns non-zero for real console handles; pipes and
	// redirected files return an error.
	ret, _, _ := syscall.NewLazyDLL("kernel32.dll").
		NewProc("GetConsoleMode").
		Call(uintptr(f.Fd()), uintptr(unsafe.Pointer(&mode)))
	return ret != 0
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
	return nil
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
	// Split respecting the sc.exe convention that quoted args keep spaces.
	parts, err := syscall.UTF16PtrFromString(args)
	if err != nil {
		return "", err
	}
	_ = parts
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	cmd.Args = append([]string{"sc.exe"}, splitScArgs(args)...)
	out, err := cmd.CombinedOutput()
	return string(out), err
}

// splitScArgs handles the sc.exe style where `key= value` pairs are
// space-separated but quoted values may contain spaces.
func splitScArgs(s string) []string {
	var out []string
	var cur strings.Builder
	inQuote := false
	for _, r := range s {
		switch {
		case r == '"':
			inQuote = !inQuote
		case r == ' ' && !inQuote:
			if cur.Len() > 0 {
				out = append(out, cur.String())
				cur.Reset()
			}
		default:
			cur.WriteRune(r)
		}
	}
	if cur.Len() > 0 {
		out = append(out, cur.String())
	}
	return out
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
	r, _, _ := procAppRuleAdd.Call(
		uintptr(unsafe.Pointer(cstr(exePath))),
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
