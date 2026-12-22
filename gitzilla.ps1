[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command,

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Show-Usage {
    $lines = @(
        'GitZilla CLI',
        '',
        'Usage:',
        '  gitzilla deploy [deploy options]',
        '  gitzilla remote list [remote-path] [-Recursive] [-DelayMilliseconds 500] [remote options]',
        '  gitzilla remote download <remote-path> [remote options]',
        '  gitzilla connect [connect options]',
        '  gitzilla init [init-project options]',
        '  gitzilla install-hook [install-hook options]',
        '  gitzilla ui',
        '  gitzilla help',
        '',
        'Examples:',
        '  gitzilla deploy',
        '  gitzilla deploy -m "brief message"',
        '  gitzilla deploy all -m "brief message"',
        '  gitzilla deploy staged -m "brief message"',
        '  gitzilla deploy head -m "brief message"',
        '  gitzilla deploy past2',
        '  gitzilla deploy -Mode head',
        '  gitzilla deploy -Mode staged -DryRun',
        '  gitzilla connect',
        '  gitzilla remote list',
        '  gitzilla remote list -Recursive',
        '  gitzilla remote download logs/error.log',
        '  gitzilla init -InstallHook:$false',
        '',
        'Notes:',
        '  - Run commands from inside the target Git repo unless you pass -RepoPath.',
        '  - `all` stages all changes before deploying; `staged` is the default.',
        '  - `deploy -m` implies `deploy all -m`.',
        '  - `-m` commits the selected changes after a successful deploy and pushes them.',
        '  - With `head -m`, staged changes are committed first, then the new HEAD is deployed and pushed.',
        '  - `gitzilla deploy pastN` deploys the last N commits (1-10).',
        '  - With no command, GitZilla opens the desktop UI.'
    )

    Write-Host ($lines -join [Environment]::NewLine)
}

function Invoke-GitZillaScript {
    param(
        [string]$ScriptName,
        [string[]]$ForwardArguments = @()
    )

    $scriptPath = Join-Path $PSScriptRoot $ScriptName
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw "GitZilla script not found: $scriptPath"
    }

    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptPath @ForwardArguments | Out-Host
    return $LASTEXITCODE
}

function ConvertTo-WindowsCommandLineArgument {
    param([AllowNull()][string]$Value)

    if ($null -eq $Value -or $Value.Length -eq 0) {
        return '""'
    }

    if ($Value -notmatch '[\s"]') {
        return $Value
    }

    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Start-GitZillaUi {
    $uiScriptPath = Join-Path $PSScriptRoot 'connect-ui.ps1'
    if (-not (Test-Path -LiteralPath $uiScriptPath -PathType Leaf)) {
        throw "GitZilla UI not found: $uiScriptPath"
    }

    $uiArguments = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-STA',
        '-WindowStyle', 'Hidden',
        '-File', $uiScriptPath,
        '-InitialRepoPath', (Get-Location).Path
    )

    $argumentLine = ($uiArguments | ForEach-Object { ConvertTo-WindowsCommandLineArgument -Value $_ }) -join ' '
    Start-Process -FilePath 'powershell.exe' -ArgumentList $argumentLine | Out-Null
}

function Invoke-GitCommand {
    param(
        [string]$RepoPath,
        [string[]]$GitArguments
    )

    & git -C $RepoPath @GitArguments | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "Git command failed: git -C `"$RepoPath`" $($GitArguments -join ' ')"
    }
}

function Test-HasStagedChanges {
    param([string]$RepoPath)

    & git -C $RepoPath diff --cached --quiet
    switch ($LASTEXITCODE) {
        0 { return $false }
        1 { return $true }
        default { throw "Git command failed while checking staged changes in `"$RepoPath`"." }
    }
}

