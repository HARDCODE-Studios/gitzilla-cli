# Publishing Checklist

## Repository

- Confirm `gitzilla.config.json` is not committed
- Confirm `dist/` is ignored unless you intentionally want to commit release artifacts
- Review `README.md` for public-facing clarity
- Review `LICENSE`
- Review `RELEASE_NOTES.md`

## Package

- Run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\build-exe.ps1" -Version 1.0.0 -Zip -BundleWinScp:$false
```

- Confirm the zip exists at `dist\GitZilla-1.0.0.zip`
- Extract the zip once and smoke-test `GitZilla.exe`
- Confirm the README and release notes document the separate WinSCP requirement
- Confirm no personal config or credentials are included

## GitHub Release

- Create a new public GitHub repository or push to an existing one
- Add repository description:
  `Portable Windows Git-to-FTP/SFTP deploy helper`
- Add topics:
  `windows`, `ftp`, `sftp`, `git`, `deployment`, `powershell`, `winscp`, `filezilla`
- Upload `dist\GitZilla-1.0.0.zip` as the release asset
- Paste the contents of `GITHUB_RELEASE_v1.0.0.md` into the release description

## Optional

- Add screenshots of the GitZilla UI to the repository README or release page
- Add a code-signing certificate before later releases to reduce SmartScreen warnings
- Add a project logo or social preview image for the GitHub repo

