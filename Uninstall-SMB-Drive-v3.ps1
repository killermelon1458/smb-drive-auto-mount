# Uninstall-SMB-Drive-v3.ps1
# Portable Windows SMB mapped-drive uninstaller.
# Designed to pair with Mount-SMB-Drive.ps1 / v3-style portable mapper.
# Run in normal PowerShell, not Administrator.

$ErrorActionPreference = "Continue"

function Pause-And-Exit {
    param([int]$Code = 0)

    Write-Host ""
    Write-Host "Press any key to exit..." -ForegroundColor Cyan
    try {
        [void][System.Console]::ReadKey($true)
    } catch {
        Read-Host "Press Enter to exit"
    }

    exit $Code
}

trap {
    Write-Host ""
    Write-Host "UNHANDLED SCRIPT ERROR:" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host ""
    Write-Host "Full error:" -ForegroundColor Yellow
    $_ | Format-List * -Force | Out-String | Write-Host
    Pause-And-Exit 1
}

function Read-WithDefault {
    param(
        [string]$Prompt,
        [string]$Default = ""
    )

    if ([string]::IsNullOrWhiteSpace($Default)) {
        $Value = Read-Host $Prompt
    } else {
        $Value = Read-Host "$Prompt [$Default]"
    }

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $Default
    }

    return $Value.Trim()
}

function Read-YesNo {
    param(
        [string]$Prompt,
        [bool]$DefaultYes = $true
    )

    $DefaultText = if ($DefaultYes) { "Y/n" } else { "y/N" }
    $Value = Read-Host "$Prompt [$DefaultText]"

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $DefaultYes
    }

    return $Value.Trim().ToLower().StartsWith("y")
}

