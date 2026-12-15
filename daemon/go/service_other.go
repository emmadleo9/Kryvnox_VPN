//go:build !windows

package main

import "fmt"

// Non-Windows stubs: the desktop daemon's service mode and WFP app rules
// are Windows-only; other platforms use their native service managers
// (systemd/launchd) and nftables/ip rules already handled elsewhere.

func isWindows() bool { return false }

func runWindowsService() { serveStdio() }

func installWindowsService() error {
	return fmt.Errorf("service install is Windows-only; use systemd/launchd")
}

func removeWindowsService() error {
	return fmt.Errorf("service install is Windows-only; use systemd/launchd")
}

func AddAppRule(exePath string, block bool) error {
	return fmt.Errorf("per-app WFP rules are Windows-only")
}

func ClearAppRules() error { return nil }

func ensureTokenFile() (string, error) {
	return "", fmt.Errorf("token file is Windows-only")
}
