# AutoMount-SMB-Drive-v3.ps1
# Non-interactive SMB automount script for Task Scheduler.
# No prompts. No "press any key". Guaranteed to exit.
# Requires credentials to already exist in Windows Credential Manager.

param(
    [Parameter(Mandatory = $true)]
    [string]$Server,

    [Parameter(Mandatory = $true)]
    [string]$ShareName,

    [Parameter(Mandatory = $true)]
    [string]$DriveLetter,

    [int]$Port = 445,

    [int]$MaxSeconds = 180,

    [int]$IntervalSeconds = 2,

    [switch]$Persistent
)

$ErrorActionPreference = "Stop"

function Normalize-DriveLetter {
    param([string]$Drive)

    $Drive = $Drive.Trim().ToUpper()

    if ($Drive -match "^[A-Z]$") {
        return "$Drive`:"
    }

    if ($Drive -match "^[A-Z]:$") {
        return $Drive
    }

    throw "Invalid drive letter: $Drive"
}

$Drive = Normalize-DriveLetter $DriveLetter
$Share = "\\$Server\$ShareName"

$LogDir = Join-Path $env:LOCALAPPDATA "SMBDriveMapper"
$LogPath = Join-Path $LogDir "automount.log"

New-Item -ItemType Directory -Path $LogDir -Force | Out-Null

function Log {
    param([string]$Message)

    $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content -Path $LogPath -Value "[$Timestamp] $Message"
}

function Test-TcpPort {
    param(
        [string]$Server,
        [int]$Port,
        [int]$TimeoutMs = 1500
    )

    $Client = New-Object System.Net.Sockets.TcpClient

    try {
        $Async = $Client.BeginConnect($Server, $Port, $null, $null)
        $Success = $Async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)

        if (-not $Success) {
            return $false
        }

        $Client.EndConnect($Async)
        return $true
    } catch {
        return $false
    } finally {
        $Client.Close()
    }
}

function Get-ExistingMapping {
    param([string]$Drive)

    $Output = cmd /c "net use" 2>$null

    foreach ($Line in $Output) {
        if ($Line -match "\s$([regex]::Escape($Drive))\s+(\S+)") {
            return $Matches[1]
        }
    }

    return $null
}

function Try-MapDrive {
    param(
        [string]$Drive,
        [string]$Share,
        [bool]$Persistent
    )

    $Existing = Get-ExistingMapping $Drive

    if ($Existing -eq $Share) {
        if (Test-Path "$Drive\") {
            Log "Already mapped and accessible: $Drive -> $Share"
            return $true
        }

        Log "Mapping exists but path is not accessible yet: $Drive -> $Share"
    }

    if ($Existing -and $Existing -ne $Share) {
        Log "Drive $Drive is mapped to different target '$Existing'. Removing it."
        cmd /c "net use $Drive /delete /y" | Out-Null
    }

    $PersistentArg = if ($Persistent) { "/persistent:yes" } else { "/persistent:no" }

    Log "Attempting map: $Drive -> $Share"
    $Result = cmd /c "net use $Drive $Share $PersistentArg 2>&1"
    $Exit = $LASTEXITCODE

    Log "net use exit code: $Exit"
    Log "net use output: $Result"

    if ($Exit -ne 0) {
        return $false
    }

    if (-not (Test-Path "$Drive\")) {
        Log "Drive $Drive was created but Test-Path failed."
        return $false
    }

    Log "Map succeeded: $Drive -> $Share"
    return $true
}

Log "==== AutoMount start ===="
Log "Server=$Server Share=$Share Drive=$Drive Port=$Port MaxSeconds=$MaxSeconds IntervalSeconds=$IntervalSeconds Persistent=$Persistent"

$Deadline = (Get-Date).AddSeconds($MaxSeconds)
$Attempt = 0

while ((Get-Date) -lt $Deadline) {
    $Attempt++
    Log "Attempt $Attempt"

    if (Test-TcpPort -Server $Server -Port $Port -TimeoutMs 1500) {
        Log "TCP reachable: ${Server}:$Port"

        if (Try-MapDrive -Drive $Drive -Share $Share -Persistent ([bool]$Persistent)) {
            Log "SUCCESS"
            exit 0
        } else {
            Log "Mapping attempt failed even though TCP was reachable."
        }
    } else {
        Log "TCP not reachable yet: ${Server}:$Port"
    }

    Start-Sleep -Seconds $IntervalSeconds
}

Log "FAILED: timed out after $MaxSeconds seconds."
exit 1