# Install-SMB-Drive.ps1
# Interactive installer for SMB Drive Mapper.
# Run in normal PowerShell as the target Windows user, not as Administrator.

param(
    [switch]$NoPause
)

$ErrorActionPreference = "Stop"

$ProjectName = "SMBDriveMapper"
$ProjectVersion = "0.1.0"
$ConfigSchemaVersion = 1
$AppFolderName = "SMBDriveMapper"
$InstallDir = Join-Path $env:LOCALAPPDATA $AppFolderName
$ConfigPath = Join-Path $InstallDir "config.json"
$InstallLogPath = Join-Path $InstallDir "install.log"
$AutoMountSourcePath = Join-Path $PSScriptRoot "AutoMount-SMB-Drive.ps1"
$AutoMountInstallPath = Join-Path $InstallDir "AutoMount-SMB-Drive.ps1"

function Pause-And-Exit {
    param([int]$Code = 0)

    if (-not $NoPause) {
        Write-Host ""
        Write-Host "Press any key to exit..." -ForegroundColor Cyan
        try {
            [void][System.Console]::ReadKey($true)
        } catch {
            Read-Host "Press Enter to exit"
        }
    }

    exit $Code
}

function Write-Log {
    param([string]$Message)

    if (-not (Test-Path $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    }

    $Line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Message"
    Add-Content -Path $InstallLogPath -Value $Line
    Write-Host $Message
}

function Fail-Step {
    param(
        [string]$Step,
        [string]$Message,
        [object]$Details = $null
    )

    Write-Log "FAILED: $Step - $Message"

    Write-Host ""
    Write-Host "FAILED: $Step" -ForegroundColor Red
    Write-Host $Message -ForegroundColor Red

    if ($null -ne $Details) {
        Write-Host ""
        Write-Host "Details:" -ForegroundColor Yellow
        $Details | Format-List | Out-String | Write-Host
    }

    Write-Host ""
    Write-Host "Useful troubleshooting:" -ForegroundColor Yellow
    Write-Host "  - Confirm the server/IP/hostname is correct."
    Write-Host "  - Confirm the share name is correct."
    Write-Host "  - Confirm TCP port 445 is reachable."
    Write-Host "  - Confirm the SMB/Samba username and password are correct."
    Write-Host "  - If using Tailscale/subnet routing, confirm Tailscale is connected."
    Write-Host "  - Manual test path format: \\SERVER\SHARE"

    Pause-And-Exit 1
}

trap {
    $Msg = $_.Exception.Message
    Write-Log "UNHANDLED SCRIPT ERROR: $Msg"
    Write-Log "Full error: $($_ | Out-String)"

    Write-Host ""
    Write-Host "UNHANDLED SCRIPT ERROR:" -ForegroundColor Red
    Write-Host $Msg -ForegroundColor Red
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

function Read-Required {
    param([string]$Prompt)

    while ($true) {
        $Value = Read-Host $Prompt
        if (-not [string]::IsNullOrWhiteSpace($Value)) {
            return $Value.Trim()
        }

        Write-Host "Required. Do not leave blank." -ForegroundColor Yellow
    }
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

function Get-UsedDriveLetters {
    $Used = @{}

    Get-PSDrive -PSProvider FileSystem | ForEach-Object {
        $Used[$_.Name.ToUpper()] = $true
    }

    $NetUse = & net.exe use 2>$null
    foreach ($Line in $NetUse) {
        if ($Line -match "\s([A-Z]):\s") {
            $Used[$Matches[1].ToUpper()] = $true
        }
    }

    try {
        Get-SmbMapping -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.LocalPath -match "^([A-Z]):$") {
                $Used[$Matches[1].ToUpper()] = $true
            }
        }
    } catch {}

    return $Used
}

function Get-FreeDriveLetter {
    $Used = Get-UsedDriveLetters
    foreach ($Letter in "Z","Y","X","W","V","U","T","S","R","Q","P","O","N","M","L","K","J","I","H","G","F","E","D") {
        if (-not $Used.ContainsKey($Letter)) {
            return "$Letter`:"
        }
    }

    Fail-Step "Drive selection" "No free drive letters found."
}

function New-SafeTaskName {
    param(
        [string]$ShareName,
        [string]$Drive
    )

    $Raw = "SMBDriveMapper $ShareName $($Drive.TrimEnd(':'))"
    $Safe = [regex]::Replace($Raw, '[\\/:*?"<>|]', "_")
    $Safe = [regex]::Replace($Safe, "\s+", " ").Trim()
    if ($Safe.Length -gt 100) {
        $Safe = $Safe.Substring(0, 100).Trim()
    }

    return $Safe
}

function Test-TcpPort {
    param(
        [string]$Server,
        [int]$Port,
        [int]$TimeoutMs = 5000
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

function Join-CommandArguments {
    param([string[]]$Arguments)

    $Parts = @()
    foreach ($Arg in $Arguments) {
        if ($null -eq $Arg) {
            $Arg = ""
        }

        if ($Arg -eq "") {
            $Parts += '""'
        } elseif ($Arg -match '[\s"]') {
            $Escaped = $Arg.Replace('"', '\"')
            $Parts += '"' + $Escaped + '"'
        } else {
            $Parts += $Arg
        }
    }

    return ($Parts -join ' ')
}

function Invoke-NativeSafe {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [int]$TimeoutSeconds = 30,
        [string[]]$Redact = @()
    )

    try {
        $ArgumentText = Join-CommandArguments -Arguments $Arguments
        $DisplayCommand = "$FilePath $ArgumentText"
        foreach ($Secret in $Redact) {
            if (-not [string]::IsNullOrEmpty($Secret)) {
                $DisplayCommand = $DisplayCommand.Replace($Secret, "********")
            }
        }

        $Psi = New-Object System.Diagnostics.ProcessStartInfo
        $Psi.FileName = $FilePath
        $Psi.Arguments = $ArgumentText
        $Psi.UseShellExecute = $false
        $Psi.RedirectStandardOutput = $true
        $Psi.RedirectStandardError = $true
        $Psi.CreateNoWindow = $true

        $Process = New-Object System.Diagnostics.Process
        $Process.StartInfo = $Psi
        [void]$Process.Start()

        if (-not $Process.WaitForExit($TimeoutSeconds * 1000)) {
            try { $Process.Kill() } catch {}
            return [PSCustomObject]@{
                TimedOut = $true
                ExitCode = 9999
                StdOut = ""
                StdErr = "Timed out after $TimeoutSeconds seconds."
                Command = $DisplayCommand
            }
        }

        $StdOut = $Process.StandardOutput.ReadToEnd()
        $StdErr = $Process.StandardError.ReadToEnd()
        try { $Process.WaitForExit() } catch {}
        try { $Process.Refresh() } catch {}

        $ExitCode = $Process.ExitCode
        if ($null -eq $ExitCode) {
            $ExitCode = 0
        }

        return [PSCustomObject]@{
            TimedOut = $false
            ExitCode = $ExitCode
            StdOut = $StdOut
            StdErr = $StdErr
            Command = $DisplayCommand
        }
    } catch {
        return [PSCustomObject]@{
            TimedOut = $false
            ExitCode = 9998
            StdOut = ""
            StdErr = $_.Exception.Message
            Command = $FilePath
        }
    }
}

function Invoke-AutoMountNow {
    param(
        [string]$ScriptPath,
        [string]$ConfigPath,
        [string]$Drive,
        [int]$MaxSeconds
    )

    if (-not (Test-Path $ScriptPath)) {
        Fail-Step "Initial automount" "AutoMount script does not exist: $ScriptPath"
    }

    if (-not (Test-Path $ConfigPath)) {
        Fail-Step "Initial automount" "Config file does not exist: $ConfigPath"
    }

    Write-Log "Running AutoMount helper now for first-install mount."
    Write-Log "AutoMount script: $ScriptPath"
    Write-Log "AutoMount config: $ConfigPath"

    $TimeoutSeconds = $MaxSeconds + 30
    if ($TimeoutSeconds -lt 60) {
        $TimeoutSeconds = 60
    }

    $Result = Invoke-NativeSafe `
        -FilePath "powershell.exe" `
        -Arguments @(
            "-NoProfile",
            "-ExecutionPolicy", "Bypass",
            "-File", $ScriptPath,
            "-ConfigPath", $ConfigPath
        ) `
        -TimeoutSeconds $TimeoutSeconds

    foreach ($Line in (($Result.StdOut + "`n" + $Result.StdErr) -split "`r?`n")) {
        if (-not [string]::IsNullOrWhiteSpace($Line)) {
            Write-Log "automount: $Line"
        }
    }

    if ($Result.TimedOut) {
        Fail-Step "Initial automount" "AutoMount helper timed out after $TimeoutSeconds seconds." $Result
    }

    if ($Result.ExitCode -ne 0) {
        Fail-Step "Initial automount" "AutoMount helper failed with exit code $($Result.ExitCode). Check automount.log." $Result
    }

    if (-not (Drive-Is-Usable $Drive)) {
        Fail-Step "Initial automount verification" "AutoMount helper exited successfully, but $Drive is not readable."
    }

    Write-Log "Initial AutoMount helper completed successfully."
}

function Save-SmbCredential {
    param(
        [string]$Server,
        [string]$Username
    )

    Write-Host ""
    Write-Host "Enter SMB password for $Username. Input is hidden."
    $SecurePassword = Read-Host "Password" -AsSecureString

    $Bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecurePassword)
    try {
        $PlainPassword = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($Bstr)
    } finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($Bstr)
    }

    try {
        Invoke-NativeSafe -FilePath "cmdkey.exe" -Arguments @("/delete:$Server") -TimeoutSeconds 10 | Out-Null

        $Result = Invoke-NativeSafe `
            -FilePath "cmdkey.exe" `
            -Arguments @("/add:$Server", "/user:$Username", "/pass:$PlainPassword") `
            -TimeoutSeconds 15 `
            -Redact @($PlainPassword)
    } finally {
        $PlainPassword = $null
        $SecurePassword = $null
    }

    $OutText = "$($Result.StdOut)`n$($Result.StdErr)"
    $Succeeded = ($Result.ExitCode -eq 0) -or ($OutText -match "Credential added successfully")

    if ($Result.TimedOut -or -not $Succeeded) {
        Fail-Step "Save credential" "cmdkey failed while saving credentials." $Result
    }

    Write-Log "Credential saved for $Server."
}

