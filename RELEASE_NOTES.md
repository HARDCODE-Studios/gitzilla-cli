# GitZilla Release Notes

## 1.0.0

First public production release of GitZilla by Hardcode Studios.

Highlights:

- Portable Windows release with `GitZilla.exe`
- Bundled WinSCP support for FTP and SFTP transfers
- Automatic fallback to installed WinSCP if a bundled copy is not available
- Repo-to-FTP connection UI for matching projects and saved credentials
- Incremental deploy flow based on staged files, latest commit, or commit range
- FileZilla import support for reusing existing server entries
- Git hook installer for post-commit deployment workflows
- Support for extra deploy paths for generated or ignored build artifacts

Packaging notes:

- The public zip includes the GitZilla launcher, runtime scripts, required assets, and a bundled WinSCP copy
- Live user config is not included in the release package
- Support contact: `info@hardcode-studios.com`
