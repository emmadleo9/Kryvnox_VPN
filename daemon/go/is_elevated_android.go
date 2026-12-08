//go:build android

package main

// isElevated on Android always returns true — the VpnService permission
// granted by the user is the equivalent of elevation for TUN creation.
func isElevated() bool {
	return true
}