function Remove-StaleMapping {
    param(
        [string]$Drive,
        [string]$RemotePath
    )

    Write-Log "Removing stale mappings for $Drive and $RemotePath if present."

    $DeleteDrive = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Drive, "/delete", "/y") -TimeoutSeconds 15
    if ($DeleteDrive.TimedOut) {
        Fail-Step "Delete stale drive mapping" "Deleting old mapping for $Drive timed out." $DeleteDrive
    }

    $DeleteShare = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $RemotePath, "/delete", "/y") -TimeoutSeconds 15
    if ($DeleteShare.TimedOut) {
        Fail-Step "Delete stale SMB session" "Deleting old SMB session for $RemotePath timed out." $DeleteShare
    }

    try {
        Get-SmbMapping -ErrorAction SilentlyContinue | Where-Object {
            $_.LocalPath -eq $Drive -or $_.RemotePath -eq $RemotePath
        } | ForEach-Object {
            Remove-SmbMapping -LocalPath $_.LocalPath -Force -UpdateProfile -ErrorAction SilentlyContinue
        }
    } catch {}

    $Letter = $Drive.Substring(0,1)
    $RegPath = "HKCU:\Network\$Letter"
    if (Test-Path $RegPath) {
        Remove-Item $RegPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Drive-Is-Usable {
    param([string]$Drive)

    try {
        if (Test-Path "$Drive\") {
            Get-ChildItem "$Drive\" -ErrorAction Stop | Select-Object -First 1 | Out-Null
            return $true
        }
    } catch {}

    return $false
}

# Deprecated:
# First-install mounting should use Invoke-AutoMountNow so the installer and
# scheduled task use the same retry-capable automount engine.
function Mount-Share {
    param(
        [string]$Drive,
        [string]$RemotePath,
        [bool]$Persistent
    )

    Write-Log "Mapping $Drive to $RemotePath."

    $PersistentArg = "/persistent:no"
    $Result = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Drive, $RemotePath, $PersistentArg) -TimeoutSeconds 60

    foreach ($Line in (($Result.StdOut + "`n" + $Result.StdErr) -split "`r?`n")) {
        if (-not [string]::IsNullOrWhiteSpace($Line)) {
            Write-Log "net use: $Line"
        }
    }

    if ($Result.TimedOut -or $Result.ExitCode -ne 0) {
        Fail-Step "Map drive" "net use failed with exit code $($Result.ExitCode)." $Result
    }

    if (-not (Drive-Is-Usable $Drive)) {
        Fail-Step "Verify drive" "$Drive was mapped, but Windows does not expose it as readable."
    }

    Write-Log "Mapped successfully: $Drive -> $RemotePath"
}

