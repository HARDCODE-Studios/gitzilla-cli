[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $root 'GitZilla.cmd'

function Assert-Contains {
    param([string]$Output, [string]$Pattern)
    if ($Output -notmatch $Pattern) {
        throw "Expected pattern '$Pattern' in output: $Output"
    }
}

function Assert-NotContains {
    param([string]$Output, [string]$Pattern)
    if ($Output -match $Pattern) {
        throw "Unexpected pattern '$Pattern' in output: $Output"
    }
}

function Invoke-TestGit {
    param([string[]]$GitArguments)
    & git -C $fixtureRepo @GitArguments
    if ($LASTEXITCODE -ne 0) { throw "Git fixture command failed: $($GitArguments -join ' ')" }
}

function Invoke-Cli {
    param([string[]]$CliArguments, [int]$ExpectedExit = 0)
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $result = @(& $cli @CliArguments 2>&1)
        $exitCode = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previous }
    $output = ($result | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
    if ($exitCode -ne $ExpectedExit) {
        throw "Expected CLI exit $ExpectedExit, got $exitCode. Output: $output"
    }
    return $output
}

function Invoke-Preview {
    param([string[]]$ModeArguments)
    $cliArguments = @('deploy') + $ModeArguments + @('-RepoPath', $fixtureRepo, '-ConfigPath', $configPath, '-DryRun')
    return Invoke-Cli -CliArguments $cliArguments
}

# Parse every application script with Windows PowerShell's own parser.
Get-ChildItem -LiteralPath $root -Filter '*.ps1' -File | ForEach-Object {
    $tokens = $null
    $parseErrors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$tokens, [ref]$parseErrors) | Out-Null
    if ($parseErrors.Count -gt 0) { throw "PowerShell parse errors in $($_.Name): $($parseErrors -join '; ')" }
}
Write-Host 'PASS: PowerShell scripts parse.'

$help = Invoke-Cli -CliArguments @('help')
Assert-Contains $help 'GitZilla CLI'
Assert-Contains $help 'gitzilla deploy'
Write-Host 'PASS: CLI help.'

