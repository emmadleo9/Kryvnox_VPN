$ErrorActionPreference = 'Continue'
Set-Location "d:\Kryvnox VPN\daemon\go"
go install golang.org/x/vuln/cmd/govulncheck@latest
$govulncheck = Join-Path (go env GOPATH) 'bin\govulncheck.exe'
if (Test-Path $govulncheck) {
    & $govulncheck ./...
    Write-Output "VULNCHECK-EXIT: $LASTEXITCODE"
} else {
    Write-Output "govulncheck install failed"
}