function Test-MappedDrive {
    param(
        [string]$Drive,
        [bool]$WriteTest
    )

    Write-Log "Testing read access on $Drive."
    try {
        Get-ChildItem "$Drive\" -ErrorAction Stop | Select-Object -First 5 | Out-String | ForEach-Object {
            if (-not [string]::IsNullOrWhiteSpace($_)) {
                Write-Log $_
            }
        }
    } catch {
        Fail-Step "Read test" "Could not read from $Drive. $($_.Exception.Message)"
    }

    if ($WriteTest) {
        Write-Log "Testing write access on $Drive."
        $TestPath = "$Drive\windows-smb-test-$env:COMPUTERNAME-$(Get-Date -Format yyyyMMddHHmmss)"
        try {
            New-Item -ItemType Directory -Path $TestPath -Force -ErrorAction Stop | Out-Null
            Remove-Item -Path $TestPath -Force -ErrorAction Stop
            Write-Log "Write test passed."
        } catch {
            Fail-Step "Write test" "Drive mapped and read worked, but write failed. $($_.Exception.Message)"
        }
    }
}

function Install-LogonTask {
    param(
        [string]$TaskName,
        [string]$ScriptPath
    )

    Write-Log "Installing logon scheduled task: $TaskName"

    $ActionArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" -ConfigPath `"$ConfigPath`" -Silent"
    $Action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $ActionArgs
    $Trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $Trigger.Delay = "PT30S"

    $Settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 15)

    $Principal = New-ScheduledTaskPrincipal `
        -UserId "$env:USERDOMAIN\$env:USERNAME" `
        -LogonType Interactive `
        -RunLevel Limited

    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue

    Register-ScheduledTask `
        -TaskName $TaskName `
        -Action $Action `
        -Trigger $Trigger `
        -Settings $Settings `
        -Principal $Principal `
        -Description "Silently remounts the configured SMB drive after this user logs on." `
        -Force | Out-Null

    Write-Log "Scheduled task installed: $TaskName"
}

function Verify-ScheduledTaskInstalled {
    param([string]$TaskName)

    try {
        $Task = Get-ScheduledTask -TaskName $TaskName -ErrorAction Stop
    } catch {
        Fail-Step "Scheduled task verification" "Scheduled task was expected but was not found: $TaskName"
    }

    if ($null -eq $Task) {
        Fail-Step "Scheduled task verification" "Scheduled task lookup returned null: $TaskName"
    }

    Write-Log "Scheduled task verified: $TaskName"
}

function Verify-InstallArtifacts {
    param(
        [string]$ConfigPath,
        [string]$AutoMountInstallPath
    )

    if (-not (Test-Path $ConfigPath)) {
        Fail-Step "Install verification" "Config file is missing: $ConfigPath"
    }

    if (-not (Test-Path $AutoMountInstallPath)) {
        Fail-Step "Install verification" "Installed AutoMount script is missing: $AutoMountInstallPath"
    }

    try {
        $ConfigCheck = Get-Content -Path $ConfigPath -Raw -ErrorAction Stop | ConvertFrom-Json
    } catch {
        Fail-Step "Install verification" "Config file exists but is not valid JSON: $ConfigPath. $($_.Exception.Message)"
    }

    if ([string]::IsNullOrWhiteSpace([string]$ConfigCheck.Server)) {
        Fail-Step "Install verification" "Config file is missing Server."
    }

    if ([string]::IsNullOrWhiteSpace([string]$ConfigCheck.ShareName)) {
        Fail-Step "Install verification" "Config file is missing ShareName."
    }

    if ([string]::IsNullOrWhiteSpace([string]$ConfigCheck.DriveLetter)) {
        Fail-Step "Install verification" "Config file is missing DriveLetter."
    }

    if ([string]::IsNullOrWhiteSpace([string]$ConfigCheck.RemotePath)) {
        Fail-Step "Install verification" "Config file is missing RemotePath."
    }

    Write-Log "Install artifacts verified."
}

function Verify-FinalMapping {
    param(
        [string]$Drive,
        [string]$RemotePath
    )

    Write-Log "Verifying final mapping state for $Drive -> $RemotePath"

    if (-not (Drive-Is-Usable $Drive)) {
        Fail-Step "Final mapping verification" "$Drive is not readable."
    }

    $UseResult = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Drive) -TimeoutSeconds 15

    foreach ($Line in (($UseResult.StdOut + "`n" + $UseResult.StdErr) -split "`r?`n")) {
        if (-not [string]::IsNullOrWhiteSpace($Line)) {
            Write-Log "final net use: $Line"
        }
    }

    if ($UseResult.TimedOut -or $UseResult.ExitCode -ne 0) {
        Fail-Step "Final mapping verification" "net use could not confirm the mapped drive." $UseResult
    }

    $Combined = "$($UseResult.StdOut)`n$($UseResult.StdErr)"
    if ($Combined -notmatch [regex]::Escape($RemotePath)) {
        Fail-Step "Final mapping verification" "net use output did not contain expected remote path: $RemotePath" $UseResult
    }

    Write-Log "Final mapping verified: $Drive -> $RemotePath"
}

