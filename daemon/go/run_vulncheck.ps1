$ErrorActionPreference = 'SilentlyContinue'
Set-Location "d:\Kryvnox VPN\daemon\go"
$out = & "C:\Users\User\go\bin\govulncheck.exe" -mode binary ".\kryvnox-daemon.exe" 2>&1
$out | Select-String -Pattern "Vulnerability #|Module:|Found in:|Fixed in:" | ForEach-Object { $_.Line }
