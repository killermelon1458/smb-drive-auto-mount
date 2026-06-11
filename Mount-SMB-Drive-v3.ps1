# Mount-SMB-Drive-v3.ps1
# Fresh SMB mapped-drive installer for Windows.
# What this does:
#   1. Saves SMB credentials for the specified server.
#   2. Maps the drive immediately for the current logged-in user.
#   3. Installs a hidden logon scheduled task that retries mapping in the background.
#   4. Creates a matching per-install uninstaller in the install folder.
#
# Run in normal PowerShell as the target Windows user, not as Administrator.

param(
    [switch]$Auto,
    [string]$InstallDir
)

$ErrorActionPreference = "Stop"

$ThisScriptPath = if ($PSCommandPath) { $PSCommandPath } else { $MyInvocation.MyCommand.Path }
if ([string]::IsNullOrWhiteSpace($ThisScriptPath)) {
    Write-Host "FAILED: This script must be saved as a .ps1 file before running." -ForegroundColor Red
    Write-Host "Press any key to exit..." -ForegroundColor Cyan
    [void][System.Console]::ReadKey($true)
    exit 1
}

function Pause-And-Exit {
    param([int]$Code = 0)

    if (-not $Auto) {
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

    if (-not [string]::IsNullOrWhiteSpace($script:LogPath)) {
        $LogFolder = Split-Path -Parent $script:LogPath
        if (-not (Test-Path $LogFolder)) {
            New-Item -ItemType Directory -Path $LogFolder -Force | Out-Null
        }
        Add-Content -Path $script:LogPath -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $Message"
    }

    if (-not $Auto) {
        Write-Host $Message
    }
}

function Fail-Step {
    param(
        [string]$Step,
        [string]$Message,
        [object]$Details = $null
    )

    Write-Log "FAILED: $Step - $Message"

    if (-not $Auto) {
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
    }

    Pause-And-Exit 1
}

trap {
    $Msg = $_.Exception.Message
    Write-Log "UNHANDLED SCRIPT ERROR: $Msg"
    Write-Log "Full error: $($_ | Out-String)"

    if (-not $Auto) {
        Write-Host ""
        Write-Host "UNHANDLED SCRIPT ERROR:" -ForegroundColor Red
        Write-Host $Msg -ForegroundColor Red
        Write-Host ""
        Write-Host "Full error:" -ForegroundColor Yellow
        $_ | Format-List * -Force | Out-String | Write-Host
    }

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

function New-SafeId {
    param(
        [string]$Drive,
        [string]$Server,
        [string]$ShareName
    )

    $Raw = "$($Drive.TrimEnd(':'))`_$Server`_$ShareName"
    $Safe = [regex]::Replace($Raw, "[^A-Za-z0-9_-]", "_")
    if ($Safe.Length -gt 80) {
        $Safe = $Safe.Substring(0,80)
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
                $DisplayCommand = $DisplayCommand.Replace($Secret, '********')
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
                StdOut = ''
                StdErr = "Timed out after $TimeoutSeconds seconds."
                Command = $DisplayCommand
            }
        }

        $StdOut = $Process.StandardOutput.ReadToEnd()
        $StdErr = $Process.StandardError.ReadToEnd()
        try { $Process.WaitForExit() } catch {}
        try { $Process.Refresh() } catch {}

        $ExitCode = $Process.ExitCode
        if ($null -eq $ExitCode) { $ExitCode = 0 }

        return [PSCustomObject]@{
            TimedOut = $false
            ExitCode = $ExitCode
            StdOut = $StdOut
            StdErr = $StdErr
            Command = $DisplayCommand
        }
    } catch {
        $ArgumentText = Join-CommandArguments -Arguments $Arguments
        $DisplayCommand = "$FilePath $ArgumentText"
        foreach ($Secret in $Redact) {
            if (-not [string]::IsNullOrEmpty($Secret)) {
                $DisplayCommand = $DisplayCommand.Replace($Secret, '********')
            }
        }

        return [PSCustomObject]@{
            TimedOut = $false
            ExitCode = 9998
            StdOut = ''
            StdErr = $_.Exception.Message
            Command = $DisplayCommand
        }
    }
}