Write-Host ""
Write-Host "=== SMB Drive Mapper Installer $ProjectVersion ===" -ForegroundColor Cyan
Write-Host ""

if (-not (Test-Path $AutoMountSourcePath)) {
    Fail-Step "Install files" "Missing automount script next to installer: $AutoMountSourcePath"
}

$DefaultDrive = Get-FreeDriveLetter

$Server = Read-Required "Server IP or hostname"
$ShareName = Read-Required "Share name"
$Username = Read-Required "SMB username"
$DriveInput = Read-WithDefault "Drive letter, blank = auto-pick" $DefaultDrive
$PortRaw = Read-WithDefault "SMB TCP port" "445"
$MaxSecondsRaw = Read-WithDefault "Max wait/retry window seconds" "300"
$IntervalSecondsRaw = Read-WithDefault "Retry every seconds" "5"
$InstallTask = [bool](Read-YesNo "Install auto-remount at Windows login" $true)
$WriteTest = [bool](Read-YesNo "Test write access after mounting" $true)
$PersistentMapping = $false

$Drive = Normalize-DriveLetter $DriveInput
if ($null -eq $Drive) {
    Fail-Step "Input validation" "Drive letter must look like Z or Z:. You entered: $DriveInput"
}

$Port = 0
if (-not [int]::TryParse($PortRaw, [ref]$Port) -or $Port -lt 1 -or $Port -gt 65535) {
    Fail-Step "Input validation" "Port must be 1-65535. You entered: $PortRaw"
}

