[CmdletBinding()]
param(
    [string]$RepoPath = (Get-Location).Path,

    [string]$ConfigPath,

    [string]$Project,

    [string]$FromProject,

    [string]$FromHost,

    [string]$FromDisplayName,

    [string]$RemotePath,

    [string]$LocalRoot,

    [string[]]$ExtraDeployPaths,

    [string]$DeployTargetsJson,
    [string]$DeployTargetsJsonBase64,

    $AllowRemoteDeletes,

    [switch]$ClearRemotePath,

    [switch]$ClearLocalRoot,

    [switch]$ClearExtraDeployPaths,

    $InstallHook = $true
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
trap {
    Write-Host $_.Exception.Message
    exit 1
}

if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot 'gitzilla.config.json'
}

function Get-RepoRoot {
    param([string]$WorkingDirectory)

    if (-not (Test-Path -LiteralPath $WorkingDirectory -PathType Container)) {
        throw "Repo folder does not exist: $WorkingDirectory"
    }

    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & git -C $WorkingDirectory rev-parse --show-toplevel 2>&1
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($LASTEXITCODE -ne 0) {
        $message = (($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine).Trim()
        throw "Not a git repository: $WorkingDirectory`n$message`nChoose a folder with a .git directory, or run git init in that folder first."
    }

    return ($output | Out-String).Trim()
}

function Get-ObjectPropertyValue {
    param(
        $Object,
        [string]$Name,
        $DefaultValue = $null
    )

    if ($null -eq $Object) {
        return $DefaultValue
    }

    $property = $Object.PSObject.Properties[$Name]
    if ($property) {
        return $property.Value
    }

    return $DefaultValue
}

function Convert-ToNullableBool {
    param($Value)

    if ($null -eq $Value) {
        return $null
    }

    if ($Value -is [bool]) {
        return [bool]$Value
    }

    $text = ([string]$Value).Trim()
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $null
    }

    if ($text -match '^\$(true|false)$') {
        $text = $Matches[1]
    }

    $parsed = $false
    if ([bool]::TryParse($text, [ref]$parsed)) {
        return $parsed
    }

    switch ($text.ToLowerInvariant()) {
        '1' { return $true }
        '0' { return $false }
        'yes' { return $true }
        'no' { return $false }
        'on' { return $true }
        'off' { return $false }
        default { throw "Boolean value must be true or false. Received: $Value" }
    }
}

function Convert-ToBool {
    param(
        $Value,
        [bool]$DefaultValue = $false
    )

    $converted = Convert-ToNullableBool -Value $Value
    if ($null -eq $converted) {
        return $DefaultValue
    }

    return [bool]$converted
}

