<#
.SYNOPSIS
    Puts the Khmer Translator language models back onto an Android tablet after a reset.

.DESCRIPTION
    Copies the model files from a folder on this PC (default: $HOME\khmer-models) to a
    tablet connected by USB, then checks every file arrived whole by comparing hashes.

    The PC folder must contain a file called manifest.sha256 listing every model file.
    The tablet must have USB debugging turned on and be plugged in with the cable.

    Nothing on the tablet is ever deleted, and files that are not in the manifest are
    never touched.

.PARAMETER Source
    The PC folder that holds the model files and manifest.sha256.
    Default: $HOME\khmer-models

.PARAMETER Adb
    Path to adb.exe. Default: $HOME\platform-tools\adb.exe

.PARAMETER Serial
    Only needed if more than one tablet/device is plugged in. Type the device name
    shown by "adb devices".

.PARAMETER Apk
    Optional. Path to a KhmerTranslator.apk file. If given, it is installed (or updated)
    on the tablet first.

.PARAMETER Target
    The folder on the tablet where models go. Default is the app's own folder:
    /sdcard/Android/data/com.example.khmer_translator/files/models

.PARAMETER CheckOnly
    Just check what is missing or wrong on the tablet and report. Copies nothing.

.EXAMPLE
    pwsh -File tools\restore_tablet.ps1
    Copies everything from $HOME\khmer-models to the tablet and checks it all arrived.

.EXAMPLE
    pwsh -File tools\restore_tablet.ps1 -CheckOnly
    Only reports which model files the tablet still needs, without copying anything.

.EXAMPLE
    pwsh -File tools\restore_tablet.ps1 -Apk .\KhmerTranslator.apk
    Installs (or updates) the app from the given .apk file, then copies the models and checks them.
#>

[CmdletBinding()]
param(
    [string]$Source = (Join-Path $HOME 'khmer-models'),
    [string]$Adb = (Join-Path $HOME 'platform-tools\adb.exe'),
    [string]$Serial = '',
    [string]$Apk = '',
    [string]$Target = '/sdcard/Android/data/com.example.khmer_translator/files/models',
    [switch]$CheckOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# adb writes normal progress to stderr; do not let that stop the script.
$PSNativeCommandUseErrorActionPreference = $false

$PackageName = 'com.example.khmer_translator'

function Fail([string]$Message) {
    Write-Host ''
    Write-Host "Problem: $Message" -ForegroundColor Red
    exit 1
}

function Invoke-Adb {
    param([string[]]$AdbArgs)
    if ($Device) {
        $full = @('-s', $Device) + $AdbArgs
    } else {
        $full = $AdbArgs
    }
    $out = & $Adb @full 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail "adb $($full -join ' ') failed (exit code $LASTEXITCODE).`n$($out -join [Environment]::NewLine)"
    }
    return $out
}

# --- Step 1: adb and the manifest must exist -----------------------------------
if (-not (Test-Path -LiteralPath $Adb -PathType Leaf)) {
    Fail "Can't find adb at '$Adb'. Install the Android platform-tools, or pass the right location with -Adb."
}
$manifestPath = Join-Path $Source 'manifest.sha256'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    Fail "Can't find the model list file '$manifestPath'. Check the folder with -Source (default is $HOME\khmer-models)."
}
if (-not (Test-Path -LiteralPath $Source -PathType Container)) {
    Fail "The model folder '$Source' does not exist."
}

# --- Step 2: find exactly one tablet --------------------------------------------
$Device = ''
$devicesOut = Invoke-Adb @('devices')
$ready = @()
$unauthorized = @()
foreach ($line in $devicesOut) {
    $text = "$line".Trim()
    if (-not $text -or $text.StartsWith('List of devices')) { continue }
    $parts = $text -split '\s+', 2
    if ($parts.Count -lt 2) { continue }
    $id = $parts[0]
    $state = $parts[1].Trim()
    if ($Serial -and $id -ne $Serial) { continue }
    if ($state -eq 'device') { $ready += $id }
    elseif ($state -eq 'unauthorized') { $unauthorized += $id }
}

if ($Serial) {
    if ($ready.Count -eq 0) {
        if ($unauthorized.Count -gt 0) {
            Fail "The tablet '$Serial' says 'unauthorized'. Look at the tablet screen and tap 'Allow' (tick 'Always allow from this computer'), then run this again."
        }
        Fail "No device named '$Serial' is plugged in. Check the USB cable and try again."
    }
    $Device = $ready[0]
} else {
    if ($ready.Count -eq 0) {
        if ($unauthorized.Count -gt 0) {
            Fail "The tablet says 'unauthorized'. Look at the tablet screen and tap 'Allow' (tick 'Always allow from this computer'), then run this again."
        }
        Fail "No tablet found. Plug the tablet in with a data USB cable, turn on USB debugging (Settings > Developer options), and try again."
    }
    if ($ready.Count -gt 1) {
        Fail "More than one device is plugged in ($($ready -join ', ')). Unplug the others, or say which one to use with -Serial."
    }
    $Device = $ready[0]
}
Write-Host "Using device: $Device"

