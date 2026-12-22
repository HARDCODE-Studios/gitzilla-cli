[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Project,

    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $ConfigPath) {
    $ConfigPath = Join-Path $PSScriptRoot 'gitzilla.config.json'
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Config file not found: $ConfigPath"
}

$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$projectProperty = $config.projects.PSObject.Properties[$Project]
if (-not $projectProperty) {
    throw "Project '$Project' was not found in $ConfigPath"
}

$projectConfig = $projectProperty.Value
$passwordProperty = $projectConfig.PSObject.Properties['password']
if (-not $passwordProperty -or [string]::IsNullOrWhiteSpace([string]$passwordProperty.Value)) {
    throw "Project '$Project' does not have a plain-text password to protect."
}

$envName = 'GITZILLA_' + (($Project.ToUpperInvariant() -replace '[^A-Z0-9]+', '_').Trim('_')) + '_FTP_PASSWORD'
$passwordValue = [string]$passwordProperty.Value

[Environment]::SetEnvironmentVariable($envName, $passwordValue, 'User')

$projectConfig | Add-Member -NotePropertyName passwordEnv -NotePropertyValue $envName -Force
$projectConfig.PSObject.Properties.Remove('password')

$config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8

Write-Host "Stored password for '$Project' in user environment variable $envName and updated $ConfigPath"
