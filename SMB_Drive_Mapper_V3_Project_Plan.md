# SMB Drive Mapper V3 Project Plan

## 1. Project Goal

The goal of this project is to provide a portable Windows SMB drive-mapping toolset that can reliably mount a network/Samba share as a Windows drive letter, automatically remount it after login, and cleanly remove everything it created.

The intended use case is a Windows machine connecting to a Samba/SMB share hosted on a Linux server, possibly over a delayed network path such as Tailscale. The solution must handle the fact that the network or Tailscale may not be ready immediately after Windows login.

The final project should have three main scripts:

```text
Install-SMB-Drive-v3.ps1
AutoMount-SMB-Drive-v3.ps1
Uninstall-SMB-Drive-v3.ps1
```

The installer is the main user-facing script. It collects configuration, stores credentials, installs the automount script, creates the scheduled task, performs an initial mount, and verifies read/write access.

The automount script is the hidden scheduled-task script. It must be fully non-interactive, retry until the server is reachable, mount the drive, log what happened, and then exit.

The uninstaller removes the mapped drive, persistent automount behavior, scheduled task, installed helper script, saved credentials, logs if desired, and any registry entries created by Windows for reconnecting the drive.

---

## 2. Design Principles

### 2.1 Installer is interactive

The installer may ask the user for:

```text
Server IP or hostname
Share name
Drive letter
SMB username
SMB password
Port
Whether to persist/remount at login
Retry timeout
Retry interval
Whether to test write access
```

The installer should keep the terminal open at the end with:

```text
Press any key to exit...
```

This makes errors visible when run by double-clicking or from a terminal.

### 2.2 Automount script is non-interactive

The automount script must never ask for input.

It must not use:

```powershell
Read-Host
Get-Credential
[Parameter(Mandatory = $true)]
Press any key to exit
```

If required arguments are missing, it must log the error and exit.

This prevents Task Scheduler from showing a hidden script as permanently “Running” because it is waiting for invisible input.

### 2.3 Uninstaller is interactive

The uninstaller may ask the user what drive/share to remove and confirm before deleting anything.

The uninstaller should also keep the terminal open at the end with:

```text
Press any key to exit...
```

### 2.4 No hardcoded server-specific defaults

The scripts should be portable. They must not assume any server specific values.
There may be examples, but the scripts should accept user input or command-line parameters.

### 2.5 Idempotent and safe

Running the installer more than once should not break the setup. It should be able to update an existing install. If different values like Retry timeout or Retry interval they get updates

Running the uninstaller should remove the project’s installed items without deleting unrelated local disks or unrelated user files.

### 2.6 Good logging

The hidden automount script must write logs to a predictable location:

```text
%LOCALAPPDATA%\SMBDriveMapper\automount.log
```

The installer and uninstaller may also log to:

```text
%LOCALAPPDATA%\SMBDriveMapper\install.log
%LOCALAPPDATA%\SMBDriveMapper\uninstall.log
```

The log should include timestamps, target server, share, drive letter, retry attempts, TCP reachability, `net use` results, success, and failure reasons.

---

## 3. Final File Layout

The installer should create an application folder under the current user profile, for example:

```text
%LOCALAPPDATA%\SMBDriveMapper
```

Recommended installed layout:

```text
%LOCALAPPDATA%\SMBDriveMapper\
    AutoMount-SMB-Drive-v3.ps1
    config.json
    automount.log
    install.log
    uninstall.log
```

The repo/source folder may contain:

```text
smb_installer\
    Install-SMB-Drive-v3.ps1
    AutoMount-SMB-Drive-v3.ps1
    Uninstall-SMB-Drive-v3.ps1
    PLAN.md
    README.md
```

The installer should copy `AutoMount-SMB-Drive-v3.ps1` into:

```text
%LOCALAPPDATA%\SMBDriveMapper\AutoMount-SMB-Drive-v3.ps1
```

The scheduled task should run the installed copy, not the development/repo copy.

---

## 4. Configuration

The installer should write a configuration file:

```text
%LOCALAPPDATA%\SMBDriveMapper\config.json
```

Example:

```json
{
  "Version": "3",
  "Server": "10.31.1.142",
  "ShareName": "12TB",
  "DriveLetter": "Z:",
  "Port": 445,
  "MaxSeconds": 180,
  "IntervalSeconds": 2,
  "Persistent": true,
  "TaskName": "SMB AutoMount 12TB",
  "InstalledScriptPath": "C:\\Users\\USERNAME\\AppData\\Local\\SMBDriveMapper\\AutoMount-SMB-Drive-v3.ps1",
  "RemotePath": "\\\\10.31.1.142\\12TB"
}
```