$MaxSeconds = 0
if (-not [int]::TryParse($MaxSecondsRaw, [ref]$MaxSeconds) -or $MaxSeconds -lt 1 -or $MaxSeconds -gt 3600) {
    Fail-Step "Input validation" "Max wait must be 1-3600 seconds. You entered: $MaxSecondsRaw"
}

$IntervalSeconds = 0
if (-not [int]::TryParse($IntervalSecondsRaw, [ref]$IntervalSeconds) -or $IntervalSeconds -lt 1 -or $IntervalSeconds -gt 300) {
    Fail-Step "Input validation" "Retry seconds must be 1-300. You entered: $IntervalSecondsRaw"
}

$Used = Get-UsedDriveLetters
$LetterOnly = $Drive.Substring(0,1)
if ($Used.ContainsKey($LetterOnly)) {
    $Remove = Read-YesNo "Drive $Drive appears to be in use. Delete existing network mapping for this drive if present" $false
    if (-not $Remove) {
        Fail-Step "Drive letter check" "Drive $Drive is already in use. Pick another letter or uninstall the old mapping first."
    }
}

$RemotePath = "\\$Server\$ShareName"
$TaskName = New-SafeTaskName -ShareName $ShareName -Drive $Drive

Write-Host ""
Write-Host "Install plan:" -ForegroundColor Cyan
Write-Host "  Drive:          $Drive"
Write-Host "  Remote path:    $RemotePath"
Write-Host "  Server:         $Server"
Write-Host "  Port:           $Port"
Write-Host "  Retry window:   $MaxSeconds seconds"
Write-Host "  Retry interval: $IntervalSeconds seconds"
Write-Host "  Windows persist:$PersistentMapping"
Write-Host "  Remount method: Scheduled task"
Write-Host "  Scheduled task: $InstallTask"
Write-Host "  Install dir:    $InstallDir"
Write-Host ""

