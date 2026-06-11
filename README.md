# SMB Drive Mapper

Portable Windows PowerShell scripts for mapping an SMB share as a drive letter, remounting it after logon, and uninstalling everything created by the tool.

## Scripts

```text
Install-SMB-Drive.ps1
AutoMount-SMB-Drive.ps1
Uninstall-SMB-Drive.ps1
```

Run the installer as the normal Windows user that should receive the mapped drive:

```powershell
.\Install-SMB-Drive.ps1
```

The installer stores credentials in Windows Credential Manager with `cmdkey`, writes configuration to `%LOCALAPPDATA%\SMBDriveMapper\config.json`, copies the automount script into `%LOCALAPPDATA%\SMBDriveMapper`, creates a logon scheduled task, maps the drive immediately with `/persistent:no`, and verifies access.

The automount script is non-interactive. It reads `config.json`, retries until the SMB server is reachable or the retry window expires, logs to `%LOCALAPPDATA%\SMBDriveMapper\automount.log`, and exits. Remount behavior is handled by the scheduled task rather than Windows' remembered-drive feature.

Run the uninstaller to remove the scheduled task, drive mapping, saved credentials, installed helper files, and optional logs:

```powershell
.\Uninstall-SMB-Drive.ps1
```

## Versioning

Public filenames do not contain release numbers. Release numbers live in `VERSION`, `CHANGELOG.md`, and the generated `config.json`.

Current development version: `0.1.0`

First production release target: `1.0.0`
