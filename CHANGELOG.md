# Changelog

All notable changes to Kryvnox VPN are documented here.

## [Unreleased]

### Fixed

- Windows automatic connection: the WFP kill switch always failed to install its filters (`FWP_E_INVALID_NET_MASK 0x8032001F`, previously `0x8007053A`) because `FWP_V4_ADDR_AND_MASK` fields were built with `from_le_bytes` instead of network byte order. The non-contiguous `/12` LAN mask aborted the whole filter setup on every connect. Byte order corrected; kill-switch filters now install cleanly and the tunnel verifies egress end-to-end.

## [1.6.0] - 2026-12-15

### Windows

- New one-click installer (`KryvnoxSetup.exe`): one-time admin prompt at install time only. Afterwards the app runs as a normal user and talks to the `KryvnoxDaemon` background service over authenticated localhost IPC — no more admin prompts when connecting.
- Daemon rebuilt with gVisor support so the Windows TUN adapter starts correctly.
- Kill-switch fix: WFP address masks are now sent in network byte order, and native FFI strings are pinned for the duration of the call. Previously, enabling the kill switch could terminate the daemon.
- Main screen simplified: plain-English status and error messages (technical details behind **View details**), and ping shown only when actually measured.
- Uninstaller stops the service and removes the tunnel adapter, WFP filters, and service data.

### Android

- Tunnel hardening: serialized connect/disconnect transitions, fail-fast WireGuard endpoint resolution, and pool configs routed through sing-box.
- Added WebRTC/DNS leak test, traffic graph, captive-portal detection, configurable gateway rotation interval, profile import/export, and crash-log export.
