[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('list', 'download', 'delete')]
    [string]$Action,

    [Parameter(Position = 1)]
    [string]$Path,

    [string]$RepoPath = (Get-Location).Path,

    [string]$ConfigPath,

    [string]$Project,

    [string]$Target,

    # Optional repository-relative archive location. Use this when retrieving
    # production-only files so they never land beside deployable application code.
    [string]$ArchiveRoot,

    [switch]$ConfirmDelete,

    [switch]$Recursive,

    [ValidateRange(1, 100000)]
    [int]$MaxEntries = 10000,

    [ValidateRange(0, 60000)]
    [int]$DelayMilliseconds = 500,

    [ValidateRange(1, 10000)]
    [int]$MaxDirectories = 1000
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Show-RemoteUsage {
    @(
        'Usage:',
        '  gitzilla remote list [remote-path] [-Recursive] [-MaxEntries 10000] [-DelayMilliseconds 500] [-MaxDirectories 1000] [-RepoPath path] [-Project name] [-Target name]',
        '  gitzilla remote download <remote-path> [-ArchiveRoot path] [-RepoPath path] [-Project name] [-Target name]',
        '  gitzilla remote delete <remote-path> -ConfirmDelete [-RepoPath path] [-Project name] [-Target name]',
        '',
        'Remote paths are relative to the configured remotePath unless they begin with /.',
        'delete removes a file, an empty folder, or a folder and its contents.',
        'Use -Recursive to inventory every accessible file and directory below a path.',
        'Recursive audits wait 500ms between directories and have entry/directory limits by default.',
        'Downloads are kept inside the repo localRoot (or repo root) at the same relative path.',
        'Use -ArchiveRoot for a repository-relative, Git-ignored quarantine folder.',
        'When a repo has multiple deploy targets, download requires -Target.'
    ) -join [Environment]::NewLine | Write-Host
}

