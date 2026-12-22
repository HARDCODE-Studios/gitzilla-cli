# GitZilla v1.0.0

GitZilla is a portable Windows Git-to-FTP deploy helper by Hardcode Studios.

This first public release packages GitZilla as a portable Windows app with a desktop UI and bundled WinSCP support, so you can connect repos, reuse saved FTP credentials, preview deploys, and upload only the files that actually changed.

## Highlights

- Portable `GitZilla.exe` release for Windows
- Bundled WinSCP support for FTP and SFTP
- Falls back to installed WinSCP automatically if needed
- Import existing FileZilla server entries
- Connect a repo through a small desktop UI
- Deploy staged files, the latest commit, or a commit range
- Install a `post-commit` hook for automatic deploy workflows
- Support extra deploy paths for ignored or generated build artifacts

## Download

Download `GitZilla-1.0.0.zip`, extract it anywhere, and launch `GitZilla.exe`.

GitZilla includes:

- `GitZilla.exe`
- the runtime PowerShell scripts it uses internally
- required app assets
- bundled WinSCP files
- example config, license, and release notes

## Notes

- Your real `gitzilla.config.json` is not included in the public package
- GitZilla is open source under the MIT License
- Support: `info@hardcode-studios.com`