if (-not (Read-YesNo "Proceed with install/update" $true)) {
    Write-Host "Cancelled."
    Pause-And-Exit 0
}

New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
Copy-Item -Path $AutoMountSourcePath -Destination $AutoMountInstallPath -Force
Write-Log "AutoMount script installed: $AutoMountInstallPath"

Save-SmbCredential -Server $Server -Username $Username

$Config = [PSCustomObject]@{
    ProjectName = $ProjectName
    ProjectVersion = $ProjectVersion
    ConfigSchemaVersion = $ConfigSchemaVersion
    Server = $Server
    ShareName = $ShareName
    Username = $Username
    DriveLetter = $Drive
    Port = $Port
    MaxSeconds = $MaxSeconds
    IntervalSeconds = $IntervalSeconds
    Persistent = $PersistentMapping
    TaskName = $TaskName
    InstallDir = $InstallDir
    ConfigPath = $ConfigPath
    InstalledScriptPath = $AutoMountInstallPath
    RemotePath = $RemotePath
    WriteTest = $WriteTest
}

$Config | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding UTF8
Write-Log "Config saved: $ConfigPath"

Write-Log "Testing TCP reachability for ${Server}:$Port."
if (-not (Test-TcpPort -Server $Server -Port $Port -TimeoutMs 5000)) {
    Write-Log "TCP test failed for ${Server}:$Port. Continuing because automount can retry later."
} else {
    Write-Log "TCP reachable: ${Server}:$Port"
}

Verify-InstallArtifacts `
    -ConfigPath $ConfigPath `
    -AutoMountInstallPath $AutoMountInstallPath

if ($InstallTask) {
    Install-LogonTask -TaskName $TaskName -ScriptPath $AutoMountInstallPath
    Verify-ScheduledTaskInstalled -TaskName $TaskName
} else {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Log "Scheduled task not installed by user choice."
}

Remove-StaleMapping -Drive $Drive -RemotePath $RemotePath

Invoke-AutoMountNow `
    -ScriptPath $AutoMountInstallPath `
    -ConfigPath $ConfigPath `
    -Drive $Drive `
    -MaxSeconds $MaxSeconds

Test-MappedDrive -Drive $Drive -WriteTest $WriteTest

Verify-FinalMapping `
    -Drive $Drive `
    -RemotePath $RemotePath

Write-Host ""
Write-Host "SUCCESS" -ForegroundColor Green
Write-Host "Credential saved and accepted by installer"
Write-Host "Drive mapped and verified: $Drive -> $RemotePath"
Write-Host "Read test passed"
if ($WriteTest) {
    Write-Host "Write test passed"
}
Write-Host "Config verified: $ConfigPath"
Write-Host "AutoMount installed and verified: $AutoMountInstallPath"
if ($InstallTask) {
    Write-Host "Scheduled task created and verified: $TaskName"
} else {
    Write-Host "Scheduled task not installed by user choice"
}
Write-Host "Install log: $InstallLogPath"
Write-Host "AutoMount log: $(Join-Path $InstallDir 'automount.log')"
Write-Host ""
Write-Host "Current mapping state:" -ForegroundColor Yellow
$FinalUseResult = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Drive) -TimeoutSeconds 15
Write-Host $FinalUseResult.StdOut
Write-Host $FinalUseResult.StdErr

Pause-And-Exit 0