function Normalize-DriveLetter {
    param([string]$Drive)

    if ([string]::IsNullOrWhiteSpace($Drive)) {
        return ""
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

function Normalize-RemotePath {
    param([string]$RemotePath)

    if ([string]::IsNullOrWhiteSpace($RemotePath)) {
        return ""
    }

    $RemotePath = $RemotePath.Trim()

    # Remove trailing slash/backslash except for \\server\share root format.
    while ($RemotePath.EndsWith("\") -and $RemotePath.Split("\").Count -gt 4) {
        $RemotePath = $RemotePath.TrimEnd("\")
    }

    return $RemotePath
}

function Get-Server-FromRemotePath {
    param([string]$RemotePath)

    if ([string]::IsNullOrWhiteSpace($RemotePath)) {
        return ""
    }

    if ($RemotePath -match "^\\\\([^\\]+)\\") {
        return $Matches[1]
    }

    return ""
}

function Get-ShareName-FromRemotePath {
    param([string]$RemotePath)

    if ([string]::IsNullOrWhiteSpace($RemotePath)) {
        return ""
    }

    if ($RemotePath -match "^\\\\[^\\]+\\([^\\]+)") {
        return $Matches[1]
    }

    return ""
}

function Get-RemotePath-FromNetUse {
    param([string]$Drive)

    if ([string]::IsNullOrWhiteSpace($Drive)) {
        return ""
    }

    $Output = cmd /c "net use" 2>$null

    foreach ($Line in $Output) {
        if ($Line -match "\s$([regex]::Escape($Drive))\s+(\S+)") {
            return $Matches[1]
        }
    }

    return ""
}

function Get-RemotePath-FromRegistry {
    param([string]$Drive)

    if ([string]::IsNullOrWhiteSpace($Drive)) {
        return ""
    }

    $Letter = $Drive.Substring(0,1)
    $RegPath = "HKCU:\Network\$Letter"

    if (-not (Test-Path $RegPath)) {
        return ""
    }

    try {
        $Props = Get-ItemProperty $RegPath
        if ($Props.RemotePath) {
            return $Props.RemotePath
        }
    } catch {}

    return ""
}

function Get-RemotePath-FromSmbMapping {
    param([string]$Drive)

    if ([string]::IsNullOrWhiteSpace($Drive)) {
        return ""
    }

    try {
        $Mappings = Get-SmbMapping -ErrorAction SilentlyContinue
        foreach ($Mapping in $Mappings) {
            if ($Mapping.LocalPath -eq $Drive) {
                return $Mapping.RemotePath
            }
        }
    } catch {}

    return ""
}

function Invoke-NetUseDelete {
    param([string]$Target)

    if ([string]::IsNullOrWhiteSpace($Target)) {
        return
    }

    Write-Host "Deleting net use target: $Target"
    cmd /c "net use $Target /delete /y 2>nul"
}

function Delete-CredentialTarget {
    param([string]$Target)

    if ([string]::IsNullOrWhiteSpace($Target)) {
        return
    }

    Write-Host "Deleting credential target: $Target"
    cmdkey /delete:$Target 2>$null
}

Write-Host ""
Write-Host "=== SMB Drive Uninstaller V3 ===" -ForegroundColor Cyan
Write-Host "Removes a mapped SMB drive, reconnect/automount entry, SMB session, and saved credentials."
Write-Host ""

Write-Host "Current net use mappings:" -ForegroundColor Yellow
cmd /c "net use"
Write-Host ""

Write-Host "Current SMB mappings:" -ForegroundColor Yellow
try {
    Get-SmbMapping | Format-Table -AutoSize
} catch {
    Write-Host "Get-SmbMapping unavailable or no SMB mappings visible."
}
Write-Host ""

$DriveInput = Read-WithDefault "Drive letter to remove, example Z or Z:, blank if unknown" ""
$Drive = Normalize-DriveLetter $DriveInput

if ($null -eq $Drive) {
    Write-Host ""
    Write-Host "FAILED: Invalid drive letter: $DriveInput" -ForegroundColor Red
    Pause-And-Exit 1
}

$RemotePathInput = Read-WithDefault "Remote SMB path, optional, example \\10.31.1.142\12TB" ""
$RemotePath = Normalize-RemotePath $RemotePathInput

if (-not [string]::IsNullOrWhiteSpace($Drive) -and [string]::IsNullOrWhiteSpace($RemotePath)) {
    $RemotePath = Get-RemotePath-FromNetUse $Drive
}

if (-not [string]::IsNullOrWhiteSpace($Drive) -and [string]::IsNullOrWhiteSpace($RemotePath)) {
    $RemotePath = Get-RemotePath-FromSmbMapping $Drive
}

if (-not [string]::IsNullOrWhiteSpace($Drive) -and [string]::IsNullOrWhiteSpace($RemotePath)) {
    $RemotePath = Get-RemotePath-FromRegistry $Drive
}

$Server = Get-Server-FromRemotePath $RemotePath
$ShareName = Get-ShareName-FromRemotePath $RemotePath

if ([string]::IsNullOrWhiteSpace($Server)) {
    $Server = Read-WithDefault "Server/IP/hostname for credential removal, optional" ""
}

$RemoveCredential = Read-YesNo "Remove saved credentials for this server" $true
$RemovePersistentRegistry = Read-YesNo "Remove persistent reconnect/automount entry" $true
$RestartExplorer = Read-YesNo "Restart Explorer to clear stale drive icons" $true
$SetFuturePersistentNo = Read-YesNo "Set future net use mappings to NOT persist by default" $false

Write-Host ""
Write-Host "Removal plan:" -ForegroundColor Cyan
Write-Host "  Drive:                         $Drive"
Write-Host "  Remote path:                   $RemotePath"
Write-Host "  Server/IP/hostname:            $Server"
Write-Host "  Share name:                    $ShareName"
Write-Host "  Remove credentials:            $RemoveCredential"
Write-Host "  Remove reconnect/automount:    $RemovePersistentRegistry"
Write-Host "  Restart Explorer:              $RestartExplorer"
Write-Host "  Future mappings persistent=no: $SetFuturePersistentNo"
Write-Host ""

$Confirm = Read-WithDefault "Proceed? Type YES to remove" "NO"

if ($Confirm -ne "YES") {
    Write-Host "Cancelled. Nothing removed." -ForegroundColor Yellow
    Pause-And-Exit 0
}

Write-Host ""
Write-Host "=== Removing mapped drive/session ===" -ForegroundColor Cyan

if (-not [string]::IsNullOrWhiteSpace($Drive)) {
    Invoke-NetUseDelete $Drive
}

if (-not [string]::IsNullOrWhiteSpace($RemotePath)) {
    Invoke-NetUseDelete $RemotePath
}

Write-Host ""
Write-Host "Removing SMB mapping through PowerShell if present..."
try {
    $Mappings = Get-SmbMapping -ErrorAction SilentlyContinue

    foreach ($Mapping in $Mappings) {
        $MatchDrive = (-not [string]::IsNullOrWhiteSpace($Drive) -and $Mapping.LocalPath -eq $Drive)
        $MatchRemote = (-not [string]::IsNullOrWhiteSpace($RemotePath) -and $Mapping.RemotePath -eq $RemotePath)

        if ($MatchDrive -or $MatchRemote) {
            Write-Host "Removing SMB mapping: $($Mapping.LocalPath) -> $($Mapping.RemotePath)"
            Remove-SmbMapping -LocalPath $Mapping.LocalPath -Force -UpdateProfile -ErrorAction SilentlyContinue
        }
    }
} catch {
    Write-Host "Get-SmbMapping/Remove-SmbMapping unavailable or not needed." -ForegroundColor Yellow
}

if ($RemovePersistentRegistry -and -not [string]::IsNullOrWhiteSpace($Drive)) {
    Write-Host ""
    Write-Host "Removing persistent reconnect registry entry..."
    $Letter = $Drive.Substring(0,1)
    $RegPath = "HKCU:\Network\$Letter"

    if (Test-Path $RegPath) {
        Write-Host "Removing $RegPath"
        Remove-Item $RegPath -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "No persistent registry entry found for $Drive"
    }
}

if ($RemoveCredential -and -not [string]::IsNullOrWhiteSpace($Server)) {
    Write-Host ""
    Write-Host "Removing saved credentials for $Server..."

    Delete-CredentialTarget $Server
    Delete-CredentialTarget "MicrosoftAccount\$Server"
    Delete-CredentialTarget "TERMSRV/$Server"
    Delete-CredentialTarget "cifs/$Server"

    if (-not [string]::IsNullOrWhiteSpace($ShareName)) {
        Delete-CredentialTarget "$Server\$ShareName"
        Delete-CredentialTarget "cifs/$Server/$ShareName"
    }
}

if ($SetFuturePersistentNo) {
    Write-Host ""
    Write-Host "Setting future net use mappings to NOT persist by default..."
    cmd /c "net use /persistent:no"
}

if ($RestartExplorer) {
    Write-Host ""
    Write-Host "Restarting Explorer so stale drive icons disappear..."
    try {
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Process explorer.exe
    } catch {
        Write-Host "Explorer restart warning: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "=== Final state ===" -ForegroundColor Cyan

Write-Host ""
Write-Host "Final net use mappings:" -ForegroundColor Yellow
cmd /c "net use"

Write-Host ""
Write-Host "Final SMB mappings:" -ForegroundColor Yellow
try {
    Get-SmbMapping | Format-Table -AutoSize
} catch {
    Write-Host "No Get-SmbMapping output available."
}

Write-Host ""
Write-Host "Final persistent drive registry entries:" -ForegroundColor Yellow
try {
    if (Test-Path "HKCU:\Network") {
        $Entries = Get-ChildItem "HKCU:\Network" | Select-Object -ExpandProperty PSChildName
        if ($Entries) {
            $Entries
        } else {
            Write-Host "None."
        }
    } else {
        Write-Host "None."
    }
} catch {
    Write-Host "Could not read HKCU:\Network."
}

Write-Host ""
Write-Host "Credential check for server:" -ForegroundColor Yellow
if (-not [string]::IsNullOrWhiteSpace($Server)) {
    $CredList = cmdkey /list
    $FoundCred = $CredList | Select-String -SimpleMatch $Server

    if ($FoundCred) {
        Write-Host "Credential references still found for ${Server}:" -ForegroundColor Red
        $FoundCred | ForEach-Object { Write-Host "  $_" }
    } else {
        Write-Host "No saved credential references found for $Server." -ForegroundColor Green
    }
} else {
    Write-Host "No server was specified/detected, so credential check was skipped."
}

Write-Host ""
Write-Host "Uninstall complete." -ForegroundColor Green
Write-Host "If the drive still appears in File Explorer, sign out/in or reboot. The mapping itself should be gone."

Pause-And-Exit 0