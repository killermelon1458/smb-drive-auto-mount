# AutoMount-SMB-Drive.ps1
# Non-interactive SMB automount script for Task Scheduler.
# No prompts. No mandatory parameters. Always logs and exits.

param(
    [string]$ConfigPath,
    [switch]$Silent
)

$ErrorActionPreference = "Stop"

$ProjectName = "SMBDriveMapper"
$DefaultInstallDir = Join-Path $env:LOCALAPPDATA $ProjectName
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path $DefaultInstallDir "config.json"
}

$LogDir = Split-Path -Parent $ConfigPath
if ([string]::IsNullOrWhiteSpace($LogDir)) {
    $LogDir = $DefaultInstallDir
}
$LogPath = Join-Path $LogDir "automount.log"

function Log {
    param([string]$Message)

    if (-not (Test-Path $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }

    $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content -Path $LogPath -Value "[$Timestamp] $Message"

    if (-not $Silent) {
        Write-Host $Message
    }
}

function Exit-WithLog {
    param(
        [int]$Code,
        [string]$Message
    )

    Log $Message
    exit $Code
}

function Normalize-DriveLetter {
    param([string]$Drive)

    if ([string]::IsNullOrWhiteSpace($Drive)) {
        return $null
    }

    $Drive = $Drive.Trim().ToUpper()
    if ($Drive -match "^[A-Z]$") {
        return "$Drive`:"
    }
    if ($Drive -match "^[A-Z]:$") {
        return $Drive
    }

    return $null
}

function Convert-ToBool {
    param(
        [object]$Value,
        [bool]$Default = $false
    )

    if ($null -eq $Value) {
        return $Default
    }

    if ($Value -is [bool]) {
        return $Value
    }

    if ($Value.PSObject.Properties.Name -contains "IsPresent") {
        return [bool]$Value.IsPresent
    }

    $Text = ([string]$Value).Trim()
    if ($Text -match "^(true|1|yes|y)$") {
        return $true
    }
    if ($Text -match "^(false|0|no|n)$") {
        return $false
    }

    return $Default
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
        [string]$RemotePath,
        [bool]$Persistent
    )

    $Existing = Get-ExistingMapping $Drive

    if ($Existing -eq $RemotePath) {
        if (Test-Path "$Drive\") {
            Log "Already mapped and accessible: $Drive -> $RemotePath"
            return $true
        }

        Log "Mapping exists but path is not accessible yet: $Drive -> $RemotePath"
    }

    if ($Existing -and $Existing -ne $RemotePath) {
        Log "Drive $Drive is mapped to different target '$Existing'. Removing it."
        cmd /c "net use $Drive /delete /y" | Out-Null
    }

    $PersistentArg = "/persistent:no"

    Log "Attempting map: $Drive -> $RemotePath"
    $Result = cmd /c "net use $Drive $RemotePath $PersistentArg 2>&1"
    $Exit = $LASTEXITCODE

    Log "net use exit code: $Exit"
    foreach ($Line in ($Result -split "`r?`n")) {
        if (-not [string]::IsNullOrWhiteSpace($Line)) {
            Log "net use output: $Line"
        }
    }

    if ($Exit -ne 0) {
        return $false
    }

    if (-not (Test-Path "$Drive\")) {
        Log "Drive $Drive was created but Test-Path failed."
        return $false
    }

    Log "Map succeeded: $Drive -> $RemotePath"
    return $true
}

try {
    Log "==== AutoMount start ===="
    Log "ConfigPath=$ConfigPath"

    if (-not (Test-Path $ConfigPath)) {
        Exit-WithLog 1 "FAILED: config file not found."
    }

    $Config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json

    $Server = [string]$Config.Server
    $ShareName = [string]$Config.ShareName
    $Drive = Normalize-DriveLetter ([string]$Config.DriveLetter)
    $Port = [int]$Config.Port
    $MaxSeconds = [int]$Config.MaxSeconds
    $IntervalSeconds = [int]$Config.IntervalSeconds
    $Persistent = Convert-ToBool -Value $Config.Persistent -Default $false
    $RemotePath = [string]$Config.RemotePath

    if ([string]::IsNullOrWhiteSpace($RemotePath) -and -not [string]::IsNullOrWhiteSpace($Server) -and -not [string]::IsNullOrWhiteSpace($ShareName)) {
        $RemotePath = "\\$Server\$ShareName"
    }

    if ([string]::IsNullOrWhiteSpace($Server) -or [string]::IsNullOrWhiteSpace($ShareName) -or $null -eq $Drive -or [string]::IsNullOrWhiteSpace($RemotePath)) {
        Exit-WithLog 1 "FAILED: config is missing Server, ShareName, DriveLetter, or RemotePath."
    }

    if ($Port -lt 1 -or $Port -gt 65535) {
        $Port = 445
    }
    if ($MaxSeconds -lt 1) {
        $MaxSeconds = 180
    }
    if ($IntervalSeconds -lt 1) {
        $IntervalSeconds = 2
    }

    if ($Persistent) {
        Log "Config requested persistent mapping, but automount uses /persistent:no by design."
    }

    Log "Server=$Server Share=$ShareName Drive=$Drive Port=$Port MaxSeconds=$MaxSeconds IntervalSeconds=$IntervalSeconds Persistent=False"

    $Deadline = (Get-Date).AddSeconds($MaxSeconds)
    $Attempt = 0

    while ((Get-Date) -lt $Deadline) {
        $Attempt++
        Log "Attempt $Attempt"

        if (Test-TcpPort -Server $Server -Port $Port -TimeoutMs 1500) {
            Log "TCP reachable: ${Server}:$Port"

            if (Try-MapDrive -Drive $Drive -RemotePath $RemotePath -Persistent $Persistent) {
                Exit-WithLog 0 "SUCCESS"
            }

            Log "Mapping attempt failed even though TCP was reachable."
        } else {
            Log "TCP not reachable yet: ${Server}:$Port"
        }

        Start-Sleep -Seconds $IntervalSeconds
    }

    Exit-WithLog 1 "FAILED: timed out after $MaxSeconds seconds."
} catch {
    Log "FAILED: unhandled error: $($_.Exception.Message)"
    Log "Full error: $($_ | Out-String)"
    exit 1
}