function Get-DeployInvocation {
    param([string[]]$RawArguments)

    $expandedArguments = New-Object System.Collections.Generic.List[string]
    $pastShortcutSeen = $false
    $target = 'staged'
    $targetSeen = $false
    $message = $null
    $repoPath = (Get-Location).Path
    $dryRunSeen = $false

    for ($index = 0; $index -lt @($RawArguments).Count; $index++) {
        $argument = $RawArguments[$index]

        if ($argument -in @('-m', '--message', '-Message')) {
            if ($null -ne $message) {
                throw 'Specify the commit message only once.'
            }
            if ($index + 1 -ge $RawArguments.Count) {
                throw "$argument requires a commit message."
            }

            $index++
            $message = $RawArguments[$index]
            if ([string]::IsNullOrWhiteSpace($message)) {
                throw 'The commit message cannot be empty.'
            }
            continue
        }

        if ($argument -ieq '-Mode') {
            if ($index + 1 -ge $RawArguments.Count) {
                throw '-Mode requires staged, head, or range.'
            }
            if ($targetSeen) {
                throw 'Specify the deploy target only once.'
            }

            $expandedArguments.Add($argument)
            $index++
            $mode = $RawArguments[$index].ToLowerInvariant()
            $expandedArguments.Add($RawArguments[$index])
            $target = $mode
            $targetSeen = $true
            continue
        }

        if ($argument -match '^(all|staged|head)$') {
            if ($pastShortcutSeen) {
                throw 'A pastN shortcut cannot be combined with all, staged, or head.'
            }
            if ($targetSeen) {
                throw 'Specify only one deploy target: all, staged, or head.'
            }

            $targetSeen = $true
            $target = $Matches[1].ToLowerInvariant()
            $expandedArguments.Add('-Mode')
            $expandedArguments.Add($(if ($target -eq 'all') { 'staged' } else { $target }))
            continue
        }

        if ($argument -ieq '-RepoPath') {
            if ($index + 1 -ge $RawArguments.Count) {
                throw '-RepoPath requires a path.'
            }

            $expandedArguments.Add($argument)
            $index++
            $repoPath = $RawArguments[$index]
            $expandedArguments.Add($repoPath)
            continue
        }

        if ($argument -match '^-RepoPath=(.+)$') {
            $repoPath = $Matches[1]
            $expandedArguments.Add($argument)
            continue
        }

        if ($argument -match '^-DryRun~(\d+)$') {
            $dryRunSeen = $true
            $expandedArguments.Add('-DryRun')
            $expandedArguments.Add('-PreviewCount')
            $expandedArguments.Add($Matches[1])
            continue
        }

        if ($argument -ieq '-DryRun') {
            $dryRunSeen = $true
        }

        if ($argument -match '^past([1-9]|10)$') {
            if ($pastShortcutSeen) {
                throw 'Specify only one past deploy shortcut at a time, such as past2.'
            }

            $pastShortcutSeen = $true
            if ($targetSeen) {
                throw 'A pastN shortcut cannot be combined with all, staged, or head.'
            }
            $commitCount = [int]$Matches[1]
            $target = 'range'
            $expandedArguments.Add('-Mode')
            $expandedArguments.Add('range')
            $expandedArguments.Add('-FromRef')
            $expandedArguments.Add("HEAD~$commitCount")
            $expandedArguments.Add('-ToRef')
            $expandedArguments.Add('HEAD')
            continue
        }

        $expandedArguments.Add($argument)
    }

    if ($null -ne $message -and ($pastShortcutSeen -or $target -eq 'range')) {
        throw '-m is supported with all, staged, and head, but not pastN or range deploys.'
    }
    if ($null -ne $message -and $dryRunSeen) {
        throw '-m cannot be combined with -DryRun because no commit or push should follow a preview.'
    }
    if ($null -ne $message -and -not $targetSeen) {
        $target = 'all'
        $expandedArguments.Insert(0, 'staged')
        $expandedArguments.Insert(0, '-Mode')
    }

    return [pscustomobject]@{
        Target           = $target
        Message          = $message
        RepoPath         = $repoPath
        ForwardArguments = @($expandedArguments)
        DryRun           = $dryRunSeen
    }
}

