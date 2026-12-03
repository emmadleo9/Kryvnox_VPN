$ErrorActionPreference = 'Stop'

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$androidSdk = $env:ANDROID_HOME
if ([string]::IsNullOrWhiteSpace($androidSdk)) {
    $androidSdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
}

$go = 'C:\Program Files\Go\bin\go.exe'
if (-not (Test-Path $go)) {
    $goCommand = Get-Command go.exe -ErrorAction SilentlyContinue
    if ($null -eq $goCommand) {
        throw 'Go 1.26 or newer is required to build sing-box libbox.'
    }
    $go = $goCommand.Source
}

if (-not (Test-Path (Join-Path $androidSdk 'licenses\android-sdk-license'))) {
    throw "Android SDK licenses were not found under $androidSdk."
}

$env:ANDROID_HOME = $androidSdk
$env:ANDROID_SDK_HOME = $androidSdk
$goBin = Split-Path $go
$goBinPath = Join-Path $env:USERPROFILE 'go\bin'
$env:PATH = "$goBin;$goBinPath;$env:PATH"

$sourcePath = Join-Path $env:TEMP 'kryvnox-sing-box-v1.14.7'
if (-not (Test-Path $sourcePath)) {
    git clone --depth 1 --branch v1.14.7 https://github.com/SagerNet/sing-box.git $sourcePath
    if ($LASTEXITCODE -ne 0) {
        throw 'Unable to download the pinned sing-box source.'
    }
}

Push-Location $sourcePath
try {
    & $go install github.com/sagernet/gomobile/cmd/gomobile@v0.1.12
    if ($LASTEXITCODE -ne 0) {
        throw 'Unable to install the pinned gomobile tool.'
    }
    & $go install github.com/sagernet/gomobile/cmd/gobind@v0.1.12
    if ($LASTEXITCODE -ne 0) {
        throw 'Unable to install the pinned gobind tool.'
    }
    & $go run ./cmd/internal/build_libbox -target=android '-platform=android/arm,android/arm64'
    if ($LASTEXITCODE -ne 0) {
        throw 'Unable to build sing-box libbox for Android.'
    }

    $appLibs = Join-Path $repositoryRoot 'kryvnox_vpn\android\app\libs'
    New-Item -ItemType Directory -Force -Path $appLibs | Out-Null
    $aarPath = Join-Path $sourcePath 'libbox-legacy.aar'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $aar = [System.IO.Compression.ZipFile]::OpenRead($aarPath)
    try {
        $entries = $aar.Entries.FullName
        foreach ($entry in @('jni/armeabi-v7a/libbox.so', 'jni/arm64-v8a/libbox.so')) {
            if ($entries -notcontains $entry) {
                throw "The generated AAR is missing $entry."
            }
        }
    } finally {
        $aar.Dispose()
    }

    Copy-Item $aarPath (Join-Path $appLibs 'libbox-legacy.aar') -Force
} finally {
    Pop-Location
}

Write-Output "Built libbox-legacy.aar for ARMv7 and ARM64."
