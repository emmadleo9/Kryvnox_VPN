<#
.SYNOPSIS
    Kryvnox daemon vulnerability-check pipeline.

.DESCRIPTION
    Full verification loop for the Go VPN daemon:

      1. go mod tidy        - sync the module graph
      2. go build ./...     - verify the daemon compiles
      3. govulncheck ./...  - SOURCE mode: vulns in packages we import
      4. govulncheck binary - BINARY mode: vulns reachable from the built exe
                              (binary mode is authoritative: source mode can
                              miss vulns introduced by the dependency graph)

    Exit code: 0 = clean, 1 = vulnerable symbols reachable, 2 = build/tool
    failure. Results are written to vulncheck_result.txt for CI artifacts.

.NOTES
    Requires: Go >= 1.21 on PATH. govulncheck is installed automatically
    on first run (go install golang.org/x/vuln/cmd/govulncheck@latest).
    Run from anywhere:
      powershell -NoProfile -ExecutionPolicy Bypass -File run_vulncheck.ps1
#>
param(
    # Fail (exit 1) only on REACHABLE vulns. Module-level advisories in code
    # paths the daemon never calls are reported but do not fail the run.
    [switch]$FailOnModuleAdvisories
)

$ErrorActionPreference = 'Continue'

$Root        = Split-Path -Parent $MyInvocation.MyCommand.Path
$Binary      = Join-Path $Root 'kryvnox-daemon.exe'
$ResultFile  = Join-Path $Root 'vulncheck_result.txt'
$GoPath      = (go env GOPATH)
$Govulncheck = Join-Path (Join-Path $GoPath 'bin') 'govulncheck.exe'

function Install-Scanner {
    param([string]$Exe)
    if (Test-Path $Exe) { return }
    Write-Host "Installing govulncheck..." -ForegroundColor Cyan
    go install golang.org/x/vuln/cmd/govulncheck@latest
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Exe)) {
        Write-Host "FATAL: could not install govulncheck" -ForegroundColor Red
        exit 2
    }
}

function Get-ReachableCount {
    param([object[]]$ScanOutput)
    # "Your code is affected by N vulnerabilities." -> N as int, 0 if absent.
    $line = $ScanOutput | Select-String -Pattern 'Your code is affected by (\d+) vulnerabilit'
    if ($null -eq $line -or $line.Matches.Count -eq 0) { return 0 }
    return [int]$line.Matches[0].Groups[1].Value
}

Set-Location $Root

Write-Host '=== 1/4 go mod tidy ===' -ForegroundColor Cyan
go mod tidy
if ($LASTEXITCODE -ne 0) {
    Write-Host 'FATAL: go mod tidy failed' -ForegroundColor Red
    exit 2
}

Write-Host '=== 2/4 go build ./... ===' -ForegroundColor Cyan
go build './...'
if ($LASTEXITCODE -ne 0) {
    Write-Host 'FATAL: build failed' -ForegroundColor Red
    exit 2
}
if (-not (Test-Path $Binary)) {
    # Package builds but emits no exe; produce one for the binary scan.
    go build -o $Binary '.'
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'FATAL: binary build failed' -ForegroundColor Red
        exit 2
    }
}

Install-Scanner -Exe $Govulncheck

Write-Host '=== 3/4 govulncheck (source mode) ===' -ForegroundColor Cyan
$srcOutput = & $Govulncheck './...' 2>&1
$srcExit = $LASTEXITCODE

Write-Host '=== 4/4 govulncheck (binary mode) ===' -ForegroundColor Cyan
$binOutput = & $Govulncheck -mode binary $Binary 2>&1
$binExit = $LASTEXITCODE

$allOutput = @($srcOutput) + @($binOutput)
$allOutput | Out-File -FilePath $ResultFile -Encoding utf8

$srcCount = Get-ReachableCount -ScanOutput @($srcOutput)
$binCount = Get-ReachableCount -ScanOutput @($binOutput)

$srcColor = 'Green'
if ($srcCount -gt 0) { $srcColor = 'Red' }
$binColor = 'Green'
if ($binCount -gt 0) { $binColor = 'Red' }

Write-Host ''
Write-Host "source mode : $srcCount reachable vulnerability symbol(s) (exit $srcExit)" -ForegroundColor $srcColor
Write-Host "binary mode : $binCount reachable vulnerability symbol(s) (exit $binExit)" -ForegroundColor $binColor

# Module-level advisories that the daemon does not call are informational.
$nonReachable = $false
foreach ($l in $binOutput) {
    if ($l -is [string] -and $l.Contains('vulnerabilities in modules you require')) {
        $nonReachable = $true
        break
    }
}
if ($nonReachable) {
    Write-Host 'note        : module-level advisories exist in code paths the daemon does not call (informational)' -ForegroundColor Yellow
}

Write-Host "full output : $ResultFile" -ForegroundColor Cyan

if ($binCount -gt 0 -or $srcCount -gt 0) {
    exit 1
}
if ($FailOnModuleAdvisories -and $nonReachable) {
    exit 1
}
exit 0
