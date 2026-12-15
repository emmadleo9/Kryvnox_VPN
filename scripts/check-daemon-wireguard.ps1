<#
.SYNOPSIS
  Regression check: the Windows daemon must be built WITH WireGuard support.

.DESCRIPTION
  Builds a minimal sing-box config with a WireGuard endpoint + TUN inbound
  and feeds it to kryvnox_daemon.exe over stdio. The daemon must initialize
  the WireGuard endpoint (missing `with_wireguard` build tag makes it fail
  with "WireGuard is not included in this build, rebuild with -tags
  with_wireguard").

  PASS conditions:
    - status_response and disconnect_response received, disconnect success
    - connect_response received and its error (if any) is NOT a build-tag
      error. Non-elevated runs (CI) fail TUN creation with an
      administrator-privileges error AFTER the endpoint initialized;
      elevated runs may fully succeed. Both pass.

  Build the daemon with (keep tags in sync with daemon/go/README.md):
    go build -tags "with_gvisor with_quic with_utls with_acme with_clash_api with_wireguard with_dhcp" -o kryvnox_daemon.exe .

.PARAMETER DaemonPath
  Path to kryvnox_daemon.exe. Defaults to daemon\go\kryvnox_daemon.exe
  relative to the repository root.
#>
[CmdletBinding()]
param(
    [string]$DaemonPath
)

$ErrorActionPreference = 'Continue'
$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $DaemonPath) {
    $DaemonPath = Join-Path $repoRoot 'daemon\go\kryvnox_daemon.exe'
}

function Fail($msg) {
    Write-Host "FAIL: $msg" -ForegroundColor Red
    exit 1
}

if (-not (Test-Path -LiteralPath $DaemonPath)) {
    Fail "daemon not found at $DaemonPath (build it first, see daemon/go/README.md)"
}

$size = (Get-Item -LiteralPath $DaemonPath).Length
$modLine = Select-String -Path (Join-Path $repoRoot 'daemon\go\go.mod') -Pattern 'sagernet/sing-box' | Select-Object -First 1
Write-Host "Daemon: $DaemonPath ($size bytes)"
Write-Host "Module: $($modLine.Line.Trim())"

$key = [Convert]::ToBase64String((0..31 | ForEach-Object { [byte]$_ }))
$cfg = @{
    log = @{ level = 'info' }
    endpoints = @(@{
        type = 'wireguard'; tag = 'wg'
        address = @('172.16.0.2/32'); private_key = $key
        peers = @(@{ address = '1.1.1.1'; port = 51820; public_key = $key; allowed_ips = @('0.0.0.0/0') })
    })
    inbounds = @(@{
        type = 'tun'; tag = 'tun-in'; interface_name = 'kryvnox'
        address = @('172.19.0.1/30'); auto_route = $true; strict_route = $true
    })
    route = @{ final = 'wg'; auto_detect_interface = $true }
}

$lines = @()
$lines += (@{ type = 'status'; payload = @{} } | ConvertTo-Json -Compress)
$lines += (@{ type = 'connect'; payload = @{ protocol = 'singbox'; config = ($cfg | ConvertTo-Json -Compress -Depth 10); killSwitch = $false; ipv6Block = $true; doh = $false; bypass = $false } } | ConvertTo-Json -Compress -Depth 12)
$lines += (@{ type = 'disconnect'; payload = @{} } | ConvertTo-Json -Compress)

$output = (($lines -join "`n") | & $DaemonPath 2>$null) -join "`n"
Write-Host "--- daemon responses ---"
Write-Host $output
Write-Host "------------------------"

if ($output -notmatch '"type":"status_response"') { Fail 'no status_response from daemon' }
if ($output -notmatch '"type":"connect_response"') { Fail 'no connect_response from daemon' }
if ($output -match 'not included in this build') {
    Fail 'WireGuard missing from daemon build ("not included in this build") - rebuild with -tags including with_wireguard (see daemon/go/README.md)'
}
if ($output -match 'rebuild with -tags') {
    Fail 'daemon built without a required sing-box feature (rebuild with -tags, see daemon/go/README.md)'
}
if ($output -notmatch '"type":"disconnect_response"') { Fail 'no disconnect_response from daemon' }
if ($output -notmatch '"success":true') { Fail 'expected a success:true response (connect when elevated, or disconnect)' }

Write-Host "PASS: WireGuard endpoint initializes in this daemon build." -ForegroundColor Green
exit 0