function Normalize-RemotePath {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($part in $Value.Replace('\', '/').Split('/')) {
        if ([string]::IsNullOrWhiteSpace($part) -or $part -eq '.') { continue }
        if ($part -eq '..') { throw 'Remote paths cannot contain "..".' }
        $parts.Add($part)
    }
    return '/' + ($parts -join '/')
}

function Get-RemotePathWithinBase {
    param([string]$BasePath, [string]$RequestedPath, [switch]$AllowBase)

    $base = (Normalize-RemotePath -Value $BasePath).TrimEnd('/')
    if ([string]::IsNullOrWhiteSpace($base)) { $base = '/' }
    if ([string]::IsNullOrWhiteSpace($RequestedPath)) {
        if ($AllowBase) { return $base }
        throw 'A remote path is required for download.'
    }

    $requested = [string]$RequestedPath
    $candidate = if ($requested.StartsWith('/')) {
        Normalize-RemotePath -Value $requested
    }
    else {
        Normalize-RemotePath -Value (($base.TrimEnd('/') + '/') + $requested)
    }
    $basePrefix = if ($base -eq '/') { '/' } else { $base + '/' }
    if ($candidate -ne $base -and -not $candidate.StartsWith($basePrefix, [System.StringComparison]::Ordinal)) {
        throw "Remote path '$RequestedPath' is outside the configured remotePath '$base'."
    }
    return $candidate
}

function Get-DownloadRoot {
    param([string]$RepoRoot, $Settings, [string]$ArchiveRoot)

    $localRoot = if ($ArchiveRoot) {
        if ([IO.Path]::IsPathRooted($ArchiveRoot)) { throw 'ArchiveRoot must be relative to the repository.' }
        Normalize-RelativeSubpath -Path $ArchiveRoot
    }
    else {
        Normalize-RelativeSubpath -Path ([string](Get-ObjectPropertyValue -Object $Settings -Name 'localRoot'))
    }
    if ($localRoot -match '(^|\\)\.\.($|\\)') { throw 'localRoot cannot contain "..".' }
    $root = if ($localRoot) { Join-Path $RepoRoot $localRoot } else { $RepoRoot }
    $fullRoot = [IO.Path]::GetFullPath($root)
    $repoPrefix = [IO.Path]::GetFullPath($RepoRoot).TrimEnd('\') + '\'
    if ($fullRoot -ne $repoPrefix.TrimEnd('\') -and -not $fullRoot.StartsWith($repoPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The download destination must stay inside the repository.'
    }
    return $fullRoot
}

function Get-RelativeRemotePath {
    param([string]$BasePath, [string]$RemotePath)
    $base = (Normalize-RemotePath -Value $BasePath).TrimEnd('/')
    if ($base -eq '/') { return $RemotePath.TrimStart('/') }
    if ($RemotePath -eq $base) { return '' }
    return $RemotePath.Substring($base.Length).TrimStart('/')
}

function Show-RecursiveRemoteInventory {
    param(
        [string]$RootPath,
        [string]$WinScpExecutable,
        $Settings,
        [int]$EntryLimit,
        [int]$Delay,
        [int]$DirectoryLimit
    )

    $directories = New-Object System.Collections.Generic.Queue[string]
    $visitedDirectories = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::Ordinal)
    $directories.Enqueue($RootPath)
    [void]$visitedDirectories.Add($RootPath)
    $entryCount = 0
    $directoryCount = 0
    $truncated = $false

    while ($directories.Count -gt 0 -and -not $truncated) {
        if ($directoryCount -ge $DirectoryLimit) {
            Write-Warning "Inventory stopped at the MaxDirectories limit of $DirectoryLimit. Re-run with -MaxDirectories <larger number> to continue the audit."
            break
        }
        $directory = $directories.Dequeue()
        if ($directoryCount -gt 0 -and $Delay -gt 0) {
            Start-Sleep -Milliseconds $Delay
        }
        $directoryCount++
        try {
            $entries = @(Get-WinScpDirectoryListing -Directory $directory -WinScpExecutable $WinScpExecutable -Settings $Settings)
        }
        catch {
            Write-Warning "Could not list '$directory': $($_.Exception.Message)"
            continue
        }

        foreach ($entry in $entries) {
            $entryCount++
            $kind = if ($entry.IsDirectory) { 'DIR ' } else { 'FILE' }
            $details = if ($entry.IsDirectory) { '' } elseif ($entry.Size) { " ($($entry.Size) bytes)" } else { '' }
            $modified = if ($entry.Modified) { " [modified $($entry.Modified)]" } else { '' }
            Write-Host ("{0} {1}{2}{3}" -f $kind, $entry.FullName, $details, $modified)
            if ($entryCount -ge $EntryLimit) {
                $truncated = $true
                break
            }
            if ($entry.IsDirectory -and $visitedDirectories.Add($entry.FullName)) {
                $directories.Enqueue($entry.FullName)
            }
        }
    }

    if ($truncated) {
        Write-Warning "Inventory stopped at the MaxEntries limit of $EntryLimit. Re-run with -MaxEntries <larger number> to continue the audit."
    }
    Write-Host "Recursive inventory complete: $entryCount item(s) across $directoryCount directories."
}

if ([string]::IsNullOrWhiteSpace($Action)) {
    Show-RemoteUsage
    exit 1
}

# deploy.ps1 is dot-sourced for its shared helpers. Its parameter block uses
# names that overlap this command's parameters, so retain our caller-provided
# values before loading it.
$remoteAction = $Action
$remotePathArgument = $Path
$remoteRepoPath = $RepoPath
$remoteConfigPath = $ConfigPath
$remoteProject = $Project
$remoteTarget = $Target
$remoteArchiveRoot = $ArchiveRoot
$remoteConfirmDelete = $ConfirmDelete
$remoteRecursive = $Recursive
$remoteMaxEntries = $MaxEntries
$remoteDelayMilliseconds = $DelayMilliseconds
$remoteMaxDirectories = $MaxDirectories
. (Join-Path $PSScriptRoot 'deploy.ps1') -LoadHelpersOnly -ConfigPath $remoteConfigPath
$loadedConfigPath = $ConfigPath
$Action = $remoteAction
$Path = $remotePathArgument
$RepoPath = $remoteRepoPath
$ConfigPath = if ($remoteConfigPath) { $remoteConfigPath } else { $loadedConfigPath }
$Project = $remoteProject
$Target = $remoteTarget
$ArchiveRoot = $remoteArchiveRoot
$ConfirmDelete = $remoteConfirmDelete
$Recursive = $remoteRecursive
$MaxEntries = $remoteMaxEntries
$DelayMilliseconds = $remoteDelayMilliseconds
$MaxDirectories = $remoteMaxDirectories

$resolvedRepoRoot = Get-RepoRoot -WorkingDirectory $RepoPath
$config = Read-Config -Path $ConfigPath
$settings = Merge-ProjectSettings -Config $config -ResolvedRepoRoot $resolvedRepoRoot -ProjectName $Project
$targets = @(Resolve-DeployTargets -Config $config -ProjectSettings $settings)
if ($Target) {
    $targets = @($targets | Where-Object { [string](Get-ObjectPropertyValue -Object $_ -Name 'targetProjectName') -ieq $Target })
    if ($targets.Count -eq 0) { throw "Target '$Target' is not configured for project '$($settings.projectName)'." }
}
if ($Action -in @('download', 'delete') -and $targets.Count -ne 1) {
    throw "$Action requires exactly one target. Specify -Target when this repo has multiple deploy targets."
}
if ($Action -eq 'delete' -and -not $ConfirmDelete) {
    throw 'Remote deletion requires -ConfirmDelete.'
}

foreach ($targetSettings in $targets) {
    $remoteBasePath = [string](Get-ObjectPropertyValue -Object $targetSettings -Name 'remotePath')
    $remotePath = Get-RemotePathWithinBase -BasePath $remoteBasePath -RequestedPath $Path -AllowBase:($Action -eq 'list')
    if ($Action -eq 'delete' -and $remotePath -eq (Normalize-RemotePath -Value $remoteBasePath).TrimEnd('/')) {
        throw 'Refusing to delete the configured remote root.'
    }
    $label = Get-TargetLabelText -TargetSettings $targetSettings
    $winScpExecutable = Get-WinScpExecutable -Config $config -Settings $targetSettings
    $commands = New-Object System.Collections.Generic.List[string]
    $commands.Add('option batch abort')
    $commands.Add('option confirm off')
    $commands.Add((Get-OpenCommand -Settings $targetSettings))

    if ($Action -eq 'list') {
        if ($Recursive) {
            Write-Host "Recursively listing '$remotePath' on '$label' (entry limit: $MaxEntries; directory limit: $MaxDirectories; delay: ${DelayMilliseconds}ms)..."
            Show-RecursiveRemoteInventory -RootPath $remotePath -WinScpExecutable $winScpExecutable -Settings $targetSettings -EntryLimit $MaxEntries -Delay $DelayMilliseconds -DirectoryLimit $MaxDirectories
            continue
        }
        Write-Host "Listing '$remotePath' on '$label'..."
        $commands.Add("ls `"$remotePath`"")
    }
    elseif ($Action -eq 'delete') {
        $removalCommands = @(Get-RemotePathRemovalCommands -RemotePath $remotePath -WinScpExecutable $winScpExecutable -Settings $targetSettings)
        $folderCount = @($removalCommands | Where-Object { $_.StartsWith('rmdir ') }).Count
        $fileCount = @($removalCommands | Where-Object { $_.StartsWith('rm ') }).Count
        if ($folderCount -gt 0) {
            Write-Host "Deleting folder '$remotePath' on '$label' ($fileCount file(s), $folderCount folder(s))..."
        }
        else {
            Write-Host "Deleting '$remotePath' on '$label'..."
        }
        foreach ($removalCommand in $removalCommands) { $commands.Add($removalCommand) }
    }
    else {
        $downloadRoot = Get-DownloadRoot -RepoRoot $resolvedRepoRoot -Settings $targetSettings -ArchiveRoot $ArchiveRoot
        $relativePath = Get-RelativeRemotePath -BasePath $remoteBasePath -RemotePath $remotePath
        $localTarget = if ($relativePath) { Join-Path $downloadRoot ($relativePath.Replace('/', '\')) } else { $downloadRoot }
        $localParent = if ($relativePath) { Split-Path -Parent $localTarget } else { $downloadRoot }
        New-Item -ItemType Directory -Path $localParent -Force | Out-Null
        Write-Host "Downloading '$remotePath' into '$localParent'..."
        if ($relativePath) {
            $commands.Add("get -resume -preservetime `"$remotePath`" `"$localTarget`"")
        }
        else {
            $commands.Add("get -resume -preservetime `"$remotePath/*`" `"$downloadRoot`"")
        }
    }
    $commands.Add('exit')
    $null = Invoke-WinScpReadOperation -Commands $commands -WinScpExecutable $winScpExecutable -Settings $targetSettings
}
