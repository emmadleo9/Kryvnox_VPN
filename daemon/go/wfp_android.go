//go:build android

package main

import "fmt"

func enableKillSwitch(tunAlias, serverIPsCSV string, blockIPv6 bool) error {
	// On Android, kill switch is enforced by VpnService.Builder
	// addDisallowedApplication / lockdown, not WFP. Return success.
	return nil
}

func disableKillSwitch() error {
	return nil
}

func getTunStats(tunAlias string) (uint64, uint64, error) {
	// Android traffic stats are read from the Java side via VpnService.
	return 0, 0, fmt.Errorf("TUN stats not available from Go on Android")
}
