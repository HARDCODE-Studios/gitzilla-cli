# GitZilla v1.0.0

GitZilla is a portable Windows Git-to-FTP deploy helper by Hardcode Studios.

This first public release packages GitZilla as a portable Windows app with a desktop UI and WinSCP integration, so you can connect repos, reuse saved FTP credentials, preview deploys, and upload only the files that actually changed.

## Highlights

- Portable `GitZilla.exe` release for Windows
- FTP and SFTP support through a separately installed WinSCP
- Automatically discovers a standard WinSCP installation
- Import existing FileZilla server entries
- Connect a repo through a small desktop UI
- Deploy staged files, the latest commit, or a commit range
- Install a `post-commit` hook for automatic deploy workflows
- Support extra deploy paths for ignored or generated build artifacts

## Download

Download `GitZilla-1.0.0.zip`, extract it anywhere, and launch `GitZilla.exe`. Install [WinSCP](https://winscp.net/eng/download.php) and Git first. This executable is unsigned; Windows may display a publisher warning.

GitZilla includes:

- `GitZilla.exe`
- the runtime PowerShell scripts it uses internally
- required app assets
- example config, license, and release notes

## Notes

- Your real `gitzilla.config.json` is not included in the public package
- GitZilla is open source under the MIT License
- Support: `info@hardcode-studios.com`

