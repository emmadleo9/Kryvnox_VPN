//go:build windows

package main

import (
	"fmt"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"
)

var (
	coreDLL               *syscall.LazyDLL
	procIsElevated        *syscall.LazyProc
	procGetTunStats       *syscall.LazyProc
	procKillSwitchEnable  *syscall.LazyProc
	procKillSwitchDisable *syscall.LazyProc
)

func initCoreDLL() error {
	if coreDLL != nil {
		return nil
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	dllPath := filepath.Join(filepath.Dir(exe), "kryvnox_core.dll")
	if _, err := os.Stat(dllPath); err != nil {
		dllPath = "kryvnox_core.dll"
	}
	coreDLL = syscall.NewLazyDLL(dllPath)
	if err := coreDLL.Load(); err != nil {
		coreDLL = nil
		return fmt.Errorf("load kryvnox_core.dll: %w", err)
	}
	procIsElevated = coreDLL.NewProc("kryvnox_win_is_elevated")
	procGetTunStats = coreDLL.NewProc("kryvnox_win_get_tun_stats")
	procKillSwitchEnable = coreDLL.NewProc("kryvnox_win_kill_switch_enable")
	procKillSwitchDisable = coreDLL.NewProc("kryvnox_win_kill_switch_disable")
	return nil
}

func cstr(s string) *byte {
	b, _ := syscall.BytePtrFromString(s)
	return b
}

func isElevated() bool {
	if err := initCoreDLL(); err != nil {
		return false
	}
	r, _, _ := procIsElevated.Call()
	return r != 0
}

func enableKillSwitch(tunAlias, serverIPsCSV string, blockIPv6 bool) (err error) {
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("kill switch enable panic: %v", r)
		}
	}()
	if err := initCoreDLL(); err != nil {
		return err
	}
	v6 := uintptr(0)
	if blockIPv6 {
		v6 = 1
	}
	log.Printf("enableKillSwitch: calling DLL alias=%q ips=%q v6=%v", tunAlias, serverIPsCSV, blockIPv6)
	tunBytes, _ := syscall.BytePtrFromString(tunAlias)
	ipBytes, _ := syscall.BytePtrFromString(serverIPsCSV)
	var pinner runtime.Pinner
	pinner.Pin(tunBytes)
	pinner.Pin(ipBytes)
	defer pinner.Unpin()
	r, _, callErr := procKillSwitchEnable.Call(
		uintptr(unsafe.Pointer(tunBytes)),
		uintptr(unsafe.Pointer(ipBytes)),
		v6,
	)
	log.Printf("enableKillSwitch: DLL returned r=%d callErr=%v", int32(r), callErr)
	if int32(r) != 0 {
		return fmt.Errorf("WFP kill switch enable failed (requires Administrator)")
	}
	return nil
}

func disableKillSwitch() error {
	if err := initCoreDLL(); err != nil {
		return err
	}
	r, _, _ := procKillSwitchDisable.Call()
	if int32(r) != 0 {
		return fmt.Errorf("WFP kill switch disable failed")
	}
	return nil
}

func getTunStats(tunAlias string) (uint64, uint64, error) {
	if err := initCoreDLL(); err != nil {
		return 0, 0, err
	}
	aliasBytes, err := syscall.BytePtrFromString(tunAlias)
	if err != nil {
		return 0, 0, err
	}
	var pinner runtime.Pinner
	pinner.Pin(aliasBytes)
	defer pinner.Unpin()
	var rx, tx uint64
	r, _, _ := procGetTunStats.Call(
		uintptr(unsafe.Pointer(aliasBytes)),
		uintptr(unsafe.Pointer(&rx)),
		uintptr(unsafe.Pointer(&tx)),
	)
	if int32(r) != 0 {
		return 0, 0, fmt.Errorf("tunnel interface %s not active", tunAlias)
	}
	return rx, tx, nil
}