# Isolated synthetic data only. No remote is configured, no GitZilla profile is read,
# no WinSCP process should run, and every deployment command is a dry run.
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixtureName = "GitZilla tests $([guid]::NewGuid().ToString('N'))"
$fixture = Join-Path $tempRoot $fixtureName
try {
    $fixtureRepo = Join-Path $fixture 'Example repo'
    $configPath = Join-Path $fixture 'fixture.json'
    $hooks = Join-Path $fixture 'empty-hooks'
    New-Item -ItemType Directory -Path $fixtureRepo, $hooks -Force | Out-Null
    Invoke-TestGit @('init', '--quiet', '--template=')
    Invoke-TestGit @('config', '--local', 'core.hooksPath', $hooks)
    Invoke-TestGit @('config', '--local', 'user.name', 'GitZilla Test')
    Invoke-TestGit @('config', '--local', 'user.email', 'fixture@example.invalid')
    Invoke-TestGit @('config', '--local', 'commit.gpgSign', 'false')
    Set-Content -LiteralPath (Join-Path $fixtureRepo 'old.txt') -Value 'old' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $fixtureRepo 'keep.txt') -Value 'unchanged' -Encoding UTF8
    Invoke-TestGit @('add', 'old.txt', 'keep.txt')
    Invoke-TestGit @('commit', '--quiet', '-m', 'Create test fixture')

    @{
        winScpPath = (Join-Path $fixture 'never-run.exe')
        defaults = @{ protocol = 'ftp'; port = 21; remotePath = '/example' }
        projects = @{
            fixture = @{
                repoPath = $fixtureRepo
                host = 'example.invalid'
                username = 'fixture'
                password = 'fixture-password-not-real'
            }
        }
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $configPath -Encoding UTF8

    $clean = Invoke-Preview @('staged')
    Assert-Contains $clean 'No changed files found'
    Write-Host 'PASS: clean staged preview.'

    New-Item -ItemType Directory -Path (Join-Path $fixtureRepo 'assets') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $fixtureRepo 'assets\new file.txt') -Value 'new fixture' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $fixtureRepo '.htaccess') -Value 'Options -Indexes' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $fixtureRepo '.env') -Value 'DUMMY=NOT_A_SECRET' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $fixtureRepo 'unstaged.txt') -Value 'not selected' -Encoding UTF8
    Invoke-TestGit @('add', 'assets/new file.txt', '.htaccess', '.env')
    Invoke-TestGit @('rm', '--quiet', 'old.txt')

    $preview = Invoke-Preview @('staged')
    Assert-Contains $preview 'Dry run only'
    Assert-Contains $preview 'UPLOAD: assets[/\\]new file\.txt'
    Assert-Contains $preview 'UPLOAD: \.htaccess'
    Assert-Contains $preview '/example/assets/new file\.txt'
    Assert-Contains $preview 'DELETE NOT SENT: old\.txt'
    Assert-Contains $preview 'Remote deletes: disabled'
    Assert-Contains $preview 'fixture:\*\*\*@example\.invalid'
    Assert-NotContains $preview 'fixture-password-not-real|unstaged\.txt|keep\.txt|UPLOAD: \.env'
    Assert-NotContains $preview '(?m)^\s*rm\s'
    Write-Host 'PASS: staging, nested paths, protection files, secret redaction and default delete protection.'

    $deletePreview = Invoke-Preview @('staged', '-AllowRemoteDeletes')
    Assert-Contains $deletePreview 'Remote deletes: enabled'
    Assert-Contains $deletePreview '(?m)^\s*rm "/example/old\.txt"'
    Write-Host 'PASS: explicit deletion is displayed in preview only.'

    # A dry run may not commit or push, even when the caller supplies a message.
    $before = (& git -C $fixtureRepo rev-parse HEAD).Trim()
    $invalid = Invoke-Cli -CliArguments @('deploy', 'staged', '-RepoPath', $fixtureRepo, '-ConfigPath', $configPath,
        '-DryRun', '-m', 'Should never commit') -ExpectedExit 1
    Assert-Contains $invalid 'cannot be combined with -DryRun'
    $after = (& git -C $fixtureRepo rev-parse HEAD).Trim()
    if ($before -ne $after) { throw 'Dry run changed HEAD.' }
    if (Test-Path -LiteralPath (Join-Path $fixtureRepo '.git\gitzilla-deploy-state.json')) {
        throw 'Dry run wrote a deployment ledger.'
    }
    Write-Host 'PASS: dry-run commit/push guard and unchanged deployment state.'

    Invoke-TestGit @('commit', '--quiet', '-m', 'Change fixture')
    $head = Invoke-Preview @('head')
    Assert-Contains $head 'Mode: head'
    Assert-Contains $head 'UPLOAD: assets[/\\]new file\.txt'
    Assert-Contains $head 'DELETE NOT SENT: old\.txt'
    Assert-NotContains $head 'UPLOAD: \.env|unstaged\.txt|keep\.txt'
    Write-Host 'PASS: HEAD preview.'

    $range = Invoke-Preview @('past1')
    Assert-Contains $range 'Mode: range'
    Assert-Contains $range 'UPLOAD: assets[/\\]new file\.txt'
    Assert-Contains $range 'DELETE NOT SENT: old\.txt'
    Write-Host 'PASS: commit-range preview.'
}
finally {
    # Delete only the exact GUID-named directory this test created, under temp.
    if (Test-Path -LiteralPath $fixture) {
        $resolved = [IO.Path]::GetFullPath((Resolve-Path -LiteralPath $fixture).Path)
        $expected = [IO.Path]::GetFullPath((Join-Path $tempRoot $fixtureName))
        if ($resolved -ne $expected -or (Split-Path -Leaf $resolved) -ne $fixtureName) {
            throw 'Refusing to clean an unexpected fixture path.'
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host 'GitZilla offline smoke tests passed.'
