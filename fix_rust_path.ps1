$ErrorActionPreference = 'Stop'

$cargoBin = "$env:USERPROFILE\.cargo\bin"

# 1. Sanity: the toolchain must actually exist.
if (-not (Test-Path "$cargoBin\cargo.exe")) {
    Write-Output "FATAL: Rust toolchain not found at $cargoBin"
    exit 1
}

# 2. Ensure the User PATH entry exists (it already should, but be safe).
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if (($userPath -split ';') -notcontains $cargoBin) {
    [Environment]::SetEnvironmentVariable(
        'Path', "$userPath;$cargoBin", 'User')
    Write-Output "Added $cargoBin to User PATH"
} else {
    Write-Output "User PATH already contains cargo\bin"
}

# 3. Broadcast WM_SETTINGCHANGE so every running app (Explorer, IDEs,
#    terminals) reloads the environment without a reboot or re-login.
Add-Type -Namespace Win32 -Name NativeMethods -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("user32.dll",
    SetLastError = true, CharSet = CharSet.Auto)]
public static extern IntPtr SendMessageTimeout(
    System.IntPtr hWnd, uint Msg, System.UIntPtr wParam,
    string lParam, uint fuFlags, uint uTimeout,
    out System.UIntPtr lpdwResult);
"@
$HWND_BROADCAST = [IntPtr]0xffff
$WM_SETTINGCHANGE = 0x1A
$SMTO_ABORTIFHUNG = 0x0002
$result = [UIntPtr]::Zero
[Win32.NativeMethods]::SendMessageTimeout(
    $HWND_BROADCAST, $WM_SETTINGCHANGE, [UIntPtr]::Zero,
    'Environment', $SMTO_ABORTIFHUNG, 5000, [ref]$result) | Out-Null

Write-Output "Broadcast WM_SETTINGCHANGE - running apps will pick up the new PATH"
Write-Output ""

# 4. Prove the toolchain works by invoking it with the explicit path.
Write-Output "--- toolchain check ---"
& "$cargoBin\rustc.exe" --version
& "$cargoBin\cargo.exe" --version
& "$cargoBin\rustup.exe" --version

Write-Output ""
Write-Output "NOTE: any terminal opened AFTER this broadcast will resolve"
Write-Output "'cargo' and 'rustc' directly. Already-open terminals need to be"
Write-Output "restarted (or run:  `$env:Path = `"`$env:USERPROFILE\.cargo\bin;`$env:Path`")"
