# Recommended Repository Structure

This is a good public GitHub layout for GitZilla as it exists today:

```text
GitZilla/
  assets/
  dist/
  build-exe.ps1
  connect-ui.ps1
  connect.ps1
  deploy.ps1
  GitZilla.cmd
  gitzilla.config.example.json
  import-filezilla.ps1
  init-project.ps1
  install-hook.ps1
  launch-gitzilla.vbs
  Launch GitZilla.cmd
  LICENSE
  open-connect-ui.cmd
  protect-project-password.ps1
  README.md
  RELEASE_NOTES.md
```

Recommended publishing approach:

- Keep source files in the repo root for now, because the scripts already assume that layout
- Keep generated releases in `dist/`
- Do not commit `gitzilla.config.json`
- Use GitHub Releases to distribute the built zip

Possible future cleanup after launch:

- Move release-only docs into a `docs/` folder
- Move packaging scripts into a `scripts/` folder
- Add screenshots under `docs/` or `assets/marketing/`
- Add CI later to build the release zip automatically
