[CmdletBinding()]
param(
    [string]$Version = '1.0.0',
    [string]$PackageName = 'GitZilla',
    [string]$OutputDir = 'dist',
    [string]$ZipPath,
    [string]$OutputFile,
    [switch]$RebuildZip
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

function Resolve-FullPath {
    param([string]$PathValue)

    if ([System.IO.Path]::IsPathRooted($PathValue)) {
        return [System.IO.Path]::GetFullPath($PathValue)
    }

    return [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot $PathValue))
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

Ensure-Ps2Exe

$resolvedOutputDir = Resolve-FullPath -PathValue $OutputDir
New-Item -ItemType Directory -Path $resolvedOutputDir -Force | Out-Null

if (-not $ZipPath) {
    $ZipPath = Join-Path $resolvedOutputDir "$PackageName-$Version.zip"
}
else {
    $ZipPath = Resolve-FullPath -PathValue $ZipPath
}

if ($RebuildZip -or -not (Test-Path -LiteralPath $ZipPath)) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build-exe.ps1') -Version $Version -Zip
    if ($LASTEXITCODE -ne 0) {
        throw "Portable package build failed with exit code $LASTEXITCODE."
    }
}

if (-not (Test-Path -LiteralPath $ZipPath -PathType Leaf)) {
    throw "Package zip not found: $ZipPath"
}

if (-not $OutputFile) {
    $OutputFile = Join-Path $resolvedOutputDir "$PackageName-$Version-Setup.exe"
}
else {
    $OutputFile = Resolve-FullPath -PathValue $OutputFile
}

$zipBytes = [System.IO.File]::ReadAllBytes($ZipPath)
$bundleHash = [System.BitConverter]::ToString(([System.Security.Cryptography.SHA256]::Create().ComputeHash($zipBytes))).Replace('-', '').ToLowerInvariant()
$appFileName = "$PackageName.exe"
$tempScriptPath = Join-Path ([System.IO.Path]::GetTempPath()) ("GitZilla-singlefile-{0}.ps1" -f ([guid]::NewGuid().ToString('N')))
$tempIconPath = Join-Path ([System.IO.Path]::GetTempPath()) ("GitZilla-singlefile-{0}.ico" -f ([guid]::NewGuid().ToString('N')))
$iconSourcePath = Resolve-IconSourcePath
$embeddedZipRelativePath = ".\\embedded\\$PackageName-$Version-$bundleHash.zip"

New-IcoFromPng -PngPath $iconSourcePath -IcoPath $tempIconPath

$bootstrapScript = @"
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
`$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression.FileSystem

`$bundleHash = '$bundleHash'
`$packageName = '$PackageName'
`$packageVersion = '$Version'
`$appFileName = '$appFileName'
`$embeddedZipPath = Join-Path [System.AppDomain]::CurrentDomain.BaseDirectory 'embedded\$PackageName-$Version-$bundleHash.zip'

function Ensure-ExpandedPackage {
    `$root = Join-Path `$env:LOCALAPPDATA "`$packageName\bundles"
    `$targetDir = Join-Path `$root "`$packageVersion-`$bundleHash"
    `$markerPath = Join-Path `$targetDir '.bundle-ready'
    `$exePath = Join-Path `$targetDir `$appFileName

    if ((Test-Path -LiteralPath `$markerPath) -and (Test-Path -LiteralPath `$exePath)) {
        return `$exePath
    }

    `$stagingDir = Join-Path `$root ("staging-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path `$stagingDir -Force | Out-Null

    try {
        `$extractDir = Join-Path `$stagingDir 'app'
        [System.IO.Compression.ZipFile]::ExtractToDirectory(`$embeddedZipPath, `$extractDir)

        New-Item -ItemType Directory -Path `$root -Force | Out-Null
        if (Test-Path -LiteralPath `$targetDir) {
            Remove-Item -LiteralPath `$targetDir -Recurse -Force
        }

        Move-Item -LiteralPath `$extractDir -Destination `$targetDir
        [System.IO.File]::WriteAllText(`$markerPath, `$bundleHash)
        return (Join-Path `$targetDir `$appFileName)
    }
    finally {
        if (Test-Path -LiteralPath `$stagingDir) {
            Remove-Item -LiteralPath `$stagingDir -Recurse -Force
        }
    }
}

`$resolvedExePath = Ensure-ExpandedPackage
if (-not (Test-Path -LiteralPath `$resolvedExePath)) {
    throw "GitZilla launcher could not find the extracted app at `$resolvedExePath"
}

Start-Process -FilePath `$resolvedExePath | Out-Null
"@

[System.IO.File]::WriteAllText($tempScriptPath, $bootstrapScript, [System.Text.Encoding]::UTF8)

try {
    Write-Host "Compiling single-file launcher to $OutputFile"
    Invoke-ps2exe `
        -inputFile $tempScriptPath `
        -outputFile $OutputFile `
        -embedFiles @{ $embeddedZipRelativePath = $ZipPath } `
        -iconFile $tempIconPath `
        -noConsole `
        -title 'GitZilla' `
        -product 'GitZilla' `
        -company 'Hardcode Studios' `
        -description 'Single-file GitZilla launcher with embedded portable package' `
        -version $Version `
        -requireAdmin:$false | Out-Null
}
finally {
    if (Test-Path -LiteralPath $tempScriptPath) {
        Remove-Item -LiteralPath $tempScriptPath -Force
    }

    if (Test-Path -LiteralPath $tempIconPath) {
        Remove-Item -LiteralPath $tempIconPath -Force
    }
}

Write-Host "Created single-file launcher: $OutputFile"