The config file should not contain the SMB password.

The SMB password should only be stored in Windows Credential Manager through `cmdkey`.

---

## 5. Credential Handling

### 5.1 Credential storage

The installer should ask for the SMB password using:

```powershell
Read-Host "Password" -AsSecureString
```

The installer should store credentials using:

```powershell
cmdkey /add:<server> /user:<username> /pass:<password>
```

Example:

```powershell
cmdkey /add:10.31.1.142 /user:nathan /pass:<password>
```

The automount script should not know the password. It should rely on Windows Credential Manager.

### 5.2 Password redaction

No script should print the password in normal output, error output, logs, or failure details.

Any command display that includes `/pass:<password>` must redact the password:

```text
/pass:********
```

### 5.3 Credential cleanup

The uninstaller should remove possible credential targets:

```text
<server>
MicrosoftAccount\<server>
TERMSRV/<server>
cifs/<server>
<server>\<share>
cifs/<server>/<share>
```

Example:

```powershell
cmdkey /delete:10.31.1.142
cmdkey /delete:"MicrosoftAccount\10.31.1.142"
cmdkey /delete:"TERMSRV/10.31.1.142"
cmdkey /delete:"cifs/10.31.1.142"
cmdkey /delete:"10.31.1.142\12TB"
cmdkey /delete:"cifs/10.31.1.142/12TB"
```

Missing credential entries should not be treated as fatal errors.

---

## 6. Install Script Responsibilities

The main installer should be:

```text
Install-SMB-Drive-v3.ps1
```

It should perform these steps.

### 6.1 Startup

Display:

```text
=== SMB Drive Mapper V3 Installer ===
```

Show what the installer does:

```text
- Saves SMB credentials
- Installs the automount helper script
- Creates/updates a scheduled task
- Mounts the drive now
- Verifies read/write access
```

### 6.2 Collect input

Prompt for:

```text
Server IP or hostname
Share name
SMB username
SMB password
Drive letter
SMB TCP port
Max retry time in seconds
Retry interval in seconds
Whether to reconnect at logon
Whether to test write access
```

Recommended defaults:

```text
Port: 445
Drive letter: auto-pick highest available, usually Z:
MaxSeconds: 180
IntervalSeconds: 2
Reconnect at logon: yes
Test write access: yes
```

The installer should validate:

```text
Server is not blank
ShareName is not blank
Username is not blank
DriveLetter is A-Z or A-Z:
Port is 1-65535
MaxSeconds is reasonable, for example 1-3600
IntervalSeconds is reasonable, for example 1-300
```

### 6.3 Normalize values

The installer should normalize:

```text
Z -> Z:
z -> Z:
\\server\share formatting
```

The remote path should be built as:

```powershell
$RemotePath = "\\$Server\$ShareName"
```

### 6.4 Create install directory

Create:

```powershell
$InstallDir = Join-Path $env:LOCALAPPDATA "SMBDriveMapper"
```

Then:

```powershell
New-Item -ItemType Directory -Path $InstallDir -Force
```

### 6.5 Copy automount script

Copy the automount helper into the install directory:

```text
%LOCALAPPDATA%\SMBDriveMapper\AutoMount-SMB-Drive-v3.ps1
```

If the installer and automount script are in the same repo folder, the installer can locate it with:

```powershell
$SourceAutoMount = Join-Path $PSScriptRoot "AutoMount-SMB-Drive-v3.ps1"
```

Then copy:

```powershell
Copy-Item $SourceAutoMount $InstalledAutoMount -Force
```

If the automount script is embedded inside the installer as a here-string, the installer can write it directly with:

```powershell
Set-Content -Path $InstalledAutoMount -Value $AutoMountScriptText -Encoding UTF8
```

The separate-file approach is simpler to maintain.

### 6.6 Save config

Write `config.json` to:

```text
%LOCALAPPDATA%\SMBDriveMapper\config.json
```

The config should include all non-secret install details.

### 6.7 Save credentials

Before adding new credentials, delete old credentials for the same server:

```powershell
cmdkey /delete:$Server
```

Then add the new credential:

```powershell
cmdkey /add:$Server /user:$Username /pass:$PlainPassword
```

