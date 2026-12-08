$tokens = $null
$errors = $null
[System.Management.Automation.Language.Parser]::ParseFile(
    "d:\Kryvnox VPN\daemon\go\run_vulncheck.ps1", [ref]$tokens, [ref]$errors) | Out-Null
if ($errors.Count -eq 0) {
    Write-Output "PARSE: OK - no syntax errors"
}
else {
    Write-Output "PARSE: $($errors.Count) error(s)"
    $errors | ForEach-Object {
        Write-Output ("  line {0}: {1}" -f $_.Extent.StartLineNumber, $_.Message)
    }
}