function Normalize-Text {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ''
    }

    return (($Value.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-'))
}

function Get-LeafName {
    param([string]$Path)

    return (Split-Path -Path $Path.TrimEnd('\') -Leaf)
}

function Normalize-RepoPath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }

    $fullPath = ([System.IO.Path]::GetFullPath([string]$Path)).Replace('/', '\')
    return $fullPath.TrimEnd('\', '/')
}

function Find-AutoMatch {
    param(
        $ProjectsObject,
        [string]$RepoRoot,
        [string]$RequestedProject
    )

    $leaf = Get-LeafName -Path $RepoRoot
    $leafKey = Normalize-Text -Value $leaf
    $requestedKey = Normalize-Text -Value $RequestedProject
    $matches = New-Object System.Collections.Generic.List[object]

    foreach ($property in $ProjectsObject.PSObject.Properties) {
        $key = $property.Name
        $value = $property.Value
        $repoPath = Get-ObjectPropertyValue -Object $value -Name 'repoPath'
        $displayName = Get-ObjectPropertyValue -Object $value -Name 'displayName'
        $repoLeaf = if ($repoPath) { Get-LeafName -Path $repoPath } else { '' }
        $repoLeafKey = Normalize-Text -Value $repoLeaf
        $displayKey = Normalize-Text -Value $displayName

        $score = 0

        if ($RequestedProject -and $key -eq $RequestedProject) {
            $score = 100
        }
        elseif ($requestedKey -and $key -eq $requestedKey) {
            $score = 95
        }
        elseif ($repoPath -and (Normalize-RepoPath -Path $repoPath) -eq (Normalize-RepoPath -Path $RepoRoot)) {
            $score = 90
        }
        elseif ($key -eq $leafKey) {
            $score = 80
        }
        elseif ($repoLeafKey -eq $leafKey -and $leafKey) {
            $score = 70
        }
        elseif ($displayKey -eq $leafKey -and $leafKey) {
            $score = 60
        }

        if ($score -gt 0) {
            $matches.Add([pscustomobject]@{
                Key         = $key
                Score       = $score
                DisplayName = $displayName
                Host        = Get-ObjectPropertyValue -Object $value -Name 'host'
            })
        }
    }

    return $matches | Sort-Object -Property @{ Expression = 'Score'; Descending = $true }, @{ Expression = 'Key'; Descending = $false }
}

$resolvedRepoRoot = Normalize-RepoPath -Path (Get-RepoRoot -WorkingDirectory $RepoPath)
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$projectsObject = Get-ObjectPropertyValue -Object $config -Name 'projects'
$allowRemoteDeletesValue = Convert-ToNullableBool -Value $AllowRemoteDeletes
$installHookValue = Convert-ToBool -Value $InstallHook -DefaultValue $true

if ($null -eq $projectsObject) {
    throw "No projects were found in $ConfigPath"
}

$arguments = @(
    '-NoProfile',
    '-ExecutionPolicy', 'Bypass',
    '-File', (Join-Path $PSScriptRoot 'init-project.ps1'),
    '-RepoPath', $resolvedRepoRoot,
    '-ConfigPath', $ConfigPath
)

if ($Project) {
    $arguments += @('-Project', $Project)
}

if ($DeployTargetsJson) {
    $arguments += @('-DeployTargetsJson', $DeployTargetsJson)
}
elseif ($DeployTargetsJsonBase64) {
    $arguments += @('-DeployTargetsJsonBase64', $DeployTargetsJsonBase64)
}

if ($RemotePath) {
    $arguments += @('-RemotePath', $RemotePath)
}
elseif ($ClearRemotePath) {
    $arguments += '-ClearRemotePath'
}

if ($ExtraDeployPaths) {
    foreach ($extraDeployPath in @($ExtraDeployPaths)) {
        $arguments += @('-ExtraDeployPaths', $extraDeployPath)
    }
}
elseif ($ClearExtraDeployPaths) {
    $arguments += '-ClearExtraDeployPaths'
}

if ($LocalRoot) {
    $arguments += @('-LocalRoot', $LocalRoot)
}
elseif ($ClearLocalRoot) {
    $arguments += '-ClearLocalRoot'
}

if ($null -ne $allowRemoteDeletesValue) {
    $arguments += @('-AllowRemoteDeletes', $(if ($allowRemoteDeletesValue) { '1' } else { '0' }))
}

if (-not $installHookValue) {
    $arguments += '-InstallHook:$false'
}

if ($FromProject) {
    $normalizedSourceProjectKeys = @(
        $FromProject -split '\s*,\s*' |
        Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
        ForEach-Object { [string]$_ }
    )

    if ($normalizedSourceProjectKeys.Count -gt 0) {
        $arguments += @('-FromProject', ($normalizedSourceProjectKeys -join ','))
    }
}
elseif ($FromHost) {
    $arguments += @('-FromHost', $FromHost)
}
elseif ($FromDisplayName) {
    $arguments += @('-FromDisplayName', $FromDisplayName)
}
elseif ($DeployTargetsJson -or $DeployTargetsJsonBase64) {
    # The UI already chose the exact saved FTP targets to link, so do not
    # fall back to repo-name auto-matching here.
}
else {
    $matches = @(Find-AutoMatch -ProjectsObject $projectsObject -RepoRoot $resolvedRepoRoot -RequestedProject $Project)

    if ($matches.Count -eq 1) {
        $match = $matches[0]
        Write-Host "Matched current repo to existing GitZilla project '$($match.Key)'"
        if ($match.DisplayName) {
            Write-Host "Display name: $($match.DisplayName)"
        }
        if ($match.Host) {
            Write-Host "Host: $($match.Host)"
        }

        if (-not $Project) {
            $arguments += @('-Project', $match.Key)
        }
        $arguments += @('-FromProject', $match.Key)
    }
    elseif ($matches.Count -gt 1) {
        Write-Host 'Multiple possible GitZilla matches were found for this repo:'
        $matches | Select-Object -First 5 | ForEach-Object {
            Write-Host (" - {0} ({1}) [{2}]" -f $_.Key, $_.DisplayName, $_.Host)
        }
        throw 'Run connect.ps1 again with -FromProject, -FromHost, or -FromDisplayName to choose the right FTP entry.'
    }
    else {
        Write-Host 'No saved FTP match was found automatically.'
        Write-Host 'A local GitZilla project entry can still be created, but you will need to add FTP details before deploys can work.'
    }
}

& powershell.exe @arguments
if ($LASTEXITCODE -ne 0) {
    throw "GitZilla connect failed with exit code $LASTEXITCODE."
}
