# Changelog

## Unreleased

- Renamed public scripts to unversioned release names.
- Added internal semantic version metadata and config schema versioning.
- Aligned installer, automount, and uninstaller behavior around `%LOCALAPPDATA%\SMBDriveMapper`.
- Changed automount to read `config.json` by default with no mandatory parameters or prompts.
- Changed first-install mounting to invoke the installed automount helper and verify artifacts, task creation, read/write access, and final `net use` state before printing success.

## 1.0.0 - Planned

- First validated release after a fresh install, logon automount, delayed-network retry, and uninstall test pass on a Windows machine.
