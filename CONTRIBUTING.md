# Contributing to GitZilla

Thanks for helping make Windows Git-to-FTP/SFTP deployments safer and more predictable.

## Getting started

- Windows with Git and Windows PowerShell 5.1 is enough for development and offline tests.
- Install WinSCP separately only if you intend to test against a disposable server you control.
- Clone the repository, branch from main and keep the patch focused on one behavior or problem.

Run the offline smoke checks before opening a pull request:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke.ps1
```

The suite creates a temporary Git repository and a synthetic configuration. It needs no network, server credentials or WinSCP and does not attempt a real deployment.

For changes to deployment planning, extend the synthetic fixtures to cover the changed behavior. Prefer reproducing an issue with a minimal repository, example configuration and `-DryRun` before trying a live transfer. Do not use customer sites or production credentials in tests.

## Pull requests

1. Describe the issue, expected behavior and the reason for the proposed approach.
2. Include a reproducible test or clear manual verification steps.
3. Keep changes focused and preserve existing CLI flags unless a change is explicitly documented.
4. Do not include server details, account names, passwords, private keys, private repositories or actual FileZilla exports.
5. Do not publish security vulnerabilities in a public issue or pull request. Follow [SECURITY.md](SECURITY.md).

Documentation and testing contributions are welcome, including improvements to the example configuration and release instructions.
