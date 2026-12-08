//go:build !windows && !android

package main

import "os"

// isElevated on desktop Unix platforms: true when running as root.
func isElevated() bool {
	return os.Geteuid() == 0
}