# --- Step 3: install the app if an APK was given --------------------------------
if ($Apk -and -not $CheckOnly) {
    if (-not (Test-Path -LiteralPath $Apk -PathType Leaf)) {
        Fail "Can't find the app file '$Apk'."
    }
    Write-Host 'Installing the app on the tablet (this can take a minute)...'
    $installOut = Invoke-Adb @('install', '-r', $Apk)
    if (-not ("$installOut" -match 'Success')) {
        Fail "The app did not install. adb said: $installOut"
    }
    Write-Host 'App installed.'
}

# --- Step 4: check the PC files against the manifest ----------------------------
$manifest = @()
foreach ($line in (Get-Content -LiteralPath $manifestPath)) {
    $text = "$line".Trim()
    if (-not $text) { continue }
    $parts = $text -split '  ', 2
    if ($parts.Count -lt 2) { Fail "The manifest line '$text' does not look right (expected: hash, two spaces, file name)." }
    $manifest += [pscustomobject]@{
        Hash = $parts[0].ToLowerInvariant()
        Path = $parts[1].Trim()
    }
}
if ($manifest.Count -eq 0) { Fail "The manifest '$manifestPath' is empty." }

Write-Host "Checking the $($manifest.Count) model files on this PC..."
$pcBad = @()
foreach ($entry in $manifest) {
    $local = Join-Path $Source ($entry.Path -replace '/', '\')
    if (-not (Test-Path -LiteralPath $local -PathType Leaf)) {
        $pcBad += "$($entry.Path) (missing on this PC)"
        continue
    }
    $hash = (Get-FileHash -LiteralPath $local -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $entry.Hash) {
        $pcBad += "$($entry.Path) (does not match the manifest)"
    }
}
if ($pcBad.Count -gt 0) {
    Fail "These files on this PC are missing or damaged:`n  - $($pcBad -join "`n  - ")`nFix the PC folder first (copy the files again), then run this script again."
}
Write-Host 'All PC files are present and correct.'

# --- Step 5: read the hashes already on the tablet (one adb call) ---------------
function Get-TabletHashes {
    $cmd = "cd '$Target' 2>/dev/null && find . -type f -exec sha256sum {} + ; true"
    $out = Invoke-Adb @('shell', $cmd)
    $tablet = @{}
    foreach ($line in $out) {
        $text = "$line".TrimEnd("`r")
        if (-not $text) { continue }
        $bits = $text -split ' ', 2
        if ($bits.Count -lt 2) { continue }
        $hash = $bits[0].Trim().ToLowerInvariant()
        $rel = $bits[1].Trim() -replace '^\*', ''
        $rel = $rel -replace '^\./', ''
        if (-not $hash -or -not $rel) { continue }
        $tablet[$rel] = $hash
    }
    return $tablet
}

Write-Host 'Looking at what is already on the tablet...'
$tabletHashes = Get-TabletHashes

# --- Step 6: work out which files are needed ------------------------------------
$needed = @()
foreach ($entry in $manifest) {
    if (-not $tabletHashes.ContainsKey($entry.Path) -or $tabletHashes[$entry.Path] -ne $entry.Hash) {
        $needed += $entry
    }
}
$okCount = $manifest.Count - $needed.Count

# --- Step 7: check-only mode -----------------------------------------------------
if ($CheckOnly) {
    Write-Host ''
    Write-Host "$okCount of $($manifest.Count) files on the tablet are correct."
    if ($needed.Count -eq 0) {
        Write-Host 'Nothing needs to be copied. All good!'
        exit 0
    }
    Write-Host "$($needed.Count) files still need to be copied:"
    foreach ($entry in ($needed | Select-Object -First 10)) {
        Write-Host "  - $($entry.Path)"
    }
    if ($needed.Count -gt 10) {
        Write-Host "  ... and $($needed.Count - 10) more."
    }
    exit 1
}

# --- Step 8: copy the needed files ------------------------------------------------
if ($needed.Count -eq 0) {
    Write-Host ''
    Write-Host "All $($manifest.Count) files are on the tablet and correct." -ForegroundColor Green
    Write-Host 'You can unplug the tablet and open the Khmer Translator app.'
    exit 0
}

$neededBytes = 0
foreach ($entry in $needed) {
    $neededBytes += (Get-Item -LiteralPath (Join-Path $Source ($entry.Path -replace '/', '\'))).Length
}

Write-Host 'Checking there is enough free space on the tablet...'
$dfOut = Invoke-Adb @('shell', 'df -k /sdcard')
# The last non-empty line is the mount point (often /storage/emulated, not /sdcard).
$freeKb = -1
foreach ($line in $dfOut) {
    $text = "$line".TrimEnd("`r")
    if (-not $text.Trim()) { continue }
    $cols = $text -split '\s+'
    if ($cols.Count -ge 4 -and $cols[3] -match '^\d+$') { $freeKb = [long]$cols[3] }
}
if ($freeKb -lt 0) { Fail "Could not work out the free space on the tablet. adb df said: $dfOut" }
$requiredKb = [math]::Ceiling($neededBytes / 1KB) + (200 * 1024)   # needed + 200 MB spare
if ($freeKb -lt $requiredKb) {
    $freeMb = [math]::Round($freeKb / 1KB)
    $needMb = [math]::Round($requiredKb / 1KB)
    Fail "Not enough free space. The tablet has about $freeMb MB free but needs about $needMb MB (the files plus 200 MB spare). Free up space on the tablet and run this again."
}

# A fresh tablet has no app folder yet. Start the app once so it creates its own
# folder, then stop it again. Only needed for the default target.
$DefaultTarget = '/sdcard/Android/data/com.example.khmer_translator/files/models'
if ($Target -eq $DefaultTarget) {
    $filesDir = $Target -replace '/models$', ''
    $checkOut = Invoke-Adb @('shell', "test -d '$filesDir' && echo yes || echo no")
    $dirExists = ("$($checkOut -join '')").Trim().EndsWith('yes')
    if (-not $dirExists) {
        Write-Host 'The app has no folder on the tablet yet. Starting it once so it creates its own folder...'
        $startOut = Invoke-Adb @('shell', "am start -n $PackageName/.MainActivity")
        if ($LASTEXITCODE -ne 0 -or "$startOut" -match 'Error|does not exist') {
            Fail "Could not start the app on the tablet. Install the app first (pass its .apk file with -Apk), then run this again. adb said: $startOut"
        }
        Start-Sleep -Seconds 8
        Invoke-Adb @('shell', "am force-stop $PackageName") | Out-Null
        Write-Host 'The app has created its folder.'
    }
}

Write-Host 'Closing the app on the tablet so its files are not in use...'
Invoke-Adb @('shell', "am force-stop $PackageName") | Out-Null

# Push the big espeak-ng data folder in one go when it has many files.
$espeakFolder = 'tts/en/espeak-ng-data'
$espeakNeeded = @($needed | Where-Object { $_.Path.StartsWith("$espeakFolder/") })
$pushed = @{}
if ($espeakNeeded.Count -gt 50) {
    Write-Host "Copying the $espeakFolder folder ($($espeakNeeded.Count) files) in one go..."
    $localDir = Join-Path $Source ($espeakFolder -replace '/', '\')
    Invoke-Adb @('shell', "mkdir -p '$Target/tts/en'") | Out-Null
    Invoke-Adb @('push', $localDir, "$Target/tts/en/") | Out-Null
    if ($LASTEXITCODE -ne 0) { Fail "Copying the $espeakFolder folder failed." }
    foreach ($entry in $espeakNeeded) { $pushed[$entry.Path] = $true }
}

$remaining = @($needed | Where-Object { -not $pushed.ContainsKey($_.Path) })
$total = $remaining.Count
$i = 0
$madeFolders = @{}
foreach ($entry in $remaining) {
    $i++
    $local = Join-Path $Source ($entry.Path -replace '/', '\')
    $sizeMb = (Get-Item -LiteralPath $local).Length / 1MB
    if ($sizeMb -gt 5) {
        Write-Host ("Copying {0} ({1:N0} MB) - file {2} of {3}..." -f $entry.Path, $sizeMb, $i, $total)
    }
    $folder = Split-Path -Path ($entry.Path -replace '/', '\') -Parent
    if ($folder) {
        $remoteFolder = "$Target/$($folder -replace '\\', '/')"
        if (-not $madeFolders.ContainsKey($remoteFolder)) {
            Invoke-Adb @('shell', "mkdir -p '$remoteFolder'") | Out-Null
            $madeFolders[$remoteFolder] = $true
        }
    }
    Invoke-Adb @('push', $local, "$Target/$($entry.Path)") | Out-Null
}
Write-Host 'Copying finished.'

# A folder made over USB can be closed to the app, which then silently works
# without that model. Let the app read everything.
Invoke-Adb @('shell', "chmod -R a+rX '$Target'") | Out-Null

# --- Step 9: check the tablet again ------------------------------------------------
Write-Host 'Checking the tablet one more time...'
$tabletHashes = Get-TabletHashes
$stillBad = @()
foreach ($entry in $manifest) {
    if (-not $tabletHashes.ContainsKey($entry.Path) -or $tabletHashes[$entry.Path] -ne $entry.Hash) {
        $stillBad += $entry.Path
    }
}
if ($stillBad.Count -gt 0) {
    Fail "These files are still missing or damaged on the tablet:`n  - $($stillBad -join "`n  - ")`nTry running the script again; if it keeps happening, re-copy the USB cable or try a different one."
}

# --- Step 10: done ------------------------------------------------------------------
Write-Host ''
Write-Host "All $($manifest.Count) files are on the tablet and correct." -ForegroundColor Green
Write-Host 'You can unplug the tablet and open the Khmer Translator app.'
exit 0
