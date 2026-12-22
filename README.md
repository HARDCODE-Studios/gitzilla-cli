<img src="assets/gitzilla-header-icon.png" alt="GitZilla logo" width="180">

# GitZilla

[![Windows CI](https://github.com/HARDCODE-Studios/gitzilla-cli/actions/workflows/windows-ci.yml/badge.svg)](https://github.com/HARDCODE-Studios/gitzilla-cli/actions/workflows/windows-ci.yml)

Windows Git-to-FTP/SFTP deploy helper. The CLI uploads only the files Git says changed.

GitZilla is published by Hardcode Studios and released under the MIT License.

Support: `info@hardcode-studios.com`

## CLI

Add this folder to `PATH`, then from a Git repo:

```powershell
gitzilla help
gitzilla connect
gitzilla deploy staged -DryRun
gitzilla deploy -m "brief message"
gitzilla remote list
gitzilla ui
```

With no command, GitZilla opens the desktop UI.

**[Download the latest Windows release](https://github.com/HARDCODE-Studios/gitzilla-cli/releases/latest).** Extract the ZIP and launch `GitZilla.exe`. [WinSCP](https://winscp.net/eng/download.php) must be installed separately; Git and Windows PowerShell are also required. GitZilla is unsigned, so Windows may display a publisher warning.

## Files

- `deploy.ps1`  
  Deploy changed files from a repo using staged changes, the latest commit, or a commit range.

- `remote.ps1`
  List configured remote directories and download files or folders into their matching repo-relative paths.

- `install-hook.ps1`  
  Installs a Git hook into a target repository so deployment runs automatically after each commit.

- `import-filezilla.ps1`
  Imports Site Manager entries from a `FileZilla.xml` export into `gitzilla.config.json`.

- `init-project.ps1`
  Registers the current repo in GitZilla config and installs the deploy hook in one step.

- `connect.ps1`
  Short command for use inside a repo. It tries to auto-match an imported FTP entry and then initializes the project.

- `connect-ui.ps1`
  Small Windows UI for choosing a repo folder and matching it to a saved FTP entry without remembering terminal flags.

- `open-connect-ui.cmd`
  Double-click launcher for the GitZilla connect UI.

- `launch-gitzilla.vbs`
  Quiet launcher that opens the GitZilla UI without leaving a PowerShell console visible.

- `Launch GitZilla.cmd`
  Friendly double-click launcher for the full GitZilla app.

- `GitZilla.cmd`
  Simple launcher with no spaces in the filename for easier double-clicking and terminal use.

- `gitzilla.ps1`
  Command-line entry point for explicit actions like `gitzilla deploy`.

- `build-exe.ps1`
  Builds a distributable Windows app folder with `GitZilla.exe` plus the supporting scripts and assets it uses.

- `build-single-file.ps1`
  Builds a one-file Windows launcher that extracts and runs the packaged GitZilla app automatically.

- `LICENSE`
  MIT license for GitZilla.

- `RELEASE_NOTES.md`
  High-level release notes for public builds.

- `GITHUB_RELEASE_v1.0.0.md`
  Ready-to-paste GitHub release description for the first public release.

- `PUBLISHING_CHECKLIST.md`
  Short checklist for packaging and publishing GitZilla publicly.

- `REPOSITORY_STRUCTURE.md`
  Recommended repo layout and publishing approach for GitHub.

- `assets\gitzilla-logo.svg`
  Brand logo for GitZilla.

- `assets\gitzilla-favicon.svg`
  Simple favicon/app-mark asset for GitZilla.

- `gitzilla.config.example.json`  
  Starter config showing how to map local repos to production FTP settings.

## 1. Install or Bundle WinSCP

GitZilla needs `WinSCP.com` to handle FTP or SFTP transfers.

Default locations checked by the script:

- `.\tools\WinSCP\WinSCP.com` inside a packaged GitZilla app folder
- `C:\Program Files (x86)\WinSCP\WinSCP.com`
- `C:\Program Files\WinSCP\WinSCP.com`

If yours is somewhere else, set `winScpPath` in `gitzilla.config.json`.

## 2. Create Your Config

Copy:

- `gitzilla.config.example.json`

to:

- `gitzilla.config.json`

Then add one entry per project under `projects`.

Recommended pattern:

- Keep passwords out of the JSON file
- Store each password in an environment variable
- Reference it using `passwordEnv`

Example PowerShell environment variable:

```powershell
[Environment]::SetEnvironmentVariable(
  'EXAMPLE_PROJECT_FTP_PASSWORD',
  'your-real-password',
  'User'
)
```

You can also use a saved WinSCP session instead of host/user/password:

```json
{
  "repoPath": "C:\\Projects\\2025\\my-site",
  "sessionName": "My Production Session",
  "remotePath": "/public_html"
}
```

GitZilla does not remove remote files by default.

If you want a deploy to mirror Git deletions to the server, you must opt in explicitly with:

```powershell
C:\Tools\GitZilla\deploy.ps1 -Mode staged -AllowRemoteDeletes
```

Or set `allowRemoteDeletes` to `true` in a project entry or under `defaults` in `gitzilla.config.json`.

### Import directly from FileZilla

If you already have your sites saved in FileZilla:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Tools\GitZilla\import-filezilla.ps1" -FileZillaXmlPath "C:\Users\YourName\Downloads\FileZilla.xml"
```

That merges the latest FileZilla servers into `gitzilla.config.json` without wiping your existing repo mappings. After a password reset, select the site and save its repo setup; GitZilla then updates the saved user environment variable for that site.

For TLS hosting, set FileZilla Site Manager's **Encryption** to **Require explicit FTP over TLS**, connect successfully, then export and re-import. GitZilla also reads valid certificates already trusted in `%APPDATA%\FileZilla\trustedcerts.xml`, enables TLS for matching FTP sites, and pins their certificate fingerprints. This handles hosting certificates issued to the provider's server name. A changed certificate must first be accepted in FileZilla, then re-imported. When duplicate saved sites exist, select the freshly imported entry under the repo's deploy targets before clicking **Save Repo Setup**.

Older automation may still pass `-ExplicitSsl`; GitZilla accepts it for compatibility and uses the saved TLS configuration with WinSCP's `ftpes://` (AUTH TLS) connection instead.

### Move imported passwords out of config

If an imported project currently has a plain-text `password` in `gitzilla.config.json`, you can move it into a user environment variable automatically:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Tools\GitZilla\protect-project-password.ps1" -Project "example-project"
```

That command:

- Stores the password in a user environment variable like `GITZILLA_EXAMPLE_PROJECT_FTP_PASSWORD`
- Replaces `password` with `passwordEnv` in `gitzilla.config.json`
- Lets future deploys keep working without the raw password staying in the config file

This is useful for imported projects that are not yet linked to a repo.

### Upload ignored build files too

GitZilla normally uploads only what Git reports as changed. That means ignored and untracked files are skipped by default.

If a project has generated files you still want deployed, add `extraDeployPaths` to that project in `gitzilla.config.json`:

```json
{
  "repoPath": "C:\\Projects\\2026\\new-project",
  "host": "ftp.example.com",
  "username": "deploy-user",
  "passwordEnv": "GITZILLA_NEW_PROJECT_FTP_PASSWORD",
  "remotePath": "/public_html",
  "extraDeployPaths": [
    "dist",
    "public\\generated\\app.css"
  ]
}
```

Each entry can be:

- A single file relative to the repo root
- A folder relative to the repo root, which GitZilla will upload recursively

Use this for build outputs, generated CSS, cached assets, or any other files that should deploy even if Git ignores them.

### Deploy one repo to multiple FTP targets

If one repo needs to publish to multiple domains or production servers, keep the imported FTP entries as reusable saved targets and let the repo reference all of them:

```json
{
  "repoPath": "C:\\Projects\\2026\\multi-domain-project",
  "deployTargets": [
    { "project": "main-production" },
    { "project": "campaign-production" }
  ],
  "remotePath": "/public_html",
  "localRoot": "dist"
}
```

Notes:

- `deployTargets` points at existing saved/imported GitZilla project keys.
- Repo-level overrides like `remotePath`, `localRoot`, `extraDeployPaths`, and `allowRemoteDeletes` still apply.
- You can also override a single target inline, for example `{ "project": "campaign-production", "remotePath": "/public_html/special" }`.

## 3. Manual Deploy Commands

If GitZilla's folder is on your `PATH`, you can use the shorter terminal form:

```powershell
gitzilla deploy
```

The deploy target can be written directly after `deploy`:

```powershell
gitzilla deploy all
gitzilla deploy staged
gitzilla deploy head
```

- `all` stages all tracked, untracked, and deleted files, then deploys them.
- `staged` deploys the current index and is the default when no target is given.
- `head` deploys only the files changed by the latest commit.

Add `-m` to complete the commit-and-push workflow:

```powershell
gitzilla deploy -m "brief message"
gitzilla deploy all -m "brief message"
gitzilla deploy staged -m "brief message"
gitzilla deploy head -m "brief message"
```

`gitzilla deploy -m` is shorthand for `gitzilla deploy all -m`. For `all` and `staged`, GitZilla deploys first, then commits and pushes only after a successful deploy. For `head -m`, it commits the currently staged changes first, deploys that new `HEAD`, and then pushes it.

To redeploy the last few commits after one target failed, use `pastN`:

```powershell
gitzilla deploy past2
```

That deploys the diff from `HEAD~2..HEAD`. Supported values are `past1` through `past10`.

If it is not on your `PATH` yet, you can run the same command through the launcher:

```powershell
C:\Tools\GitZilla\GitZilla.cmd deploy
```

From inside a project repo:

### Deploy staged files

```powershell
gitzilla deploy -Mode staged
```

### Deploy only the last committed files

```powershell
gitzilla deploy -Mode head
```

### Identify automated deploys in Windows notifications

Completed deploy notifications can be clicked to open the upload details, including the target, commit, and changed files. Set an initiator name when an agent runs a deploy so the dialog shows who started it:

```powershell
gitzilla deploy -Mode head -InitiatedBy "Content agent"
```

Alternatively, set `GITZILLA_DEPLOY_AGENT` in that agent's environment. If neither is set, GitZilla shows the commit author for committed deploys, or the current Windows user for staged deploys.

### Preview what would upload

```powershell
gitzilla deploy -Mode staged -DryRun
```

### Deploy a commit range

```powershell
gitzilla deploy -Mode range -FromRef origin/main -ToRef HEAD
```

### Inspect or back up remote files

The `remote` command is read-only: it can list configured server directories and download files or folders before you remove anything from production.

```powershell
# List the configured remote root, or a folder below it
gitzilla remote list
gitzilla remote list logs

# Audit all accessible nested paths (read-only; 500ms between directories)
gitzilla remote list -Recursive
gitzilla remote list uploads -Recursive -MaxEntries 25000 -DelayMilliseconds 1000

# Download a file or directory, preserving its path below remotePath
gitzilla remote download logs/error.log
gitzilla remote download uploads/old-release
```

Remote paths are relative to the configured `remotePath` (absolute paths are accepted only when they remain inside it). Downloads go to the equivalent location under `localRoot`, or the repository root when no `localRoot` is configured. A multi-target repo must specify the server explicitly:

```powershell
gitzilla remote list -Target main-production
gitzilla remote download backups/2026 -Target main-production
```

`-Recursive` lists every accessible file and directory below the selected path, including its full remote path, file size, and last-modified timestamp. It does not modify the server. To keep production load conservative, it waits 500ms between directory requests and stops at 10,000 entries or 1,000 directories unless you deliberately raise those limits. It inventories the FTP/SFTP account view only, so it cannot verify web-server permissions, cPanel restrictions, or database security.

## 4. Connect a Repo Quickly

If you prefer a small Windows interface, launch:

```powershell
C:\Tools\GitZilla\open-connect-ui.cmd
```

Or double-click:

```powershell
C:\Tools\GitZilla\Launch GitZilla.cmd
```

If Windows is picky about spaces in filenames, use:

```powershell
C:\Tools\GitZilla\GitZilla.cmd
```

From a terminal, the same launcher now also accepts subcommands:

```powershell
gitzilla help
gitzilla deploy
gitzilla connect
gitzilla init
```

That opens a form where you can:

- Choose the repo folder
- Auto-match it to a saved FTP entry
- Or connect it using a saved project key, host, or display name
- Install the Git hook automatically
- Preview or run deployments directly from the same app

## Package as a Windows `.exe`

GitZilla can be packaged into a portable Windows app folder.

From the GitZilla folder:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\build-exe.ps1" -Zip
```

That build script:

- Compiles `connect-ui.ps1` into `GitZilla.exe` using the `ps2exe` PowerShell module
- Copies the supporting scripts GitZilla still calls at runtime
- Bundles WinSCP into `tools\WinSCP\` when it finds an installed copy
- Copies `assets\` and `gitzilla.config.example.json`
- Optionally creates a zip archive in `dist\`

Notes:

- The built `.exe` is a launcher for the existing PowerShell-based app logic
- If WinSCP is bundled, GitZilla will use the bundled copy first and fall back to an installed copy if needed
- By default, the build does not copy your live `gitzilla.config.json`, which helps avoid packaging real credentials accidentally
- If you do want to include your current config for your own machine, add `-IncludeConfig`

## Build a Single-File Launcher

If you want one `.exe` file to share instead of a zip:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\build-single-file.ps1" -Version 1.0.0
```

That creates a single launcher exe in `dist\` that:

- Carries the packaged GitZilla app inside it
- Extracts the current release into the user's local app data folder on first run
- Launches GitZilla automatically after extraction

Notes:

- This is a one-file distributor, but it still extracts the bundled app internally at runtime
- It is the simplest way to hand someone a single executable without rewriting GitZilla as a fully native app

From inside a Git repo, the shortest setup command is:

```powershell
gitzilla connect
```

`connect.ps1` tries to auto-match the current repo to an existing imported FileZilla/GitZilla entry using:

- The current repo path
- The current folder name
- The existing GitZilla project key
- The imported display name

If it finds one clear match, it copies that FTP setup to the current repo and installs the hook automatically.

If there are multiple matches or no clear match, it tells you and you can run it again with something explicit like:

```powershell
gitzilla connect -FromProject "example-project"
```

## 5. Initialize a New Project

From inside a Git repo, the fastest setup is:

```powershell
gitzilla init
```

That will:

- Detect the current repo path
- Create or update the matching project entry in `gitzilla.config.json`
- Install the `post-commit` hook automatically

If you already know the FTP details, you can provide them up front:

```powershell
gitzilla init `
  -Project "new-project" `
  -FtpHost "ftp.example.com" `
  -Username "deploy-user" `
  -Password "your-password" `
  -RemotePath "/public_html"
```

If you pass `-Password`, GitZilla stores it in a user environment variable and writes `passwordEnv` to config automatically.

If the FTP site already exists in your imported FileZilla entries, you can clone those saved settings into the current repo:

```powershell
gitzilla init `
  -Project "new-project" `
  -FromProject "example-project"
```

You can also match by imported host or display name:

```powershell
-FromHost "ftp.example.com"
-FromDisplayName "Example Site"
```

That copies the saved FTP credentials and remote path from the imported entry into a repo-specific GitZilla project, then installs the hook.

For SFTP targets that use SSH keys, GitZilla defaults to WinSCP's `acceptnew` host key mode when no explicit `hostKey` fingerprint is saved yet. That lets the first non-interactive deploy trust and cache the server key instead of failing immediately.

If you want strict fingerprint pinning, save the target with an explicit host key:

```json
{
  "host": "203.0.113.10",
  "protocol": "sftp",
  "port": 22,
  "username": "debian",
  "keyFile": "C:\\Users\\YourName\\.ssh\\deploy-key.ppk",
  "hostKey": "ssh-ed25519 255 SHA256:REPLACE_WITH_REAL_FINGERPRINT"
}
```

## 6. Install the Git Hook

Recommended hook:

- `post-commit`

That hook is safer than `pre-commit` because it deploys only after the commit succeeds.

From inside any repo:

```powershell
gitzilla install-hook
```

That installs `.git/hooks/post-commit` and makes it call the central `deploy.ps1` script in `head` mode.

If you want to force a specific project key from your config:

```powershell
gitzilla install-hook -Project example-project
```

## 7. Recommended Workflow

### Safe automatic workflow

1. Stage files
2. Commit
3. `post-commit` uploads only files from that commit

### Manual staged workflow

1. Stage files
2. Run `gitzilla deploy -Mode staged`
3. Review the upload
4. Commit when ready

## Notes

- Deleted files are skipped by default. Use a dry run first; opt in to remote deletion only when you intend to mirror removed files and folders.
- `gitzilla remote delete` removes a file or a folder, including an empty folder
- Renamed files upload the new path. Removing the old remote path requires opting in to remote deletion.
- Remote folders are created before uploads
- The script preserves your project structure under `remotePath`

## Deployment Notes

- GitZilla is optimized for targeted changed-file deploys rather than full server synchronization
- Build steps stay in your project workflow; if your site needs compiled assets, generate them before deploying
- If some generated files are ignored by Git, add them with `extraDeployPaths` so GitZilla includes them
- If your host supports SFTP, prefer that over plain FTP

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for development and testing, and [SECURITY.md](SECURITY.md) for private vulnerability reporting.

## Testing

Run the same offline Windows smoke checks used by GitHub Actions:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke.ps1
```

The checks use a disposable Git repository, a synthetic configuration and dry runs.
They cover script parsing, CLI help, staged/HEAD/range previews, nested paths,
excluded environment files, password redaction and the remote-delete guard.
They do not require WinSCP, server credentials or a live deployment.

## License

GitZilla is open source under the MIT License. See `LICENSE`.