Treat this as success if either:

```text
ExitCode is 0
```

or output contains:

```text
Credential added successfully
```

Never log or print the password.

### 6.8 Test TCP connectivity

The installer should test the server’s SMB port:

```text
<server>:445
```

Use a custom TCP client timeout instead of relying only on `Test-NetConnection`, because `Test-NetConnection` can be slow or verbose.

If TCP fails during installation, the installer should warn the user but may still allow installation. This is useful if the server is temporarily offline or Tailscale is not connected.

Recommended behavior:

```text
TCP test failed.
Continue installing anyway? [y/N]
```

### 6.9 Remove conflicting mapping

Before mapping, check if the requested drive letter is already mapped.

If the drive is mapped to the same share, continue.

If the drive is mapped to a different target, ask whether to remove it.

Use:

```powershell
net use Z: /delete /y
```

Also remove direct session if needed:

```powershell
net use \\server\share /delete /y
```

### 6.10 Mount now

The installer should mount the drive immediately using saved credentials:

```powershell
net use Z: \\server\share /persistent:yes
```

or:

```powershell
net use Z: \\server\share /persistent:no
```

depending on the selected setting.

Since credentials were already saved with `cmdkey`, the installer should not need to pass username/password to `net use`.

### 6.11 Verify mount

Verify:

```powershell
Test-Path "Z:\"
```

Then perform a read test:

```powershell
Get-ChildItem "Z:\" | Select-Object -First 10
```

If selected, perform a write test:

```powershell
New-Item -ItemType Directory -Path "Z:\windows-smb-test-<computer>-<timestamp>"
Remove-Item -Path "Z:\windows-smb-test-<computer>-<timestamp>"
```

### 6.12 Install scheduled task

Create or replace the scheduled task.

Recommended task name:

```text
SMBDriveMapper-<DriveLetter>-<ShareName>
```

Example:

```text
SMBDriveMapper-Z-12TB
```

Task action should run:

```text
powershell.exe
```

With arguments:

```text
-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "<installed automount script>" -Server "<server>" -ShareName "<share>" -DriveLetter "<drive>" -Port 445 -MaxSeconds 180 -IntervalSeconds 2 -Persistent -Silent
```

