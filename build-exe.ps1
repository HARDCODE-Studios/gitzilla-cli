[CmdletBinding()]
param(
    [string]$OutputDir = 'dist',
    [string]$PackageName = 'GitZilla',
    [string]$Version = '1.0.0',
    [switch]$Zip,
    [switch]$IncludeConfig,
    [switch]$BundleWinScp = $true,
    [string]$WinScpSourcePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Ensure-Ps2Exe {
    if (Get-Command -Name Invoke-ps2exe -ErrorAction SilentlyContinue) {
        return
    }

    $module = Get-Module -ListAvailable -Name ps2exe | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $module) {
        Write-Host 'Installing ps2exe from PowerShell Gallery for the current user...'
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force | Out-Null
        $psGallery = Get-PSRepository -Name PSGallery -ErrorAction SilentlyContinue
        if ($psGallery -and $psGallery.InstallationPolicy -ne 'Trusted') {
            Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
        }
        Install-Module -Name ps2exe -Scope CurrentUser -Force -AllowClobber
    }

    Import-Module ps2exe -ErrorAction Stop
}

function Copy-RequiredFiles {
    param(
        [string]$DestinationRoot,
        [bool]$CopyConfig
    )

    $files = @(
        'GitZilla.cmd',
        'connect.ps1',
        'connect-ui.ps1',
        'deploy.ps1',
        'remote.ps1',
        'gitzilla.ps1',
        'import-filezilla.ps1',
        'init-project.ps1',
        'install-hook.ps1',
        'launch-gitzilla.vbs',
        'protect-project-password.ps1',
        'LICENSE',
        'README.md',
        'RELEASE_NOTES.md',
        'gitzilla.config.example.json'
    )

    if ($CopyConfig -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'gitzilla.config.json'))) {
        $files += 'gitzilla.config.json'
    }

    foreach ($file in $files) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination (Join-Path $DestinationRoot $file) -Force
    }

    $assetNames = @(
        'gitzilla-favicon.png',
        'gitzilla-favicon-32.png',
        'gitzilla-title-text.png',
        'gitzilla-header-icon.png',
        'gitzilla-text-source.png',
        'gitzilla-logo.svg',
        'gitzilla-favicon.svg'
    )

    $assetsSource = Join-Path $PSScriptRoot 'assets'
    if (Test-Path -LiteralPath $assetsSource) {
        $assetsDestination = Join-Path $DestinationRoot 'assets'
        New-Item -ItemType Directory -Path $assetsDestination -Force | Out-Null

        foreach ($assetName in $assetNames) {
            $assetPath = Join-Path $assetsSource $assetName
            if (Test-Path -LiteralPath $assetPath) {
                Copy-Item -LiteralPath $assetPath -Destination (Join-Path $assetsDestination $assetName) -Force
            }
        }
    }
}

function Resolve-WinScpSourcePath {
    param([string]$RequestedPath)

    $candidates = @()

    if ($RequestedPath) {
        $candidates += $RequestedPath
    }

    $candidates += @(
        'C:\Program Files (x86)\WinSCP\WinSCP.com',
        'C:\Program Files\WinSCP\WinSCP.com',
        (Join-Path $env:LOCALAPPDATA 'Programs\WinSCP\WinSCP.com')
    )

    foreach ($candidate in $candidates | Select-Object -Unique) {
        if (-not $candidate) {
            continue
        }

        if (Test-Path -LiteralPath $candidate -PathType Container) {
            $winscpCom = Join-Path $candidate 'WinSCP.com'
            if (Test-Path -LiteralPath $winscpCom) {
                return [System.IO.Path]::GetFullPath($candidate)
            }
        }

        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return Split-Path -Parent ([System.IO.Path]::GetFullPath($candidate))
        }
    }

    return $null
}

function Resolve-IconSourcePath {
    $candidates = @(
        'assets\gitzilla-app-icon-256.png.tmp.png',
        'assets\gitzilla-favicon.png',
        'assets\gitzilla-favicon-32.png',
        'assets\gitzilla-lockup-source.png',
        'assets\gitzilla-logo-source.png',
        'assets\gitzilla-app-icon-256.png',
        'assets\gitzilla-icon-256.png'
    )

    foreach ($candidate in $candidates) {
        $fullPath = Join-Path $PSScriptRoot $candidate
        if (Test-Path -LiteralPath $fullPath -PathType Leaf) {
            return $fullPath
        }
    }

    throw 'No suitable GitZilla icon source was found in assets.'
}

