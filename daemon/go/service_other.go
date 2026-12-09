//go:build !windows

package main

// Non-Windows stubs: the desktop daemon's service mode and WFP app rules
// are Windows-only; other platforms use their native service managers
// (systemd/launchd) and nftables/ip rules already handled elsewhere.

func isWindows() bool { return false }

func runWindowsService(serve func()) { serve() }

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