function Invoke-Deploy {
    param([string[]]$RawArguments)

    $invocation = Get-DeployInvocation -RawArguments $RawArguments
    $hasMessage = $null -ne $invocation.Message

    # Optional repository-owned build gate. Run before staging/committing or opening FTP.
    $preflight = & git -C $invocation.RepoPath config --get gitzilla.preDeployScript

    $deploymentLock = $null
    try {
        if ($preflight -and -not $invocation.DryRun) {
            $lockPath = (& git -C $invocation.RepoPath rev-parse --path-format=absolute --git-path gitzilla-deploy.lock).Trim()
            try { $deploymentLock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
            catch { throw 'Another deployment is running for this repository. Wait for it to finish before retrying.' }
        }
    if ($preflight -and -not $invocation.DryRun) {
        $repoRoot = (& git -C $invocation.RepoPath rev-parse --show-toplevel).Trim()
        $preflightPath = [IO.Path]::GetFullPath((Join-Path $repoRoot ([string]$preflight)))
        if (-not $preflightPath.StartsWith($repoRoot.Replace('/', '\') + '\', [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $preflightPath)) {
            throw 'The repository deployment preflight must be an existing file inside the repository.'
        }
        $preflightShell = & git -C $invocation.RepoPath config --get gitzilla.preDeployShell
        if (-not $preflightShell) { $preflightShell = 'pwsh.exe' }
        Write-Host 'Running repository deployment preflight...'
        & $preflightShell -NoProfile -File $preflightPath -DeploymentMode $invocation.Target | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Deployment preflight failed. No upload was started.' }
        $invocation.ForwardArguments += '-PreflightComplete'
    }

    if ($invocation.Target -eq 'all') {
        Write-Host 'Staging all changes...'
        Invoke-GitCommand -RepoPath $invocation.RepoPath -GitArguments @('add', '--all')
    }

    if ($hasMessage -and -not (Test-HasStagedChanges -RepoPath $invocation.RepoPath)) {
        Write-Host 'No staged changes to deploy or commit.'
        return 0
    }

    if ($hasMessage) {
        Write-Host 'Committing staged changes...'
        Invoke-GitCommand -RepoPath $invocation.RepoPath -GitArguments @('commit', '-m', $invocation.Message)

        # A committed HEAD gives each deploy target a stable recovery point.  If
        # one server fails, a later `deploy head` can resume just that target.
        for ($index = 0; $index -lt $invocation.ForwardArguments.Count; $index++) {
            if ($invocation.ForwardArguments[$index] -eq '-Mode' -and $index + 1 -lt $invocation.ForwardArguments.Count) {
                $invocation.ForwardArguments[$index + 1] = 'head'
                break
            }
        }
    }

    $exitCode = Invoke-GitZillaScript -ScriptName 'deploy.ps1' -ForwardArguments $invocation.ForwardArguments
    if ($exitCode -ne 0) {
        return $exitCode
    }

    $postflight = & git -C $invocation.RepoPath config --get gitzilla.postDeployScript
    if ($postflight -and -not $invocation.DryRun) {
        $root = (& git -C $invocation.RepoPath rev-parse --show-toplevel).Trim()
        $path = [IO.Path]::GetFullPath((Join-Path $root ([string]$postflight)))
        if (-not $path.StartsWith($root.Replace('/', '\') + '\', [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $path)) { throw 'Invalid repository post-deployment check.' }
        $shell = & git -C $invocation.RepoPath config --get gitzilla.preDeployShell
        if (-not $shell) { $shell = 'pwsh.exe' }
        & $shell -NoProfile -File $path | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Public release verification failed. Inspect the deployed release before continuing.' }
    }

    if ($hasMessage) {
        $remotes = & git -C $invocation.RepoPath remote
        if ($remotes) {
            Write-Host 'Pushing commit...'
            Invoke-GitCommand -RepoPath $invocation.RepoPath -GitArguments @('push')
        }
        else { Write-Host 'FTP publication complete. No Git remote is configured; the commit is stored locally.' }
    }

    return 0
    } finally { if ($deploymentLock) { $deploymentLock.Dispose() } }
}

if ([string]::IsNullOrWhiteSpace($Command)) {
    Start-GitZillaUi
    exit 0
}

switch ($Command.ToLowerInvariant()) {
    'deploy' {
        exit (Invoke-Deploy -RawArguments $Arguments)
    }
    'connect' {
        exit (Invoke-GitZillaScript -ScriptName 'connect.ps1' -ForwardArguments $Arguments)
    }
    'remote' {
        exit (Invoke-GitZillaScript -ScriptName 'remote.ps1' -ForwardArguments $Arguments)
    }
    'init' {
        exit (Invoke-GitZillaScript -ScriptName 'init-project.ps1' -ForwardArguments $Arguments)
    }
    'init-project' {
        exit (Invoke-GitZillaScript -ScriptName 'init-project.ps1' -ForwardArguments $Arguments)
    }
    'install-hook' {
        exit (Invoke-GitZillaScript -ScriptName 'install-hook.ps1' -ForwardArguments $Arguments)
    }
    'ui' {
        Start-GitZillaUi
        exit 0
    }
    'help' {
        Show-Usage
        exit 0
    }
    '--help' {
        Show-Usage
        exit 0
    }
    '-help' {
        Show-Usage
        exit 0
    }
    '-h' {
        Show-Usage
        exit 0
    }
    '/?' {
        Show-Usage
        exit 0
    }
    default {
        Write-Error "Unknown GitZilla command: $Command"
        Show-Usage
        exit 1
    }
}