function New-IcoFromPng {
    param(
        [string]$PngPath,
        [string]$IcoPath
    )

    if (-not (Test-Path -LiteralPath $PngPath -PathType Leaf)) {
        throw "PNG icon source not found: $PngPath"
    }

    $pngBytes = [System.IO.File]::ReadAllBytes($PngPath)
    $fileStream = [System.IO.File]::Open($IcoPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
    $writer = New-Object System.IO.BinaryWriter($fileStream)

    try {
        $writer.Write([UInt16]0)
        $writer.Write([UInt16]1)
        $writer.Write([UInt16]1)
        $writer.Write([byte]0)
        $writer.Write([byte]0)
        $writer.Write([byte]0)
        $writer.Write([byte]0)
        $writer.Write([UInt16]1)
        $writer.Write([UInt16]32)
        $writer.Write([UInt32]$pngBytes.Length)
        $writer.Write([UInt32]22)
        $writer.Write($pngBytes)
    }
    finally {
        $writer.Dispose()
        $fileStream.Dispose()
    }
}

function Copy-WinScpBundle {
    param(
        [string]$DestinationRoot,
        [string]$RequestedPath
    )

    $sourceDir = Resolve-WinScpSourcePath -RequestedPath $RequestedPath
    if (-not $sourceDir) {
        throw 'BundleWinScp was requested, but no WinSCP installation was found. Install WinSCP first or pass -WinScpSourcePath.'
    }

    $destinationDir = Join-Path $DestinationRoot 'tools\WinSCP'
    New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null

    $requiredFiles = @(
        'WinSCP.com',
        'WinSCP.exe',
        'license.txt'
    )

    foreach ($fileName in $requiredFiles) {
        $sourceFile = Join-Path $sourceDir $fileName
        if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) {
            throw "Required WinSCP file was not found: $sourceFile"
        }

        Copy-Item -LiteralPath $sourceFile -Destination (Join-Path $destinationDir $fileName) -Force
    }

    Write-Host "Bundled WinSCP from $sourceDir"
}

Ensure-Ps2Exe

if ([System.IO.Path]::IsPathRooted($OutputDir)) {
    $resolvedOutputDir = [System.IO.Path]::GetFullPath($OutputDir)
} else {
    $resolvedOutputDir = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot $OutputDir))
}
$packageRoot = Join-Path $resolvedOutputDir $PackageName

if (Test-Path -LiteralPath $packageRoot) {
    Remove-Item -LiteralPath $packageRoot -Recurse -Force
}

New-Item -ItemType Directory -Path $packageRoot -Force | Out-Null

$sourceScript = Join-Path $PSScriptRoot 'connect-ui.ps1'
$exePath = Join-Path $packageRoot "$PackageName.exe"
$tempIconPath = Join-Path ([System.IO.Path]::GetTempPath()) ("GitZilla-{0}.ico" -f ([guid]::NewGuid().ToString('N')))
$iconSourcePath = Resolve-IconSourcePath

New-IcoFromPng -PngPath $iconSourcePath -IcoPath $tempIconPath

try {
    Write-Host "Compiling $sourceScript to $exePath"
    Invoke-ps2exe `
        -inputFile $sourceScript `
        -outputFile $exePath `
        -iconFile $tempIconPath `
        -noConsole `
        -title 'GitZilla' `
        -product 'GitZilla' `
        -company 'Hardcode Studios' `
        -version $Version `
        -requireAdmin:$false | Out-Null
}
finally {
    if (Test-Path -LiteralPath $tempIconPath) {
        Remove-Item -LiteralPath $tempIconPath -Force
    }
}

Copy-RequiredFiles -DestinationRoot $packageRoot -CopyConfig $IncludeConfig.IsPresent

if ($BundleWinScp) {
    Copy-WinScpBundle -DestinationRoot $packageRoot -RequestedPath $WinScpSourcePath
}

$launcherPath = Join-Path $packageRoot 'Launch GitZilla.cmd'
$launcherContents = @(
    '@echo off',
    'start "" "%~dp0GitZilla.exe"'
) -join [Environment]::NewLine
[System.IO.File]::WriteAllText($launcherPath, $launcherContents)

if ($Zip) {
    $zipPath = Join-Path $resolvedOutputDir "$PackageName-$Version.zip"
    if (Test-Path -LiteralPath $zipPath) {
        Remove-Item -LiteralPath $zipPath -Force
    }

    Compress-Archive -Path (Join-Path $packageRoot '*') -DestinationPath $zipPath
    Write-Host "Created package archive: $zipPath"
}

Write-Host "Packaged GitZilla app folder: $packageRoot"