function Wait-ForServer {
    param(
        [string]$Server,
        [int]$Port,
        [int]$MaxWaitSeconds,
        [int]$RetrySeconds
    )

    $Start = Get-Date
    while ($true) {
        if (Test-TcpPort -Server $Server -Port $Port -TimeoutMs 5000) {
            Write-Log "Server reachable: ${Server}:$Port"
            return $true
        }

        $Elapsed = [int]((Get-Date) - $Start).TotalSeconds
        if ($Elapsed -ge $MaxWaitSeconds) {
            Write-Log "Server not reachable after $MaxWaitSeconds seconds: ${Server}:$Port"
            return $false
        }

        Write-Log "Waiting for ${Server}:$Port... elapsed ${Elapsed}s / ${MaxWaitSeconds}s"
        Start-Sleep -Seconds $RetrySeconds
    }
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
        # Deleting a non-existent credential is normal, so ignore its result.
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
        [string]$Share
    )

    Write-Log "Removing stale mappings for $Drive and $Share if present."

    # These delete operations are intentionally best-effort. "Network connection could not be found" is not an error here.
    $DeleteDrive = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Drive, "/delete", "/y") -TimeoutSeconds 15
    if ($DeleteDrive.TimedOut) {
        Fail-Step "Delete stale drive mapping" "Deleting old mapping for $Drive timed out." $DeleteDrive
    }

    $DeleteShare = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Share, "/delete", "/y") -TimeoutSeconds 15
    if ($DeleteShare.TimedOut) {
        Fail-Step "Delete stale SMB session" "Deleting old SMB session for $Share timed out." $DeleteShare
    }

    try {
        Get-SmbMapping -ErrorAction SilentlyContinue | Where-Object {
            $_.LocalPath -eq $Drive -or $_.RemotePath -eq $Share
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

function Mount-Share {
    param(
        [string]$Drive,
        [string]$Share,
        [int]$Port
    )

    Write-Log "Mapping $Drive to $Share."

    if ($Port -eq 445) {
        $Result = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Drive, $Share, "/persistent:no") -TimeoutSeconds 60
    } else {
        $Result = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use", $Drive, $Share, "/persistent:no", "/TCPPORT:$Port") -TimeoutSeconds 60
    }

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

    Write-Log "Mapped successfully: $Drive -> $Share"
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

function Write-HiddenLauncher {
    param(
        [string]$LauncherPath,
        [string]$InstalledScriptPath,
        [string]$InstallDir
    )

    $Vbs = @"
Set shell = CreateObject("WScript.Shell")
shell.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -File ""$InstalledScriptPath"" -Auto -InstallDir ""$InstallDir""", 0, True
"@

    Set-Content -Path $LauncherPath -Value $Vbs -Encoding ASCII
}

function Install-LogonTask {
    param(
        [string]$TaskName,
        [string]$LauncherPath
    )

    Write-Log "Installing hidden logon scheduled task: $TaskName"

    $Action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument "`"$LauncherPath`""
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
        -Description "Silently remounts a configured SMB drive after this user logs on." `
        -Force | Out-Null

    Write-Log "Scheduled task installed: $TaskName"
}

function Write-Uninstaller {
    param(
        [string]$UninstallPath,
        [string]$Drive,
        [string]$Share,
        [string]$Server,
        [string]$TaskName,
        [string]$InstallDir
    )

    $Content = @"
# Uninstall-SMB-Drive.ps1
# Auto-generated uninstaller for this SMB drive install.
# Run in normal PowerShell as the same Windows user.

`$ErrorActionPreference = "Continue"

function Pause-And-Exit {
    param([int]`$Code = 0)
    Write-Host ""
    Write-Host "Press any key to exit..." -ForegroundColor Cyan
    try { [void][System.Console]::ReadKey(`$true) } catch { Read-Host "Press Enter to exit" }
    exit `$Code
}

`$Drive = "$Drive"
`$Share = "$Share"
`$Server = "$Server"
`$TaskName = "$TaskName"
`$InstallDir = "$InstallDir"

Write-Host ""
Write-Host "=== SMB Drive Uninstaller ===" -ForegroundColor Cyan
Write-Host "Drive:  `$Drive"
Write-Host "Share:  `$Share"
Write-Host "Server: `$Server"
Write-Host "Task:   `$TaskName"
Write-Host ""

`$Confirm = Read-Host "Type YES to remove this SMB drive install"
if (`$Confirm -ne "YES") {
    Write-Host "Cancelled."
    Pause-And-Exit 0
}

Write-Host "Removing scheduled task..."
Unregister-ScheduledTask -TaskName `$TaskName -Confirm:`$false -ErrorAction SilentlyContinue

Write-Host "Deleting mapped drive..."
& net.exe use `$Drive /delete /y 2>`$null

Write-Host "Deleting direct SMB session..."
& net.exe use `$Share /delete /y 2>`$null

Write-Host "Removing SMB mapping if visible through PowerShell..."
try {
    Get-SmbMapping -ErrorAction SilentlyContinue | Where-Object {
        `$_.LocalPath -eq `$Drive -or `$_.RemotePath -eq `$Share
    } | ForEach-Object {
        Remove-SmbMapping -LocalPath `$_.LocalPath -Force -UpdateProfile -ErrorAction SilentlyContinue
    }
} catch {}

Write-Host "Removing persistent drive registry entry..."
`$Letter = `$Drive.Substring(0,1)
`$RegPath = "HKCU:\Network\`$Letter"
if (Test-Path `$RegPath) {
    Remove-Item `$RegPath -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "Removing saved credentials..."
& cmdkey.exe /delete:`$Server 2>`$null
& cmdkey.exe /delete:"MicrosoftAccount\`$Server" 2>`$null
& cmdkey.exe /delete:"TERMSRV/`$Server" 2>`$null
& cmdkey.exe /delete:"cifs/`$Server" 2>`$null

Write-Host "Setting future net use mappings to non-persistent by default..."
& net.exe use /persistent:no | Out-Null

Write-Host "Removing install folder..."
if (Test-Path `$InstallDir) {
    Remove-Item `$InstallDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "Restarting Explorer to clear stale drive icons..."
try {
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Process explorer.exe
} catch {}

Write-Host ""
Write-Host "Final net use output:" -ForegroundColor Yellow
& net.exe use

Write-Host ""
Write-Host "Uninstall complete." -ForegroundColor Green
Pause-And-Exit 0
"@

    Set-Content -Path $UninstallPath -Value $Content -Encoding UTF8
}

function Load-Config {
    param([string]$Dir)

    $ConfigPath = Join-Path $Dir "config.json"
    if (-not (Test-Path $ConfigPath)) {
        Fail-Step "Load config" "Auto mode failed because config is missing: $ConfigPath"
    }
    return Get-Content $ConfigPath -Raw | ConvertFrom-Json
}

function Install-Fresh {
    Write-Host ""
    Write-Host "=== Fresh SMB Drive Installer ===" -ForegroundColor Cyan
    Write-Host ""

    $DefaultDrive = Get-FreeDriveLetter

    $Server = Read-Required "Server IP or hostname"
    $ShareName = Read-Required "Share name"
    $Username = Read-Required "SMB username"
    $DriveInput = Read-WithDefault "Drive letter, blank = auto-pick" $DefaultDrive
    $PortRaw = Read-WithDefault "SMB TCP port" "445"
    $MaxWaitRaw = Read-WithDefault "Max wait/retry window seconds" "300"
    $RetryRaw = Read-WithDefault "Retry every seconds" "5"
    $WriteTest = Read-YesNo "Test write access after mounting" $true
    $InstallTask = Read-YesNo "Install hidden auto-remount at Windows login" $true

    $Drive = Normalize-DriveLetter $DriveInput
    if ($null -eq $Drive) {
        Fail-Step "Input validation" "Drive letter must look like Z or Z:. You entered: $DriveInput"
    }

    $Port = 0
    if (-not [int]::TryParse($PortRaw, [ref]$Port) -or $Port -lt 1 -or $Port -gt 65535) {
        Fail-Step "Input validation" "Port must be 1-65535. You entered: $PortRaw"
    }

    $MaxWaitSeconds = 0
    if (-not [int]::TryParse($MaxWaitRaw, [ref]$MaxWaitSeconds) -or $MaxWaitSeconds -lt 1 -or $MaxWaitSeconds -gt 3600) {
        Fail-Step "Input validation" "Max wait must be 1-3600 seconds. You entered: $MaxWaitRaw"
    }

    $RetrySeconds = 0
    if (-not [int]::TryParse($RetryRaw, [ref]$RetrySeconds) -or $RetrySeconds -lt 1 -or $RetrySeconds -gt 300) {
        Fail-Step "Input validation" "Retry seconds must be 1-300. You entered: $RetryRaw"
    }

    $Used = Get-UsedDriveLetters
    $LetterOnly = $Drive.Substring(0,1)
    if ($Used.ContainsKey($LetterOnly)) {
        $Remove = Read-YesNo "Drive $Drive appears to be in use. Delete existing network mapping for this drive if present" $false
        if (-not $Remove) {
            Fail-Step "Drive letter check" "Drive $Drive is already in use. Pick another letter or uninstall the old mapping first."
        }
    }

    $Share = "\\$Server\$ShareName"
    $InstallId = New-SafeId -Drive $Drive -Server $Server -ShareName $ShareName
    $InstallBase = Join-Path $env:APPDATA "ReliableSMBMount"
    $NewInstallDir = Join-Path $InstallBase $InstallId
    $InstalledScript = Join-Path $NewInstallDir "Mount-SMB-Drive.ps1"
    $LauncherPath = Join-Path $NewInstallDir "Run-Hidden.vbs"
    $ConfigPath = Join-Path $NewInstallDir "config.json"
    $UninstallPath = Join-Path $NewInstallDir "Uninstall-SMB-Drive.ps1"
    $TaskName = "ReliableSMBMount_$InstallId"

    $script:LogPath = Join-Path $NewInstallDir "mount.log"

    Write-Host ""
    Write-Host "Install plan:" -ForegroundColor Cyan
    Write-Host "  Drive:       $Drive"
    Write-Host "  Share:       $Share"
    Write-Host "  Server:      $Server"
    Write-Host "  Port:        $Port"
    Write-Host "  Retry window:$MaxWaitSeconds seconds"
    Write-Host "  Task:        $TaskName"
    Write-Host "  Install dir: $NewInstallDir"
    Write-Host ""

    if (-not (Read-YesNo "Proceed with fresh install" $true)) {
        Write-Host "Cancelled."
        Pause-And-Exit 0
    }

    New-Item -ItemType Directory -Path $NewInstallDir -Force | Out-Null
    Copy-Item -Path $ThisScriptPath -Destination $InstalledScript -Force

    Save-SmbCredential -Server $Server -Username $Username

    $Config = [PSCustomObject]@{
        Server = $Server
        ShareName = $ShareName
        Username = $Username
        Drive = $Drive
        Port = $Port
        MaxWaitSeconds = $MaxWaitSeconds
        RetrySeconds = $RetrySeconds
        WriteTest = $WriteTest
        InstallDir = $NewInstallDir
        InstalledScript = $InstalledScript
        LauncherPath = $LauncherPath
        TaskName = $TaskName
        UninstallPath = $UninstallPath
    }

    $Config | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding UTF8
    Write-Log "Config saved: $ConfigPath"

    Write-HiddenLauncher -LauncherPath $LauncherPath -InstalledScriptPath $InstalledScript -InstallDir $NewInstallDir
    Write-Uninstaller -UninstallPath $UninstallPath -Drive $Drive -Share $Share -Server $Server -TaskName $TaskName -InstallDir $NewInstallDir

    if ($InstallTask) {
        Install-LogonTask -TaskName $TaskName -LauncherPath $LauncherPath
    }

    return $Config
}

function Run-MountFromConfig {
    param([object]$Config)

    $Share = "\\$($Config.Server)\$($Config.ShareName)"
    $script:LogPath = Join-Path $Config.InstallDir "mount.log"

    Write-Log "----- Mount attempt started -----"
    Write-Log "Target: $($Config.Drive) -> $Share"
    Write-Log "Server: $($Config.Server):$($Config.Port)"

    $Ready = Wait-ForServer `
        -Server $Config.Server `
        -Port ([int]$Config.Port) `
        -MaxWaitSeconds ([int]$Config.MaxWaitSeconds) `
        -RetrySeconds ([int]$Config.RetrySeconds)

    if (-not $Ready) {
        Fail-Step "Wait for server" "Server was unavailable during the retry window. No broken persistent Windows mapping was created."
    }

    Remove-StaleMapping -Drive $Config.Drive -Share $Share
    Mount-Share -Drive $Config.Drive -Share $Share -Port ([int]$Config.Port)
    Test-MappedDrive -Drive $Config.Drive -WriteTest ([bool]$Config.WriteTest)

    Write-Log "SUCCESS: $($Config.Drive) -> $Share"

    if (-not $Auto) {
        Write-Host ""
        Write-Host "SUCCESS" -ForegroundColor Green
        Write-Host "Mapped: $($Config.Drive) -> $Share"
        Write-Host "Install folder: $($Config.InstallDir)"
        Write-Host "Uninstaller: $($Config.UninstallPath)"
        Write-Host "Log file: $script:LogPath"
        Write-Host ""
        Write-Host "Current mappings:" -ForegroundColor Yellow
        $UseResult = Invoke-NativeSafe -FilePath "net.exe" -Arguments @("use") -TimeoutSeconds 15
        Write-Host $UseResult.StdOut
        Write-Host $UseResult.StdErr
    }
}

if ($Auto) {
    if ([string]::IsNullOrWhiteSpace($InstallDir)) {
        $InstallDir = Split-Path -Parent $ThisScriptPath
    }
    $script:LogPath = Join-Path $InstallDir "mount.log"
    $Config = Load-Config -Dir $InstallDir
    Run-MountFromConfig -Config $Config
    exit 0
} else {
    $Config = Install-Fresh
    Run-MountFromConfig -Config $Config
    Pause-And-Exit 0
}