Example:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\Users\Malac\AppData\Local\SMBDriveMapper\AutoMount-SMB-Drive-v3.ps1" -Server "10.31.1.142" -ShareName "12TB" -DriveLetter "Z" -Port 445 -MaxSeconds 180 -IntervalSeconds 2 -Persistent -Silent
```

The scheduled task should use:

```powershell
New-ScheduledTaskTrigger -AtLogOn
```

Task settings should include:

```powershell
-AllowStartIfOnBatteries
-DontStopIfGoingOnBatteries
-StartWhenAvailable
-MultipleInstances IgnoreNew
-ExecutionTimeLimit (New-TimeSpan -Minutes 5)
```

Principal should be the current user, least privilege:

```powershell
New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel LeastPrivilege
```

`LogonType Interactive` is important because mapped drives are per-user interactive-session resources.

### 6.13 Final output

At the end, show:

```text
Installed successfully.
Drive: Z:
Remote: \\server\share
Task: SMBDriveMapper-Z-12TB
Config: %LOCALAPPDATA%\SMBDriveMapper\config.json
Log: %LOCALAPPDATA%\SMBDriveMapper\automount.log
```

Then:

```text
Press any key to exit...
```

---

## 7. Automount Script Responsibilities

The automount script should be:

```text
AutoMount-SMB-Drive-v3.ps1
```

This is the script used by Task Scheduler.

### 7.1 Parameters

The script should accept:

```powershell
param(
    [string]$Server = "",
    [string]$ShareName = "",
    [string]$DriveLetter = "",
    [int]$Port = 445,
    [int]$MaxSeconds = 180,
    [int]$IntervalSeconds = 2,
    [switch]$Persistent,
    [switch]$Silent
)
```

Do not use mandatory parameters. Mandatory parameters can cause hidden Task Scheduler runs to hang if an argument is missing.

### 7.2 Missing-argument behavior

If any required parameter is missing, log the failure and exit:

```text
FAILED: Missing required argument: -Server
FAILED: Missing required argument: -ShareName
FAILED: Missing required argument: -DriveLetter
```

The script must not prompt.

### 7.3 Logging

Log to:

```text
%LOCALAPPDATA%\SMBDriveMapper\automount.log
```

If `-Silent` is not provided, also print log lines to the terminal. This makes manual testing easy.

If `-Silent` is provided, only log to file.

### 7.4 Retry behavior

The script should:

1. Start immediately.
2. Test TCP reachability to `<server>:<port>`.
3. If reachable, try to map the drive.
4. If mapping fails, wait `IntervalSeconds`.
5. Retry until `MaxSeconds` expires.
6. Exit `0` on success.
7. Exit `1` on failure.

Recommended values:

```text
MaxSeconds: 180
IntervalSeconds: 2
```

This gives fast mounting when the server is ready, but still tolerates slow startup from Tailscale or Wi-Fi.

### 7.5 TCP test

Use a short TCP timeout, around 1500 ms.

This avoids long hangs per attempt.

### 7.6 Mapping behavior

Build:

```powershell
$Share = "\\$Server\$ShareName"
```

If the drive is already mapped to the correct target and accessible, exit success.

If the drive is mapped to a different target, remove that mapping:

```powershell
net use Z: /delete /y
```

Then map:

```powershell
net use Z: \\server\share /persistent:yes
```

or:

```powershell
net use Z: \\server\share /persistent:no
```

### 7.7 Exit behavior

The automount script must always exit.

It must never wait for:

```text
Press any key
Read-Host
Get-Credential
Mandatory parameter prompts
```

Task Scheduler should never show it as running forever.

---

## 8. Uninstall Script Responsibilities

The uninstaller should be:

```text
Uninstall-SMB-Drive-v3.ps1
```

The uninstaller removes everything created by the installer.

### 8.1 Startup

Display:

```text
=== SMB Drive Mapper V3 Uninstaller ===
```

Show current mappings:

```powershell
net use
Get-SmbMapping
```

### 8.2 Determine target

The uninstaller can read:

```text
%LOCALAPPDATA%\SMBDriveMapper\config.json
```

If the config exists, use it as the default uninstall target.

Prompt:

```text
Use detected install?
Drive: Z:
Remote: \\server\share
Task: SMBDriveMapper-Z-12TB
[y/N]
```

If config does not exist, ask manually for:

```text
Drive letter
Remote SMB path
Server/IP/hostname
Task name
```

### 8.3 Confirmation

Require explicit confirmation:

```text
Proceed? Type YES to remove:
```

Do not delete anything unless the user types:

```text
YES
```

### 8.4 Remove scheduled task

Remove the scheduled task created by the installer:

```powershell
Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
```

Missing task should not be fatal.

### 8.5 Remove mapped drive

Remove the mapped drive:

```powershell
net use Z: /delete /y
```

Remove the direct SMB session:

```powershell
net use \\server\share /delete /y
```

Remove PowerShell SMB mapping if visible:

```powershell
Get-SmbMapping
Remove-SmbMapping -LocalPath Z: -Force -UpdateProfile
```

### 8.6 Remove persistent reconnect registry entry

Windows stores persistent mapped-drive reconnect entries under:

```text
HKCU:\Network\<drive letter>
```

For `Z:`, remove:

```powershell
Remove-Item "HKCU:\Network\Z" -Recurse -Force
```

Only remove the specific target drive letter, not the whole `HKCU:\Network` tree, unless the user explicitly requests a full reset.

### 8.7 Remove credentials

Delete Credential Manager entries for the server/share.

Targets to attempt:

```text
<server>
MicrosoftAccount\<server>
TERMSRV/<server>
cifs/<server>
<server>\<share>
cifs/<server>/<share>
```

Missing targets should not be fatal.

### 8.8 Remove installed files

Remove:

```text
%LOCALAPPDATA%\SMBDriveMapper\AutoMount-SMB-Drive-v3.ps1
%LOCALAPPDATA%\SMBDriveMapper\config.json
```

Optional: ask whether to remove logs.

Recommended prompt:

```text
Remove logs too? [y/N]
```

If yes, remove:

```text
%LOCALAPPDATA%\SMBDriveMapper\automount.log
%LOCALAPPDATA%\SMBDriveMapper\install.log
%LOCALAPPDATA%\SMBDriveMapper\uninstall.log
```

If the folder is empty afterward, remove:

```text
%LOCALAPPDATA%\SMBDriveMapper
```

### 8.9 Restart Explorer

Restart Explorer to clear stale drive icons:

```powershell
Stop-Process -Name explorer -Force
Start-Process explorer.exe
```

This should be optional but default to yes.

### 8.10 Final verification

Show:

```powershell
net use
Get-SmbMapping
Get-ChildItem HKCU:\Network
cmdkey /list
```

Check specifically for the removed server and drive.

Expected final state:

```text
No Z: mapping
No \\server\share mapping
No HKCU:\Network\Z entry
No saved credential for server
No scheduled task
Installed automount script removed
```

Then:

```text
Press any key to exit...
```

---

## 9. Scheduled Task Technical Details

### 9.1 Trigger

Use logon trigger:

```powershell
New-ScheduledTaskTrigger -AtLogOn
```

This ensures the task runs when the user signs in.

### 9.2 Principal

Use current interactive user:

```powershell
New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel LeastPrivilege
```

Do not run as SYSTEM. Mapped drives created under SYSTEM will not behave like normal user-visible drive mappings.

### 9.3 Settings

Recommended:

```powershell
New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
```

The `ExecutionTimeLimit` matters because the automount task should never run forever.

### 9.4 Multiple instances

Use:

```text
IgnoreNew
```

This avoids multiple automount scripts fighting over the same drive letter.

### 9.5 Retry policy

The retry policy should be inside the automount script, not only inside Task Scheduler.

Task Scheduler starts the script. The script handles waiting for network/Tailscale.

This gives deterministic logs and better control.

---

## 10. Reliability Strategy

The reliability problem is that Windows login, Wi-Fi, SMB, DNS, and Tailscale may not be ready at the same time.

The strategy is:

```text
Start automount at logon
Try immediately
If TCP is unavailable, wait briefly
Retry every few seconds
Map as soon as reachable
Exit when successful
Exit after max timeout if never reachable
Log every attempt
```

This supports both fast and slow cases.

Example:

```text
MaxSeconds = 180
IntervalSeconds = 2
```

If the server is already reachable, the drive appears almost immediately.

If Tailscale takes 60 seconds to connect, the drive should appear around 60 to 62 seconds after login.

If the server never becomes reachable, the task exits after 180 seconds and does not remain stuck.

---

## 11. Failure Modes and Expected Behavior

### 11.1 Server unreachable

Cause:

```text
Tailscale not connected
Wi-Fi not ready
Server offline
Wrong IP/hostname
Firewall blocks 445
```

Behavior:

```text
Automount logs TCP unreachable
Retries until MaxSeconds
Exits 1 if still unreachable
```

### 11.2 Credentials wrong or missing

Cause:

```text
Wrong SMB password
Credential Manager entry missing
Password changed on server
```

Behavior:

```text
TCP test passes
net use fails
Automount logs net use output
Retries until MaxSeconds
Exits 1 if not fixed
```

Fix:

```text
Rerun installer and save correct credentials
```

### 11.3 Drive letter already used

Cause:

```text
Z: already mapped to another server
Z: used by another network drive
```

Installer behavior:

```text
Warn user
Ask whether to remove old mapping
```

Automount behavior:

```text
If mapped to correct share and accessible, succeed
If mapped to wrong share, remove and remap
```

### 11.4 Hidden task waits forever

This must not happen.

Avoid:

```text
Read-Host
Get-Credential
Mandatory parameters
Press any key
No execution time limit
```

### 11.5 Mapping exists but is stale

Cause:

```text
Windows remembers Z: but target is unavailable
```

Behavior:

```text
Automount checks Test-Path Z:\
If inaccessible, it retries mapping
```

### 11.6 Explorer shows stale icon

Cause:

```text
Explorer cached removed network drive
```

Uninstaller behavior:

```text
Restart Explorer
```

Fallback:

```text
Sign out/in or reboot
```

---

## 12. Testing Plan

### 12.1 Fresh install test

1. Run uninstaller or cleanup script.
2. Confirm:

```powershell
net use
Get-SmbMapping
Get-ChildItem HKCU:\Network
cmdkey /list
```

3. Run installer.
4. Confirm:

```powershell
net use
Test-Path Z:\
Get-Content "$env:LOCALAPPDATA\SMBDriveMapper\automount.log" -Tail 80
```

Expected:

```text
Z: mapped to \\server\share
Read test passes
Write test passes
Scheduled task exists
Credential exists
```

### 12.2 Scheduled task manual run test

Delete the mapped drive:

```powershell
net use Z: /delete /y
```

Run scheduled task:

```powershell
Start-ScheduledTask -TaskName "<task name>"
```

Check:

```powershell
net use
Test-Path Z:\
Get-Content "$env:LOCALAPPDATA\SMBDriveMapper\automount.log" -Tail 80
```

Expected:

```text
Drive remaps
Task exits
Log says SUCCESS
```

### 12.3 Tailscale delay test

1. Disconnect Tailscale or reboot.
2. Sign in.
3. Let scheduled task start.
4. Wait for Tailscale to connect.
5. Confirm the drive appears automatically.

Expected:

```text
Automount log shows TCP unavailable at first
Then TCP reachable
Then map success
Task exits
```

### 12.4 Wrong password test

1. Change Samba password on server.
2. Do not update Windows credentials.
3. Run automount.

Expected:

```text
TCP reachable
net use fails
Log shows credential/auth failure
Task exits after MaxSeconds
```

Then rerun installer with the new password.

### 12.5 Uninstall test

Run uninstaller.

Confirm:

```powershell
net use
Get-SmbMapping
Get-ChildItem HKCU:\Network
cmdkey /list
Get-ScheduledTask
```

Expected:

```text
No mapped drive
No persistent reconnect entry
No saved credential for server
No scheduled task
Installed helper script removed
```

---

## 13. Security Notes

### 13.1 Credential Manager

The SMB password is stored in Windows Credential Manager. This is better than storing the password in a script or config file, but it is still accessible to the Windows user context.

### 13.2 No password in logs

Scripts must never log:

```text
/pass:<password>
```

Any command display containing a password must redact it.

### 13.3 Per-user install

This project should be installed per Windows user, not system-wide.

Reasons:

```text
Mapped drives are per-user
Credential Manager entries are per-user
Task Scheduler interactive logon task should run as the user
No administrator rights required for normal use
```

### 13.4 Task Scheduler visibility

The automount task runs hidden. The log file is the source of truth for troubleshooting.

---

## 14. Recommended Defaults

For general use:

```text
Port: 445
Drive letter: auto-pick, usually Z:
MaxSeconds: 180
IntervalSeconds: 2
Persistent: yes
Task trigger: At user logon
Task execution limit: 5 minutes
Multiple instances: IgnoreNew
Write test: yes during install
Silent automount: yes for scheduled task
```

For quick testing:

```text
MaxSeconds: 30
IntervalSeconds: 1
```

For Tailscale or slow network startup:

```text
MaxSeconds: 180 to 300
IntervalSeconds: 2
```

---

## 15. Open Implementation Items

The project is mostly working, but the final implementation should clean up these points:

1. Merge the current working manual mount behavior into `Install-SMB-Drive-v3.ps1`.
2. Ensure the installer copies the automount script into `%LOCALAPPDATA%\SMBDriveMapper`.
3. Ensure the installer writes `config.json`.
4. Ensure the installer creates/replaces the scheduled task.
5. Ensure the automount script has no mandatory parameters and no prompts.
6. Ensure the automount script logs to `%LOCALAPPDATA%\SMBDriveMapper\automount.log`.
7. Ensure the uninstaller reads `config.json` when available.
8. Ensure the uninstaller removes the scheduled task.
9. Ensure the uninstaller removes installed helper scripts/config.
10. Ensure all scripts redact passwords from command output and logs.
11. Ensure all visible scripts pause at the end.
12. Ensure hidden/scheduled scripts never pause.
13. Test full install, reboot/logon automount, and uninstall from a fresh state.

---

## 16. Success Criteria

The project is complete when this works:

### Install

Run:

```powershell
.\Install-SMB-Drive-v3.ps1
```

Result:

```text
Credential saved
Drive mapped
Read/write test passed
AutoMount-SMB-Drive-v3.ps1 installed
Scheduled task created
Config saved
```

### Auto-remount

After reboot or sign-in:

```text
Drive appears automatically
Task does not stay running forever
Log shows success
```

### Fault tolerance

If Tailscale or the network is delayed:

```text
Automount retries
Drive appears when network becomes reachable
Task exits after success
```

If the server never becomes reachable:

```text
Automount exits after MaxSeconds
Log explains failure
```

### Uninstall

Run:

```powershell
.\Uninstall-SMB-Drive-v3.ps1
```

Result:

```text
Mapped drive removed
Persistent reconnect removed
Scheduled task removed
Saved credential removed
Installed files removed
No stale automount behavior remains
```
