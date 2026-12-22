[CmdletBinding()]
param(
    [ValidateSet('staged', 'head', 'range')]
    [string]$Mode = 'staged',

    [string]$RepoPath = (Get-Location).Path,

    [string]$ConfigPath,

    [string]$Project,

    [string]$FromRef,

    [string]$ToRef = 'HEAD',

    # Identifies the person or automation that initiated this deploy in the
    # completion notification.  If omitted, GitZilla uses GITZILLA_DEPLOY_AGENT,
    # then the commit author (when applicable), then the Windows user.
    [string]$InitiatedBy,

    [switch]$DryRun,

    [int]$PreviewCount = 0,

    [switch]$AllowRemoteDeletes,

    # Compatibility for older deploy callers. TLS is selected from the saved
    # project configuration and is opened with WinSCP's ftpes:// scheme.
    [switch]$ExplicitSsl,

    [switch]$PreflightComplete,

    # Lets other GitZilla commands reuse the connection and project-resolution
    # helpers without starting a deployment.
    [switch]$LoadHelpersOnly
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

if ($ExplicitSsl) {
    Write-Warning 'Ignoring legacy -ExplicitSsl. GitZilla uses the saved TLS setting and WinSCP ftpes:// (AUTH TLS).'
}

function Invoke-GitText {
    param(
        [string[]]$Arguments,
        [string]$WorkingDirectory
    )

    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & git -C $WorkingDirectory @Arguments 2>&1
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($LASTEXITCODE -ne 0) {
        $message = (($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine).Trim()
        throw "Git command failed: git -C `"$WorkingDirectory`" $($Arguments -join ' ')`n$message"
    }

    if ($output -is [System.Array]) {
        return ($output -join [Environment]::NewLine)
    }

    return [string]$output
}

function Get-RepoRoot {
    param([string]$WorkingDirectory)

    return (Invoke-GitText -WorkingDirectory $WorkingDirectory -Arguments @('rev-parse', '--show-toplevel')).Trim()
}

function Get-DeploymentLedgerPath {
    param([string]$RepoRoot)

    $gitPath = (Invoke-GitText -WorkingDirectory $RepoRoot -Arguments @('rev-parse', '--git-path', 'gitzilla-deploy-state.json')).Trim()
    if (-not [System.IO.Path]::IsPathRooted($gitPath)) {
        $gitPath = Join-Path $RepoRoot $gitPath
    }

    return [System.IO.Path]::GetFullPath($gitPath)
}

function Read-DeploymentLedger {
    param([string]$Path)

    if (Test-Path -LiteralPath $Path) {
        try { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { }
    }

    return [pscustomobject]@{ schemaVersion = 1; targets = [pscustomobject]@{} }
}

function Get-LedgerTarget {
    param($Ledger, [string]$TargetKey)

    $property = $Ledger.targets.PSObject.Properties[$TargetKey]
    if ($property) {
        return $property.Value
    }

    return $null
}

function Save-DeploymentLedger {
    param($Ledger, [string]$Path)

    $directory = Split-Path -Parent $Path
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $temporaryPath = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $Ledger | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $temporaryPath -Encoding UTF8
        Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath) { Remove-Item -LiteralPath $temporaryPath -Force }
    }
}

function Set-LedgerTargetSuccess {
    param($Ledger, [string]$TargetKey, [string]$Commit, [string]$RemotePath)

    $entry = [pscustomobject]@{
        lastSuccessfulCommit = $Commit
        lastSuccessfulAtUtc = [DateTime]::UtcNow.ToString('o')
        remotePath = $RemotePath
        lastError = $null
    }
    if ($Ledger.targets.PSObject.Properties[$TargetKey]) {
        $Ledger.targets.$TargetKey = $entry
    }
    else {
        $Ledger.targets | Add-Member -NotePropertyName $TargetKey -NotePropertyValue $entry
    }
}

function Test-GitAncestor {
    param([string]$RepoRoot, [string]$Ancestor, [string]$Descendant)

    & git -C $RepoRoot merge-base --is-ancestor $Ancestor $Descendant 2>$null
    return ($LASTEXITCODE -eq 0)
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

function Normalize-RepoPath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }

    return ([System.IO.Path]::GetFullPath([string]$Path)).Replace('/', '\').TrimEnd('\', '/')
}

function Get-BooleanSettingValue {
    param(
        $Object,
        [string]$Name,
        [bool]$DefaultValue = $false
    )

    $value = Get-ObjectPropertyValue -Object $Object -Name $Name -DefaultValue $null
    if ($null -eq $value) {
        return $DefaultValue
    }

    if ($value -is [bool]) {
        return [bool]$value
    }

    $text = [string]$value
    if ([string]::IsNullOrWhiteSpace($text)) {
        return $DefaultValue
    }

    $parsed = $false
    if ([bool]::TryParse($text, [ref]$parsed)) {
        return $parsed
    }

    switch ($text.Trim().ToLowerInvariant()) {
        '1' { return $true }
        '0' { return $false }
        'yes' { return $true }
        'no' { return $false }
        'on' { return $true }
        'off' { return $false }
        default { return $DefaultValue }
    }
}

function Show-GitZillaNotification {
    param(
        [string]$Title,
        [string]$Message,
        [string]$Details,
        [ValidateSet('Info', 'Warning', 'Error')]
        [string]$Level = 'Info'
    )

    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing

        $notifyIcon = New-Object System.Windows.Forms.NotifyIcon
        $notifyIcon.Visible = $true
        $notifyIcon.BalloonTipTitle = if ([string]::IsNullOrWhiteSpace($Title)) { 'GitZilla' } else { $Title }
        $notifyIcon.BalloonTipText = if ([string]::IsNullOrWhiteSpace($Message)) { 'Done.' } else { $Message }
        $notifyIcon.Icon = switch ($Level) {
            'Warning' { [System.Drawing.SystemIcons]::Warning }
            'Error' { [System.Drawing.SystemIcons]::Error }
            default { [System.Drawing.SystemIcons]::Information }
        }
        $notifyIcon.BalloonTipIcon = switch ($Level) {
            'Warning' { [System.Windows.Forms.ToolTipIcon]::Warning }
            'Error' { [System.Windows.Forms.ToolTipIcon]::Error }
            default { [System.Windows.Forms.ToolTipIcon]::Info }
        }

        $notificationState = [pscustomobject]@{ DetailsShown = $false }
        $showDetails = {
            if ($notificationState.DetailsShown) { return }
            $notificationState.DetailsShown = $true

            $dialog = New-Object System.Windows.Forms.Form
            $dialog.Text = if ([string]::IsNullOrWhiteSpace($Title)) { 'GitZilla deployment details' } else { $Title }
            $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
            $dialog.Size = New-Object System.Drawing.Size(720, 500)
            $dialog.MinimumSize = New-Object System.Drawing.Size(520, 360)
            $dialog.Icon = $notifyIcon.Icon

            $textBox = New-Object System.Windows.Forms.TextBox
            $textBox.Multiline = $true
            $textBox.ReadOnly = $true
            $textBox.ScrollBars = [System.Windows.Forms.ScrollBars]::Both
            $textBox.WordWrap = $false
            $textBox.Dock = [System.Windows.Forms.DockStyle]::Fill
            $textBox.Font = New-Object System.Drawing.Font('Consolas', 9)
            $textBox.Text = $Details
            $dialog.Controls.Add($textBox)

            [void]$dialog.ShowDialog()
            $dialog.Dispose()
        }
        $notifyIcon.add_BalloonTipClicked($showDetails)
        $notifyIcon.ShowBalloonTip(5000)
        # Keep the notification alive long enough to receive a click.  The
        # event loop is required for NotifyIcon callbacks in a console script.
        $until = [DateTime]::UtcNow.AddSeconds(6)
        while ([DateTime]::UtcNow -lt $until -and -not $notificationState.DetailsShown) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 50
        }
        $notifyIcon.Dispose()
    }
    catch {
        # Keep deploys non-blocking if desktop notifications are unavailable.
    }
}

function Get-DeploymentInitiator {
    param(
        [string]$ExplicitInitiator,
        [string]$RepoRoot,
        [string]$Commit
    )

    foreach ($candidate in @($ExplicitInitiator, $env:GITZILLA_DEPLOY_AGENT, $env:CODEX_AGENT_NAME, $env:AGENT_NAME)) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) {
            return $candidate.Trim()
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Commit)) {
        try {
            $author = (Invoke-GitText -WorkingDirectory $RepoRoot -Arguments @('show', '-s', '--format=%an <%ae>', $Commit)).Trim()
            if (-not [string]::IsNullOrWhiteSpace($author)) { return $author }
        }
        catch { }
    }

    return [Environment]::UserName
}

function Confirm-RemoteDeleteEntries {
    param(
        [object[]]$Entries,
        [string]$ProjectName,
        [string]$RepoRoot
    )

    if (-not $Entries -or $Entries.Count -eq 0) {
        return $true
    }

    $deleteList = ($Entries | ForEach-Object { [string]$_.RelativePath } | Sort-Object) -join [Environment]::NewLine
    $message = @(
        "GitZilla is about to delete the following remote file(s) for project '$ProjectName':"
        ''
        $deleteList
        ''
        'Folders left empty by these deletes are removed too.'
        "Repo: $RepoRoot"
        ''
        'Do you want to continue with this deploy?'
    ) -join [Environment]::NewLine

    try {
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing

        $form = New-Object System.Windows.Forms.Form
        $form.Text = 'Confirm Remote Deletes'
        $form.StartPosition = 'CenterScreen'
        $form.Size = New-Object System.Drawing.Size(700, 520)
        $form.MinimumSize = New-Object System.Drawing.Size(620, 420)
        $form.FormBorderStyle = 'Sizable'
        $form.MaximizeBox = $true
        $form.MinimizeBox = $false
        $form.TopMost = $true

        $label = New-Object System.Windows.Forms.Label
        $label.Text = "These remote files will be removed, then any folders left empty. Review the list before continuing."
        $label.Location = New-Object System.Drawing.Point(16, 16)
        $label.Size = New-Object System.Drawing.Size(650, 40)
        $label.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
        $form.Controls.Add($label)

        $textBox = New-Object System.Windows.Forms.TextBox
        $textBox.Location = New-Object System.Drawing.Point(16, 64)
        $textBox.Size = New-Object System.Drawing.Size(650, 350)
        $textBox.Multiline = $true
        $textBox.ReadOnly = $true
        $textBox.ScrollBars = 'Vertical'
        $textBox.Font = New-Object System.Drawing.Font('Consolas', 9)
        $textBox.Text = $message
        $form.Controls.Add($textBox)

        $yesButton = New-Object System.Windows.Forms.Button
        $yesButton.Text = 'Continue Deploy'
        $yesButton.Size = New-Object System.Drawing.Size(128, 34)
        $yesButton.Location = New-Object System.Drawing.Point(398, 425)
        $yesButton.DialogResult = [System.Windows.Forms.DialogResult]::Yes
        $form.Controls.Add($yesButton)

        $noButton = New-Object System.Windows.Forms.Button
        $noButton.Text = 'Cancel'
        $noButton.Size = New-Object System.Drawing.Size(96, 34)
        $noButton.Location = New-Object System.Drawing.Point(538, 425)
        $noButton.DialogResult = [System.Windows.Forms.DialogResult]::No
        $form.Controls.Add($noButton)

        $form.AcceptButton = $yesButton
        $form.CancelButton = $noButton

        return ($form.ShowDialog() -eq [System.Windows.Forms.DialogResult]::Yes)
    }
    catch {
        Write-Host ''
        Write-Host 'Remote delete confirmation required.'
        Write-Host $message
        $response = Read-Host 'Type YES to continue'
        return ($response -eq 'YES')
    }
}

function Get-ChangedEntries {
    param(
        [string]$WorkingDirectory,
        [string]$SelectedMode,
        [string]$StartRef,
        [string]$EndRef
    )

    switch ($SelectedMode) {
        'staged' {
            $raw = Invoke-GitText -WorkingDirectory $WorkingDirectory -Arguments @('diff', '--cached', '--name-status', '--find-renames')
        }
        'head' {
            $raw = Invoke-GitText -WorkingDirectory $WorkingDirectory -Arguments @('diff-tree', '--no-commit-id', '--name-status', '--find-renames', '-r', 'HEAD')
        }
        'range' {
            if (-not $StartRef) {
                throw 'Mode "range" requires -FromRef.'
            }

            $raw = Invoke-GitText -WorkingDirectory $WorkingDirectory -Arguments @('diff', '--name-status', '--find-renames', "$StartRef..$EndRef")
        }
        default {
            throw "Unsupported mode: $SelectedMode"
        }
    }

    $entries = @()
    foreach ($line in ($raw -split "`r?`n")) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        $parts = $line -split "`t"
        $status = $parts[0]

        if ($status.StartsWith('R')) {
            $entries += [pscustomobject]@{
                Action       = 'Delete'
                RelativePath = $parts[1]
            }
            $entries += [pscustomobject]@{
                Action       = 'Upload'
                RelativePath = $parts[2]
            }
            continue
        }

        if ($status.StartsWith('D')) {
            $entries += [pscustomobject]@{
                Action       = 'Delete'
                RelativePath = $parts[1]
            }
            continue
        }

        $entries += [pscustomobject]@{
            Action       = 'Upload'
            RelativePath = $parts[1]
        }
    }

    return $entries
}

function Get-RelativePathFromRepoRoot {
    param(
        [string]$RepoRoot,
        [string]$FullPath
    )

    $repoUri = New-Object System.Uri(([System.IO.Path]::GetFullPath($RepoRoot).TrimEnd('\') + '\'))
    $fileUri = New-Object System.Uri([System.IO.Path]::GetFullPath($FullPath))
    $relative = $repoUri.MakeRelativeUri($fileUri).ToString()
    return [Uri]::UnescapeDataString($relative).Replace('/', '\')
}

function Normalize-RelativeSubpath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }

    return ([string]$Path).Replace('/', '\').Trim().Trim('\')
}

function Test-IsDeployableRelativePath {
    param(
        [string]$Path,
        [switch]$AllowEnvironmentFile
    )

    # Never copy source-control metadata, hidden tooling folders, temporary
    # folders, or files which commonly contain source, credentials, or backups
    # to a public deployment target. Plain .sql migration files are intentionally
    # allowed: Apache/.htaccess must deny their HTTP access after deployment.
    # This is deliberately applied to extraDeployPaths as well as normal git
    # changes, since extra paths previously bypassed every protection except .git.
    # Keep a real .htaccess deployable: it is the last line of HTTP protection on
    # shared hosting.  Only backup/temporary variants are rejected.
    $normalized = Normalize-RelativeSubpath -Path $Path
    if ([string]::IsNullOrWhiteSpace($normalized)) { return $false }

    $segments = @($normalized -split '\\')
    $fileName = $segments[-1]
    $directorySegments = if ($segments.Count -gt 1) { @($segments[0..($segments.Count - 2)]) } else { @() }
    # Keep ACME's .well-known directory deployable; it is required for TLS renewals.
    if ($directorySegments | Where-Object { $_ -match '^\.' -and $_ -notmatch '^\.well-known$' }) { return $false }
    if ($directorySegments | Where-Object { $_ -match '^(tmp|temp|cache|logs?|backup|backups|dumps?)$' }) { return $false }
    if ($fileName -match '^\.env(?:\..*)?$' -and -not ($AllowEnvironmentFile -and $fileName -ieq '.env')) { return $false }
    if ($fileName -match '^(id_(rsa|dsa|ecdsa|ed25519)(?:\.pub)?|.*\.(pem|key|p12|pfx|ppk|crt|cer|sql\.gz|zip|7z|rar|tar|tar\.gz|tgz|tbz|tbz2|bak|old|orig|log|md))$') { return $false }
    if ($fileName -match '^\.htaccess\.(bak|backup|old|orig|save|swp|tmp|~)$') { return $false }
    return $true
}

function Get-ExtraEntries {
    param(
        [string]$ResolvedRepoRoot,
        $Settings
    )

    $extraPaths = Get-ObjectPropertyValue -Object $Settings -Name 'extraDeployPaths'
    $allowEnvironmentFile = [bool](Get-ObjectPropertyValue -Object $Settings -Name 'allowEnvDeploy')
    if ($null -eq $extraPaths) {
        return @()
    }

    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($extraPath in @($extraPaths)) {
        if ([string]::IsNullOrWhiteSpace([string]$extraPath)) {
            continue
        }

        $fullPath = Join-Path $ResolvedRepoRoot ([string]$extraPath)
        if (-not (Test-Path -LiteralPath $fullPath)) {
            continue
        }

        $item = Get-Item -LiteralPath $fullPath
        if ($item.PSIsContainer) {
            Get-ChildItem -LiteralPath $fullPath -Recurse -File | ForEach-Object {
                $relativePath = Get-RelativePathFromRepoRoot -RepoRoot $ResolvedRepoRoot -FullPath $_.FullName
                if (-not (Test-IsDeployableRelativePath -Path $relativePath -AllowEnvironmentFile:$allowEnvironmentFile)) {
                    return
                }

                $entries.Add([pscustomobject]@{
                    Action       = 'Upload'
                    RelativePath = $relativePath
                })
            }
            continue
        }

        $relativePath = Get-RelativePathFromRepoRoot -RepoRoot $ResolvedRepoRoot -FullPath $item.FullName
        if (-not (Test-IsDeployableRelativePath -Path $relativePath -AllowEnvironmentFile:$allowEnvironmentFile)) {
            continue
        }

        $entries.Add([pscustomobject]@{
            Action       = 'Upload'
            RelativePath = $relativePath
        })
    }

    return $entries
}

function Convert-ToDeployEntries {
    param(
        [object[]]$Entries,
        $Settings
    )

    $localRoot = Normalize-RelativeSubpath -Path (Get-ObjectPropertyValue -Object $Settings -Name 'localRoot')
    $allowEnvironmentFile = [bool](Get-ObjectPropertyValue -Object $Settings -Name 'allowEnvDeploy')
    if ([string]::IsNullOrWhiteSpace($localRoot)) {
        return @($Entries | Where-Object {
            $_.Action -eq 'Delete' -or (Test-IsDeployableRelativePath -Path ([string]$_.RelativePath) -AllowEnvironmentFile:$allowEnvironmentFile)
        } | ForEach-Object {
            [pscustomobject]@{
                Action            = $_.Action
                RelativePath      = $_.RelativePath
                LocalRelativePath = $_.RelativePath
            }
        })
    }

    $prefix = $localRoot + '\'
    $extraDeployPaths = @(Get-ObjectPropertyValue -Object $Settings -Name 'extraDeployPaths' | ForEach-Object { Normalize-RelativeSubpath -Path ([string]$_) })
    $results = New-Object System.Collections.Generic.List[object]

    foreach ($entry in @($Entries)) {
        $originalRelative = Normalize-RelativeSubpath -Path ([string]$entry.RelativePath)
        if ([string]::IsNullOrWhiteSpace($originalRelative)) {
            continue
        }
        if ($entry.Action -ne 'Delete' -and -not (Test-IsDeployableRelativePath -Path $originalRelative -AllowEnvironmentFile:$allowEnvironmentFile)) {
            continue
        }

        if ($originalRelative -ieq $localRoot) {
            continue
        }

        if ($extraDeployPaths -contains $originalRelative) {
            $results.Add([pscustomobject]@{ Action = $entry.Action; RelativePath = $originalRelative; LocalRelativePath = $originalRelative })
            continue
        }
        if (-not $originalRelative.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
            continue
        }

        $deployRelative = $originalRelative.Substring($prefix.Length)
        if ([string]::IsNullOrWhiteSpace($deployRelative)) {
            continue
        }

        $results.Add([pscustomobject]@{
            Action            = $entry.Action
            RelativePath      = $deployRelative
            LocalRelativePath = $originalRelative
        })
    }

    return $results
}

function Read-Config {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Config file not found: $Path`nCopy gitzilla.config.example.json to gitzilla.config.json and update it for your projects."
    }

    return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
}

function Resolve-PreferredRepoProjectName {
    param(
        $ProjectMap,
        [string[]]$RepoMatchKeys
    )

    if (-not $RepoMatchKeys -or $RepoMatchKeys.Count -eq 0) {
        return $null
    }
    if ($RepoMatchKeys.Count -eq 1) {
        return $RepoMatchKeys[0]
    }

    $withDeployTargets = @($RepoMatchKeys | Where-Object {
            $deployTargets = Get-ObjectPropertyValue -Object $ProjectMap[$_] -Name 'deployTargets'
            return ($deployTargets -and @($deployTargets).Count -gt 0)
        })
    if ($withDeployTargets.Count -gt 0) {
        return $withDeployTargets[-1]
    }

    $nonFilezilla = @($RepoMatchKeys | Where-Object {
            $importSource = [string](Get-ObjectPropertyValue -Object $ProjectMap[$_] -Name 'importSource' '')
            return ($importSource -ne 'filezilla')
        })
    if ($nonFilezilla.Count -gt 0) {
        return $nonFilezilla[-1]
    }

    return $RepoMatchKeys[-1]
}

function Merge-ProjectSettings {
    param(
        $Config,
        [string]$ResolvedRepoRoot,
        [string]$ProjectName
    )

    $projectMap = @{}
    $projectsObject = Get-ObjectPropertyValue -Object $Config -Name 'projects'
    if ($projectsObject) {
        foreach ($projectProperty in $projectsObject.PSObject.Properties) {
            $projectMap[$projectProperty.Name] = $projectProperty.Value
        }
    }

    $selectedName = $ProjectName
    if (-not $selectedName) {
        $repoMatches = @()
        if ($projectsObject) {
            foreach ($projectProperty in $projectsObject.PSObject.Properties) {
                $repoPathValue = Get-ObjectPropertyValue -Object $projectProperty.Value -Name 'repoPath'
                if ($repoPathValue -and (Normalize-RepoPath -Path $repoPathValue) -eq (Normalize-RepoPath -Path $ResolvedRepoRoot)) {
                    $repoMatches += $projectProperty.Name
                }
            }
        }

        if ($repoMatches.Count -gt 0) {
            $selectedName = Resolve-PreferredRepoProjectName -ProjectMap $projectMap -RepoMatchKeys $repoMatches
        }
    }

    if (-not $selectedName) {
        $selectedName = Split-Path -Path $ResolvedRepoRoot -Leaf
    }

    if (-not $projectMap.ContainsKey($selectedName)) {
        throw "Project `"$selectedName`" was not found in $ConfigPath. Add it under the `"projects`" section."
    }

    $defaults = @{}
    $defaultsObject = Get-ObjectPropertyValue -Object $Config -Name 'defaults'
    if ($defaultsObject) {
        foreach ($property in $defaultsObject.PSObject.Properties) {
            $defaults[$property.Name] = $property.Value
        }
    }

    foreach ($property in $projectMap[$selectedName].PSObject.Properties) {
        $defaults[$property.Name] = $property.Value
    }

    $defaults['projectName'] = $selectedName
    return [pscustomobject]$defaults
}

function Convert-ObjectToHashtable {
    param($Object)

    $result = @{}
    if ($null -eq $Object) {
        return $result
    }

    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($key in $Object.Keys) {
            $result[[string]$key] = $Object[$key]
        }
        return $result
    }

    foreach ($property in $Object.PSObject.Properties) {
        $result[$property.Name] = $property.Value
    }

    return $result
}

function Get-ProjectMap {
    param($Config)

    $projectMap = @{}
    $projectsObject = Get-ObjectPropertyValue -Object $Config -Name 'projects'
    if ($projectsObject) {
        foreach ($projectProperty in $projectsObject.PSObject.Properties) {
            $projectMap[$projectProperty.Name] = $projectProperty.Value
        }
    }

    return $projectMap
}

function Merge-HashtableValues {
    param(
        [hashtable]$Target,
        $Source,
        [string[]]$ExcludeNames = @()
    )

    if ($null -eq $Source) {
        return
    }

    if ($Source -is [System.Collections.IDictionary]) {
        foreach ($key in $Source.Keys) {
            $name = [string]$key
            if ($ExcludeNames -contains $name) {
                continue
            }

            $Target[$name] = $Source[$key]
        }
        return
    }

    foreach ($property in $Source.PSObject.Properties) {
        if ($ExcludeNames -contains $property.Name) {
            continue
        }

        $Target[$property.Name] = $property.Value
    }
}

function Resolve-DeployTargets {
    param(
        $Config,
        $ProjectSettings
    )

    $projectMap = Get-ProjectMap -Config $Config
    $deployTargets = Get-ObjectPropertyValue -Object $ProjectSettings -Name 'deployTargets'
    if ($null -eq $deployTargets -or @($deployTargets).Count -eq 0) {
        $legacyTarget = Convert-ObjectToHashtable -Object $ProjectSettings
        $legacyTarget['targetProjectName'] = $ProjectSettings.projectName
        $legacyTarget['targetDisplayName'] = Get-ObjectPropertyValue -Object $ProjectSettings -Name 'displayName'
        return @([pscustomobject]$legacyTarget)
    }

    $baseOverrides = Convert-ObjectToHashtable -Object $ProjectSettings
    $configDefaults = Convert-ObjectToHashtable -Object (Get-ObjectPropertyValue -Object $Config -Name 'defaults')
    $resolvedTargets = New-Object System.Collections.Generic.List[object]

    foreach ($targetReference in @($deployTargets)) {
        $targetProjectName = $null
        $targetOverrideObject = $null

        if ($targetReference -is [string]) {
            $targetProjectName = [string]$targetReference
        }
        else {
            $targetProjectName = [string](Get-ObjectPropertyValue -Object $targetReference -Name 'project')
            $targetOverrideObject = $targetReference
        }

        if ([string]::IsNullOrWhiteSpace($targetProjectName)) {
            throw "Project '$($ProjectSettings.projectName)' has a deploy target without a project key."
        }

        if (-not $projectMap.ContainsKey($targetProjectName)) {
            throw "Deploy target '$targetProjectName' referenced by project '$($ProjectSettings.projectName)' was not found in the config."
        }

        $resolved = @{}
        foreach ($pair in $configDefaults.GetEnumerator()) {
            $resolved[$pair.Key] = $pair.Value
        }
        Merge-HashtableValues -Target $resolved -Source $projectMap[$targetProjectName]
        Merge-HashtableValues -Target $resolved -Source $baseOverrides -ExcludeNames @(
            'deployTargets', 'projectName', 'displayName', 'repoPath',
            'host', 'port', 'protocol', 'remotePath', 'username', 'password', 'passwordEnv', 'keyFile', 'hostKey', 'acceptNewHostKey', 'sessionName', 'enableTls', 'tlsCertificateFingerprint',
            'importSource', 'fileZillaSiteName', 'fileZillaLocalDir'
        )

        if ($targetOverrideObject) {
            Merge-HashtableValues -Target $resolved -Source $targetOverrideObject -ExcludeNames @('project')
        }

        $resolved['projectName'] = $ProjectSettings.projectName
        $resolved['targetProjectName'] = $targetProjectName
        $resolved['targetDisplayName'] = Get-ObjectPropertyValue -Object $projectMap[$targetProjectName] -Name 'displayName'
        $resolvedTargets.Add([pscustomobject]$resolved)
    }

    return [object[]]$resolvedTargets.ToArray()
}

function Get-EffectiveAllowRemoteDeletes {
    param(
        $Settings,
        [switch]$AllowDeletesSwitch
    )

    if ($AllowDeletesSwitch.IsPresent) {
        return $true
    }

    return Get-BooleanSettingValue -Object $Settings -Name 'allowRemoteDeletes' -DefaultValue $false
}

function Get-WinScpExecutable {
    param($Config, $Settings)

    $candidates = @()

    $candidates += @(
        (Join-Path $PSScriptRoot 'tools\WinSCP\WinSCP.com'),
        (Join-Path $PSScriptRoot 'WinSCP.com')
    )

    $settingsWinScpPath = Get-ObjectPropertyValue -Object $Settings -Name 'winScpPath'
    $configWinScpPath = Get-ObjectPropertyValue -Object $Config -Name 'winScpPath'

    if ($settingsWinScpPath) {
        $candidates += [string]$settingsWinScpPath
    }

    if ($configWinScpPath) {
        $candidates += [string]$configWinScpPath
    }

    $candidates += @(
        'C:\Program Files (x86)\WinSCP\WinSCP.com',
        'C:\Program Files\WinSCP\WinSCP.com',
        (Join-Path $env:LOCALAPPDATA 'Programs\WinSCP\WinSCP.com')
    )

    foreach ($candidate in $candidates | Select-Object -Unique) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }

    throw 'WinSCP.com was not found. Bundle it under tools\WinSCP, install WinSCP, or set winScpPath in gitzilla.config.json.'
}

function Join-RemotePath {
    param(
        [string]$BasePath,
        [string]$RelativePath
    )

    $base = ([string]$BasePath).TrimEnd('/')
    $relative = ([string]$RelativePath).Replace('\', '/')
    # TrimStart('./') treats chars as a set and strips leading '.' from .env / .htaccess.
    while ($relative.StartsWith('./')) {
        $relative = $relative.Substring(2)
    }
    $relative = $relative.TrimStart('/')

    if ([string]::IsNullOrWhiteSpace($base)) {
        return "/$relative"
    }

    return "$base/$relative"
}

function Test-ShouldCreateRemoteDirectory {
    param(
        [string]$RemoteDirectory,
        [string]$RemoteBasePath
    )

    if ([string]::IsNullOrWhiteSpace($RemoteDirectory)) {
        return $false
    }

    $normalizedDirectory = ([string]$RemoteDirectory).Replace('\', '/').TrimEnd('/')
    $normalizedBase = ([string]$RemoteBasePath).Replace('\', '/').TrimEnd('/')

    if ([string]::IsNullOrWhiteSpace($normalizedDirectory)) {
        return $false
    }

    if ([string]::IsNullOrWhiteSpace($normalizedBase)) {
        return $true
    }

    return $normalizedDirectory -ne $normalizedBase
}

function Get-OpenCommand {
    param($Settings)

    $sessionName = Get-ObjectPropertyValue -Object $Settings -Name 'sessionName'
    if ($sessionName) {
        return "open `"$sessionName`""
    }

    $hostName = Get-ObjectPropertyValue -Object $Settings -Name 'host'
    if (-not $hostName) {
        throw 'Project config is missing "host".'
    }

    $username = Get-ObjectPropertyValue -Object $Settings -Name 'username'
    if (-not $username) {
        throw 'Project config is missing "username".'
    }

    $protocolValue = Get-ObjectPropertyValue -Object $Settings -Name 'protocol'
    $portValue = Get-ObjectPropertyValue -Object $Settings -Name 'port'
    $passwordEnv = Get-ObjectPropertyValue -Object $Settings -Name 'passwordEnv'
    $passwordValue = Get-ObjectPropertyValue -Object $Settings -Name 'password'
    $enableTls = Get-ObjectPropertyValue -Object $Settings -Name 'enableTls' -DefaultValue $false
    $tlsCertificateFingerprint = Get-ObjectPropertyValue -Object $Settings -Name 'tlsCertificateFingerprint'
    $keyFile = Get-ObjectPropertyValue -Object $Settings -Name 'keyFile'
    $hostKey = Get-ObjectPropertyValue -Object $Settings -Name 'hostKey'
    $acceptNewHostKeyValue = Get-ObjectPropertyValue -Object $Settings -Name 'acceptNewHostKey'

    $protocol = if ($protocolValue) { [string]$protocolValue } else { 'ftp' }
    $port = if ($portValue) { [int]$portValue } else { $null }

    $password = ''
    if ($passwordEnv) {
        $envName = [string]$passwordEnv
        # The user-scoped value is GitZilla's persisted source of truth. Prefer
        # it to a stale copy inherited by an already-open terminal process.
        $envValue = [Environment]::GetEnvironmentVariable($envName, 'User')
        if ([string]::IsNullOrWhiteSpace($envValue)) {
            $envValue = [Environment]::GetEnvironmentVariable($envName)
        }
        if ([string]::IsNullOrWhiteSpace($envValue)) {
            throw "Environment variable `"$envName`" is not set."
        }
        $password = $envValue
    }
    elseif ($passwordValue) {
        $password = [string]$passwordValue
    }

    $userEscaped = [Uri]::EscapeDataString([string]$username)
    $passEscaped = if ($password) { ':' + [Uri]::EscapeDataString($password) } else { '' }
    $portSegment = if ($port) { ":$port" } else { '' }
    $useExplicitTls = $enableTls -eq $true -and $protocol -eq 'ftp'
    # WinSCP's ftpes scheme sends AUTH TLS. The legacy -explicitssl switch sends AUTH SSL.
    $sessionScheme = if ($useExplicitTls) { 'ftpes' } else { $protocol }
    $tlsCertificateSwitch = if ($tlsCertificateFingerprint -and $useExplicitTls) {
        " -certificate=`"$([string]$tlsCertificateFingerprint)`""
    }
    else {
        ''
    }
    $keySwitch = if ($keyFile) { " -privatekey=`"$keyFile`"" } else { '' }
    $acceptNewHostKey = if ($null -eq $acceptNewHostKeyValue) {
        ($protocol -eq 'sftp' -and -not $hostKey)
    }
    else {
        Get-BooleanSettingValue -Object $Settings -Name 'acceptNewHostKey' -DefaultValue $false
    }
    $hostKeySwitch = if ($hostKey) {
        " -hostkey=`"$([string]$hostKey)`""
    }
    elseif ($acceptNewHostKey -and $protocol -eq 'sftp') {
        ' -hostkey=acceptnew'
    }
    else {
        ''
    }

    return "open ${sessionScheme}://$userEscaped$passEscaped@$hostName$portSegment/$tlsCertificateSwitch$keySwitch$hostKeySwitch"
}

function Get-SafeDisplayCommand {
    param([string]$Command)

    if ([string]::IsNullOrWhiteSpace($Command)) {
        return $Command
    }

    return [regex]::Replace(
        $Command,
        '^(open\s+\w+://[^:\s/]+:)([^@\s/]+)(@)',
        '$1***$3'
    )
}

function Limit-PreviewEntries {
    param(
        [object[]]$Entries,
        [int]$Count
    )

    if ($Count -le 0 -or -not $Entries) {
        return @($Entries)
    }

    return @($Entries | Select-Object -First $Count)
}

function Get-ConciseWinScpOutput {
    param([string[]]$Lines)

    $filtered = New-Object System.Collections.Generic.List[string]
    $skipNextFileExistsLine = $false
    $skipBenignSftpMkdirFailure = $false

    foreach ($rawLine in @($Lines)) {
        $line = [string]$rawLine
        if ($null -eq $line) {
            continue
        }

        $trimmed = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trimmed)) {
            continue
        }

        # With an SFTP target, WinSCP reports "General failure" / code 4 when
        # a best-effort mkdir finds a directory created by an earlier deploy.
        # Those mkdir commands run under `option batch continue`; subsequent
        # uploads run under `option batch abort`, so a real upload failure still
        # fails the deployment and is not hidden here.
        if ($trimmed -eq 'General failure (server should provide error description).') {
            $skipBenignSftpMkdirFailure = $true
            continue
        }

        if ($skipBenignSftpMkdirFailure) {
            if (
                $trimmed -match '^Error code:\s*4$' -or
                $trimmed -eq 'Error message from server: Failure' -or
                $trimmed -eq 'Common reasons for the Error code 4 are:' -or
                $trimmed -match '^[-•]\s+'
            ) {
                continue
            }
            $skipBenignSftpMkdirFailure = $false
        }

        if ($skipNextFileExistsLine) {
            $skipNextFileExistsLine = $false
            if ($trimmed -match '^[^:]+:\s+File exists$') {
                continue
            }
        }

        if ($trimmed -match "^Error creating folder '.+'\.$") {
            $skipNextFileExistsLine = $true
            continue
        }

        if (
            $trimmed -match '^(batch|confirm)\s+' -or
            $trimmed -match '^(Connecting to|Connected|Starting the session|Session started|Active session:)' -or
            $trimmed -match '^\(A\)bort, \(R\)etry, \(S\)kip:' -or
            $trimmed -match '^(Abort|Retry|Skip)(,|\s|:)' -or
            $trimmed -match '\|\s+binary\s+\|\s+100%$'
        ) {
            continue
        }

        $filtered.Add($trimmed)
    }

    return @($filtered)
}

function Get-TargetLabelText {
    param($TargetSettings)

    $displayName = [string](Get-ObjectPropertyValue -Object $TargetSettings -Name 'targetDisplayName')
    $projectName = [string](Get-ObjectPropertyValue -Object $TargetSettings -Name 'targetProjectName')

    if (-not [string]::IsNullOrWhiteSpace($displayName) -and -not [string]::IsNullOrWhiteSpace($projectName) -and $displayName -ne $projectName) {
        return "$displayName [$projectName]"
    }

    if (-not [string]::IsNullOrWhiteSpace($displayName)) {
        return $displayName
    }

    return $projectName
}

function Get-PublicationEntries {
    param([object[]]$Entries, $Settings)
    $publicationOrder = @(Get-ObjectPropertyValue -Object $Settings -Name 'publishLast' | ForEach-Object { ([string]$_).Replace('\', '/') })
    return @($Entries | Sort-Object @{ Expression = {
        $rank = [Array]::IndexOf($publicationOrder, ([string]$_.RelativePath).Replace('\', '/'))
        if ($rank -lt 0) { 0 } else { $rank + 1 }
    } }, Action, RelativePath)
}

function ConvertTo-RemotePathKey {
    param([string]$Path)

    $text = ([string]$Path).Replace('\', '/').Trim()
    if ([string]::IsNullOrWhiteSpace($text)) { return '/' }
    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($part in $text.Split('/')) {
        if ([string]::IsNullOrWhiteSpace($part) -or $part -eq '.') { continue }
        if ($part -eq '..') { throw 'Remote paths cannot contain "..".' }
        $parts.Add($part)
    }
    if ($parts.Count -eq 0) { return '/' }
    return '/' + ($parts -join '/')
}

function Get-RemoteParentPath {
    param([string]$RemotePath)

    $key = ConvertTo-RemotePathKey -Path $RemotePath
    if ($key -eq '/') { return '/' }
    $index = $key.LastIndexOf('/')
    if ($index -le 0) { return '/' }
    return $key.Substring(0, $index)
}

function Get-DeletedRemoteAncestors {
    param(
        [string[]]$RemoteFilePaths,
        [string]$RemoteBasePath
    )

    $baseKey = ConvertTo-RemotePathKey -Path $RemoteBasePath
    $found = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::Ordinal)
    foreach ($remoteFile in @($RemoteFilePaths)) {
        if ([string]::IsNullOrWhiteSpace([string]$remoteFile)) { continue }
        $parent = Get-RemoteParentPath -RemotePath $remoteFile
        while ($parent -and $parent -ne '/' -and $parent -ne $baseKey) {
            $basePrefix = if ($baseKey -eq '/') { '/' } else { $baseKey + '/' }
            if (-not $parent.StartsWith($basePrefix, [System.StringComparison]::Ordinal)) { break }
            if (-not $found.Add($parent)) { break }
            $parent = Get-RemoteParentPath -RemotePath $parent
        }
    }

    return @($found | Sort-Object { ($_.Split('/')).Count } -Descending)
}

function Get-RemovableRemoteDirectories {
    param(
        [string[]]$Directories,
        [hashtable]$Listings
    )

    $ordered = @($Directories | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Sort-Object { ($(ConvertTo-RemotePathKey -Path $_).Split('/')).Count } -Descending)
    $removable = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::Ordinal)
    foreach ($directory in $ordered) {
        $key = ConvertTo-RemotePathKey -Path $directory
        if (-not $Listings.ContainsKey($key)) { continue }
        $blocked = $false
        foreach ($entry in @(Get-RemoteListingEntries -Listings $Listings -Key $key)) {
            if (-not $entry.IsDirectory -or -not $removable.Contains([string]$entry.FullName)) {
                $blocked = $true
                break
            }
        }
        if (-not $blocked) { [void]$removable.Add($key) }
    }

    return @($ordered | ForEach-Object { ConvertTo-RemotePathKey -Path $_ } | Where-Object { $removable.Contains($_) })
}

function Build-RemoteRemovalCommands {
    param(
        [string[]]$FilePaths,
        [string[]]$DirectoryPaths
    )

    $commands = New-Object System.Collections.Generic.List[string]
    foreach ($file in @($FilePaths)) {
        if ([string]::IsNullOrWhiteSpace([string]$file)) { continue }
        $commands.Add(('rm "{0}"' -f (ConvertTo-RemotePathKey -Path $file)))
    }

    $directories = @(
        $DirectoryPaths |
            Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
            ForEach-Object { ConvertTo-RemotePathKey -Path $_ } |
            Sort-Object { ($_.Split('/')).Count } -Descending
    )
    foreach ($directory in $directories) {
        $commands.Add(('rmdir "{0}"' -f $directory))
    }

    return @($commands)
}

function Invoke-WinScpReadOperation {
    param(
        [string[]]$Commands,
        [string]$WinScpExecutable,
        $Settings,
        [string]$XmlLogPath,
        [switch]$Quiet,
        [switch]$AllowFailure
    )

    $scriptFile = [System.IO.Path]::GetTempFileName()
    try {
        $Commands | Set-Content -LiteralPath $scriptFile -Encoding ASCII
        $arguments = @("/script=$scriptFile")
        if ($XmlLogPath) { $arguments += "/xmllog=$XmlLogPath" }
        if (-not (Get-ObjectPropertyValue -Object $Settings -Name 'sessionName')) { $arguments += '/ini=nul' }
        $output = @(& $WinScpExecutable @arguments 2>&1 | ForEach-Object { $_.ToString() })
        if ($LASTEXITCODE -ne 0 -and -not $AllowFailure) {
            throw "WinSCP failed for target '$([string](Get-ObjectPropertyValue -Object $Settings -Name 'targetProjectName'))' with exit code $LASTEXITCODE.`n$($output -join [Environment]::NewLine)"
        }
        if (-not $Quiet) { $output | ForEach-Object { Write-Host "  $_" } }
        return ,$output
    }
    finally {
        if (Test-Path -LiteralPath $scriptFile) { Remove-Item -LiteralPath $scriptFile -Force }
    }
}

function Get-WinScpDirectoryListings {
    param(
        [string[]]$Directories,
        [string]$WinScpExecutable,
        $Settings,
        [switch]$AllowMissing
    )

    $requested = @($Directories | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { ConvertTo-RemotePathKey -Path $_ })
    $result = @{}
    if ($requested.Count -eq 0) { return ,$result }

    $xmlLogPath = [System.IO.Path]::GetTempFileName()
    try {
        $commands = New-Object System.Collections.Generic.List[string]
        $commands.Add('option batch continue')
        $commands.Add('option confirm off')
        $commands.Add((Get-OpenCommand -Settings $Settings))
        foreach ($directory in $requested) { $commands.Add("ls `"$directory`"") }
        $commands.Add('exit')
        $output = Invoke-WinScpReadOperation -Commands $commands -WinScpExecutable $WinScpExecutable -Settings $Settings -XmlLogPath $xmlLogPath -Quiet -AllowFailure
        if ($null -eq $output) { $output = @() }

        if (-not (Test-Path -LiteralPath $xmlLogPath) -or (Get-Item -LiteralPath $xmlLogPath).Length -eq 0) {
            throw "WinSCP did not return a directory listing.`n$($output -join [Environment]::NewLine)"
        }

        $document = New-Object System.Xml.XmlDocument
        $document.Load($xmlLogPath)
        $namespaceManager = New-Object System.Xml.XmlNamespaceManager($document.NameTable)
        $namespaceManager.AddNamespace('w', 'http://winscp.net/schema/session/1.0')

        $listingNodes = @($document.SelectNodes('//w:ls', $namespaceManager))
        $useIndex = $listingNodes.Count -eq $requested.Count
        for ($index = 0; $index -lt $listingNodes.Count; $index++) {
            $listing = $listingNodes[$index]
            $resultNode = $listing.SelectSingleNode('./w:result', $namespaceManager)
            if (-not $resultNode -or $resultNode.GetAttribute('success') -ne 'true') { continue }
            $requestedKey = if ($useIndex) { $requested[$index] } else { $null }
            $destinationNode = $listing.SelectSingleNode('./w:destination', $namespaceManager)
            $destinationKey = if ($destinationNode) { ConvertTo-RemotePathKey -Path $destinationNode.GetAttribute('value') } else { $null }
            $key = if ($requestedKey) { $requestedKey } else { $destinationKey }
            if (-not $key) { continue }
            $items = New-Object System.Collections.Generic.List[object]
            foreach ($file in @($listing.SelectNodes('./w:files/w:file', $namespaceManager))) {
                $nameNode = $file.SelectSingleNode('./w:filename', $namespaceManager)
                if (-not $nameNode) { continue }
                $name = [string]$nameNode.GetAttribute('value')
                if ($name -match '[\\/]') { $name = ($name -split '[\\/]')[-1] }
                if ([string]::IsNullOrWhiteSpace($name) -or $name -in @('.', '..')) { continue }
                $typeNode = $file.SelectSingleNode('./w:type', $namespaceManager)
                $type = if ($typeNode) { [string]$typeNode.GetAttribute('value') } else { '-' }
                $sizeNode = $file.SelectSingleNode('./w:size', $namespaceManager)
                $modifiedNode = $file.SelectSingleNode('./w:modification', $namespaceManager)
                $fullName = if ($key -eq '/') { "/$name" } else { "$key/$name" }
                $items.Add([pscustomobject]@{
                    Name        = $name
                    Type        = $type
                    Size        = if ($sizeNode) { $sizeNode.GetAttribute('value') } else { $null }
                    Modified    = if ($modifiedNode) { $modifiedNode.GetAttribute('value') } else { $null }
                    IsDirectory = $type -eq 'd'
                    FullName    = $fullName
                })
            }
            $storedItems = @($items.ToArray())
            $storedKey = [string]$key
            if ($result.ContainsKey($storedKey)) { [void]$result.Remove($storedKey) }
            [void]$result.Add($storedKey, $storedItems)
            if ($destinationKey) {
                $destinationStored = [string]$destinationKey
                if (-not $result.ContainsKey($destinationStored)) { [void]$result.Add($destinationStored, $storedItems) }
            }
        }

        if (-not $AllowMissing) {
            foreach ($directory in $requested) {
                if (-not $result.ContainsKey($directory)) {
                    throw "WinSCP did not return a successful listing for '$directory'."
                }
            }
        }
        elseif ($result.Count -eq 0) {
            $connectionFailure = @($output | Where-Object { $_ -match '(?i)(could not connect|unable to connect|authentication|connection failed|connection refused|access denied|network error|host key|timed out|timeout)' })
            if ($connectionFailure.Count -gt 0) {
                throw "WinSCP could not list remote folders.`n$($connectionFailure -join [Environment]::NewLine)"
            }
        }
    }
    finally {
        if (Test-Path -LiteralPath $xmlLogPath) { Remove-Item -LiteralPath $xmlLogPath -Force }
    }

    return ,$result
}

function Get-RemoteListingEntries {
    param($Listings, [string]$Key)

    if ($Listings -isnot [System.Collections.IDictionary]) { return @() }
    foreach ($entry in @($Listings.GetEnumerator())) {
        if ([string]$entry.Key -eq $Key) {
            return @($entry.Value)
        }
    }
    return @()
}

function Get-WinScpDirectoryListing {
    param([string]$Directory, [string]$WinScpExecutable, $Settings)

    $key = ConvertTo-RemotePathKey -Path $Directory
    $listings = Get-WinScpDirectoryListings -Directories @($key) -WinScpExecutable $WinScpExecutable -Settings $Settings
    return @(Get-RemoteListingEntries -Listings $listings -Key $key)
}

function Get-RemoteDirectoryRemovalCommands {
    param(
        [string]$Directory,
        [string]$WinScpExecutable,
        $Settings
    )

    $root = ConvertTo-RemotePathKey -Path $Directory
    $files = New-Object System.Collections.Generic.List[string]
    $directories = New-Object System.Collections.Generic.List[string]
    $seen = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::Ordinal)
    [void]$directories.Add($root)
    [void]$seen.Add($root)
    $pending = @($root)
    $maxDirectories = 5000
    $maxFiles = 50000

    while ($pending.Count -gt 0) {
        if ($directories.Count -gt $maxDirectories -or $files.Count -gt $maxFiles) {
            throw "Refusing to delete '$root' because it contains more than $maxFiles files or $maxDirectories folders."
        }
        $listings = Get-WinScpDirectoryListings -Directories $pending -WinScpExecutable $WinScpExecutable -Settings $Settings
        $next = New-Object System.Collections.Generic.List[string]
        foreach ($current in $pending) {
            $key = ConvertTo-RemotePathKey -Path $current
            foreach ($entry in @(Get-RemoteListingEntries -Listings $listings -Key $key)) {
                if ($entry.IsDirectory) {
                    if ($seen.Add([string]$entry.FullName)) {
                        $directories.Add([string]$entry.FullName)
                        $next.Add([string]$entry.FullName)
                    }
                }
                else {
                    $files.Add([string]$entry.FullName)
                }
            }
        }
        $pending = @($next)
    }

    return @(Build-RemoteRemovalCommands -FilePaths $files -DirectoryPaths $directories)
}

function Get-RemotePathRemovalCommands {
    param(
        [string]$RemotePath,
        [string]$WinScpExecutable,
        $Settings
    )

    $target = ConvertTo-RemotePathKey -Path $RemotePath
    $parent = Get-RemoteParentPath -RemotePath $target
    $leaf = $target.Substring($parent.Length).TrimStart('/')
    $listing = @(Get-WinScpDirectoryListing -Directory $parent -WinScpExecutable $WinScpExecutable -Settings $Settings)
    $foundEntries = @($listing | Where-Object { [string]$_.Name -ceq $leaf })
    if ($foundEntries.Count -eq 0) {
        $foundEntries = @($listing | Where-Object { [string]$_.Name -ieq $leaf })
    }
    if ($foundEntries.Count -eq 0) {
        throw "Remote path was not found: $target"
    }
    if ($foundEntries.Count -gt 1) {
        throw "Remote path is ambiguous: $target"
    }

    $entry = $foundEntries[0]
    if ($entry.IsDirectory) {
        return @(Get-RemoteDirectoryRemovalCommands -Directory $entry.FullName -WinScpExecutable $WinScpExecutable -Settings $Settings)
    }

    return @(Build-RemoteRemovalCommands -FilePaths @($entry.FullName) -DirectoryPaths @())
}

function Remove-EmptyDeletedRemoteDirectories {
    param(
        [object[]]$Entries,
        $Settings,
        [string]$WinScpExecutable
    )

    $remoteBasePath = [string](Get-ObjectPropertyValue -Object $Settings -Name 'remotePath')
    $remoteFiles = @(
        $Entries |
            Where-Object { $_.Action -eq 'Delete' } |
            ForEach-Object { Join-RemotePath -BasePath $remoteBasePath -RelativePath ([string]$_.RelativePath) }
    )
    $ancestors = @(Get-DeletedRemoteAncestors -RemoteFilePaths $remoteFiles -RemoteBasePath $remoteBasePath)
    if ($ancestors.Count -eq 0) { return @() }

    $listings = Get-WinScpDirectoryListings -Directories $ancestors -WinScpExecutable $WinScpExecutable -Settings $Settings -AllowMissing
    $removable = @(Get-RemovableRemoteDirectories -Directories $ancestors -Listings $listings)
    if ($removable.Count -eq 0) { return @() }

    $commands = New-Object System.Collections.Generic.List[string]
    $commands.Add('option batch abort')
    $commands.Add('option confirm off')
    $commands.Add((Get-OpenCommand -Settings $Settings))
    foreach ($command in @(Build-RemoteRemovalCommands -DirectoryPaths $removable)) {
        $commands.Add($command)
    }
    $commands.Add('exit')
    Invoke-WinScpReadOperation -Commands $commands -WinScpExecutable $WinScpExecutable -Settings $Settings -Quiet | Out-Null
    return @($removable)
}

function Build-WinScpCommands {
    param(
        [object[]]$Entries,
        [string]$ResolvedRepoRoot,
        $Settings
    )

    $remoteBasePath = Get-ObjectPropertyValue -Object $Settings -Name 'remotePath'
    $commands = New-Object System.Collections.Generic.List[string]
    $createdDirectories = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
    $commands.Add('option batch abort')
    $commands.Add('option confirm off')
    $commands.Add((Get-OpenCommand -Settings $Settings))

    $deleteBatchOpen = $false
    foreach ($entry in $Entries) {
        $relativePath = [string]$entry.RelativePath
        $localRelativePath = Get-ObjectPropertyValue -Object $entry -Name 'LocalRelativePath' -DefaultValue $relativePath
        $localPath = Join-Path $ResolvedRepoRoot ([string]$localRelativePath)
        $remotePath = Join-RemotePath -BasePath $remoteBasePath -RelativePath $relativePath
        $remoteDirectory = Split-Path -Path $remotePath -Parent

        if ($entry.Action -eq 'Delete') {
            if (-not $deleteBatchOpen) {
                # A file removed locally may already be gone on the server. Keep going.
                $commands.Add('option batch continue')
                $deleteBatchOpen = $true
            }
            $commands.Add("rm `"$remotePath`"")
            continue
        }

        if ($deleteBatchOpen) {
            $commands.Add('option batch abort')
            $deleteBatchOpen = $false
        }

        if (-not (Test-Path -LiteralPath $localPath)) {
            throw "Changed file no longer exists locally: $localPath"
        }

        if ((Test-ShouldCreateRemoteDirectory -RemoteDirectory $remoteDirectory -RemoteBasePath $remoteBasePath) -and $createdDirectories.Add($remoteDirectory)) {
            # Let existing remote folders be a no-op instead of aborting the whole deploy.
            $commands.Add('option batch continue')
            $commands.Add("mkdir `"$($remoteDirectory.Replace('\', '/'))`"")
            $commands.Add('option batch abort')
        }

        $atomicPaths = @(Get-ObjectPropertyValue -Object $Settings -Name 'atomicUploadPaths' | ForEach-Object { ([string]$_).Replace('\', '/') })
        $atomicPatterns = @(Get-ObjectPropertyValue -Object $Settings -Name 'atomicUploadPatterns' | ForEach-Object { ([string]$_).Replace('\', '/') })
        $matchesAtomicPattern = @($atomicPatterns | Where-Object { $relativePath.Replace('\', '/') -like $_ }).Count -gt 0
        if ($atomicPaths -contains $relativePath.Replace('\', '/') -or $matchesAtomicPattern) {
            # Upload beside the destination, then replace it with a same-directory server rename.
            # A failed put never truncates the currently served entry point.
            $temporaryRemote = "$($remoteDirectory.Replace('\', '/'))/.gitzilla-$([guid]::NewGuid().ToString('N')).tmp"
            $commands.Add("put `"$localPath`" `"$temporaryRemote`"")
            $commands.Add("mv `"$temporaryRemote`" `"$remotePath`"")
        }
        else {
            $commands.Add("put `"$localPath`" `"$remotePath`"")
        }
    }

    $commands.Add('exit')
    return $commands
}

if (-not $LoadHelpersOnly) {
$resolvedRepoRoot = Get-RepoRoot -WorkingDirectory $RepoPath
$deploymentLock = $null
try {
if (-not $DryRun -and -not $PreflightComplete -and (& git -C $resolvedRepoRoot config --get gitzilla.preDeployScript)) {
    $lockPath = (& git -C $resolvedRepoRoot rev-parse --path-format=absolute --git-path gitzilla-deploy.lock).Trim()
    try { $deploymentLock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    catch { throw 'Another deployment is running for this repository. Wait for it to finish before retrying.' }
}
if (-not $DryRun -and -not $PreflightComplete) {
    $preflight = & git -C $resolvedRepoRoot config --get gitzilla.preDeployScript
    if ($preflight) {
        $preflightPath = [IO.Path]::GetFullPath((Join-Path $resolvedRepoRoot ([string]$preflight)))
        if (-not $preflightPath.StartsWith($resolvedRepoRoot.Replace('/', '\') + '\', [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $preflightPath)) { throw 'Invalid repository deployment preflight.' }
        $shell = & git -C $resolvedRepoRoot config --get gitzilla.preDeployShell
        if (-not $shell) { $shell = 'pwsh.exe' }
        & $shell -NoProfile -File $preflightPath -DeploymentMode $Mode | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Deployment preflight failed. No upload was started.' }
    }
}
$config = Read-Config -Path $ConfigPath
$settings = Merge-ProjectSettings -Config $config -ResolvedRepoRoot $resolvedRepoRoot -ProjectName $Project
$resolvedTargets = @(Resolve-DeployTargets -Config $config -ProjectSettings $settings)
$rawEntries = @(Get-ChangedEntries -WorkingDirectory $resolvedRepoRoot -SelectedMode $Mode -StartRef $FromRef -EndRef $ToRef)
$deploymentCommit = if ($Mode -in @('head', 'range')) { (Invoke-GitText -WorkingDirectory $resolvedRepoRoot -Arguments @('rev-parse', $ToRef)).Trim() } else { $null }
$deploymentInitiator = Get-DeploymentInitiator -ExplicitInitiator $InitiatedBy -RepoRoot $resolvedRepoRoot -Commit $deploymentCommit
$ledgerPath = Get-DeploymentLedgerPath -RepoRoot $resolvedRepoRoot
$deploymentLedger = Read-DeploymentLedger -Path $ledgerPath
$targetRuns = New-Object System.Collections.Generic.List[object]

foreach ($targetSettings in $resolvedTargets) {
    $targetKey = [string](Get-ObjectPropertyValue -Object $targetSettings -Name 'targetProjectName')
    $targetLedger = Get-LedgerTarget -Ledger $deploymentLedger -TargetKey $targetKey
    $targetEntries = @($rawEntries)
    $lastSuccessfulCommit = [string](Get-ObjectPropertyValue -Object $targetLedger -Name 'lastSuccessfulCommit')
    if ($deploymentCommit -and $lastSuccessfulCommit -and (Test-GitAncestor -RepoRoot $resolvedRepoRoot -Ancestor $lastSuccessfulCommit -Descendant $deploymentCommit)) {
        $targetEntries = if ($lastSuccessfulCommit -eq $deploymentCommit) { @() } else { @(Get-ChangedEntries -WorkingDirectory $resolvedRepoRoot -SelectedMode 'range' -StartRef $lastSuccessfulCommit -EndRef $deploymentCommit) }
    }
    # A one-item PowerShell result becomes a PSCustomObject unless we explicitly
    # normalize it; later additions then fail with op_Addition.
    $targetEntries = @($targetEntries)
    $targetEntries += @(Get-ExtraEntries -ResolvedRepoRoot $resolvedRepoRoot -Settings $targetSettings)
    $targetEntries = @(Convert-ToDeployEntries -Entries $targetEntries -Settings $targetSettings)

    $uniqueEntries = @{}
    foreach ($entry in $targetEntries) {
        $key = "$($entry.Action)|$($entry.RelativePath)"
        $uniqueEntries[$key] = $entry
    }

    $targetEntries = @(Get-PublicationEntries -Entries @($uniqueEntries.Values) -Settings $targetSettings)
    $effectiveAllowRemoteDeletes = Get-EffectiveAllowRemoteDeletes -Settings $targetSettings -AllowDeletesSwitch:$AllowRemoteDeletes
    $skippedDeleteEntries = @()
    if (-not $effectiveAllowRemoteDeletes) {
        $skippedDeleteEntries = @($targetEntries | Where-Object { $_.Action -eq 'Delete' })
        $targetEntries = @($targetEntries | Where-Object { $_.Action -ne 'Delete' })
    }

    $targetRuns.Add([pscustomobject]@{
        Settings                 = $targetSettings
        TargetKey                = $targetKey
        LastSuccessfulCommit     = $lastSuccessfulCommit
        Entries                  = $targetEntries
        SkippedDeleteEntries     = $skippedDeleteEntries
        EffectiveAllowDeletes    = $effectiveAllowRemoteDeletes
    })
}

$runsWithEntries = @($targetRuns | Where-Object { @($_.Entries).Count -gt 0 -or @($_.SkippedDeleteEntries).Count -gt 0 })
if ($runsWithEntries.Count -eq 0) {
    $localRoot = Get-ObjectPropertyValue -Object $settings -Name 'localRoot'
    if ($localRoot) {
        Write-Host "No changed files found under localRoot '$localRoot' for project $($settings.projectName) in mode $Mode."
    }
    else {
        Write-Host "No changed files found for project $($settings.projectName) in mode $Mode."
    }
    exit 0
}

Write-Host "Project: $($settings.projectName)"
Write-Host "Repo: $resolvedRepoRoot"
Write-Host "Mode: $Mode"
Write-Host ("Targets: {0}" -f $resolvedTargets.Count)

for ($index = 0; $index -lt $targetRuns.Count; $index++) {
    $run = $targetRuns[$index]
    $targetSettings = $run.Settings
    $entries = @($run.Entries)
    $skippedDeleteEntries = @($run.SkippedDeleteEntries)
    $displayEntries = @(Limit-PreviewEntries -Entries $entries -Count $PreviewCount)
    $targetLabelText = Get-TargetLabelText -TargetSettings $targetSettings

    Write-Host ''
    Write-Host ("Target {0}/{1}: {2}" -f ($index + 1), $targetRuns.Count, $targetLabelText)
    Write-Host "Host: $([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'host'))"
    Write-Host "Protocol: $([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'protocol'))"
    Write-Host "Port: $([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'port'))"
    Write-Host "Remote path: $([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'remotePath'))"
    Write-Host "Local root: $([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'localRoot'))"
    if ($run.LastSuccessfulCommit) {
        Write-Host "Last successful commit: $($run.LastSuccessfulCommit)"
    }
    elseif ($deploymentCommit) {
        Write-Host 'Last successful commit: not recorded (this target will establish its baseline after a successful deploy)'
    }
    Write-Host ("Remote deletes: {0}" -f $(if ($run.EffectiveAllowDeletes) { 'enabled' } else { 'disabled' }))

    if ($entries.Count -eq 0) {
        Write-Host 'Planned actions: none'
    }
    else {
        if ($PreviewCount -gt 0 -and $entries.Count -gt $displayEntries.Count) {
            Write-Host ("Preview limit: showing {0} of {1} planned action(s)" -f $displayEntries.Count, $entries.Count)
        }
        Write-Host 'Planned actions:'
        foreach ($entry in $displayEntries) {
            Write-Host (" - {0}: {1}" -f $entry.Action.ToUpperInvariant(), $entry.RelativePath)
        }
        if (@($entries | Where-Object { $_.Action -eq 'Delete' }).Count -gt 0) {
            Write-Host 'Empty remote folders left by those deletes are removed afterwards.'
        }
    }

    if ($skippedDeleteEntries.Count -gt 0) {
        Write-Host ''
        Write-Host 'Skipped remote deletes:'
        foreach ($entry in @(Limit-PreviewEntries -Entries $skippedDeleteEntries -Count $PreviewCount)) {
            Write-Host (" - DELETE NOT SENT: {0}" -f $entry.RelativePath)
        }
        if ($PreviewCount -gt 0 -and $skippedDeleteEntries.Count -gt $PreviewCount) {
            Write-Host (" - ... and {0} more skipped delete(s)" -f ($skippedDeleteEntries.Count - $PreviewCount))
        }
        Write-Host 'Remote delete is off by default. Use -AllowRemoteDeletes or set allowRemoteDeletes to true if you want deletions mirrored.'
    }

    if ($DryRun) {
        $commands = Build-WinScpCommands -Entries $displayEntries -ResolvedRepoRoot $resolvedRepoRoot -Settings $targetSettings
        Write-Host ''
        Write-Host 'Dry run only. Generated WinSCP commands:'
        $commands | ForEach-Object { Write-Host ("  {0}" -f (Get-SafeDisplayCommand -Command $_)) }
    }
}

if ($DryRun) {
    exit 0
}

foreach ($run in $targetRuns) {
    $deleteEntriesForConfirmation = @($run.Entries | Where-Object { $_.Action -eq 'Delete' })
    if ($run.EffectiveAllowDeletes -and $deleteEntriesForConfirmation.Count -gt 0) {
        if (-not (Confirm-RemoteDeleteEntries -Entries $deleteEntriesForConfirmation -ProjectName ("{0} -> {1}" -f $settings.projectName, $run.Settings.targetProjectName) -RepoRoot $resolvedRepoRoot)) {
            throw 'Deployment cancelled because remote deletes were not confirmed.'
        }
    }
}

foreach ($run in $targetRuns) {
    $targetSettings = $run.Settings
    $entries = @($run.Entries)
    if ($entries.Count -eq 0) {
        continue
    }

    $targetLabelText = Get-TargetLabelText -TargetSettings $targetSettings
    Write-Host ''
    Write-Host ("Running deploy target '{0}'..." -f $targetLabelText)

    $winScpExecutable = Get-WinScpExecutable -Config $config -Settings $targetSettings
    $scriptFile = [System.IO.Path]::GetTempFileName()
    $commands = Build-WinScpCommands -Entries $entries -ResolvedRepoRoot $resolvedRepoRoot -Settings $targetSettings
    $winScpOutputLines = @()

    try {
        $commands | Set-Content -LiteralPath $scriptFile -Encoding ASCII

        $arguments = @("/script=$scriptFile")
        if (-not (Get-ObjectPropertyValue -Object $targetSettings -Name 'sessionName')) {
            $arguments += '/ini=nul'
        }

        $winScpOutputLines = @(& $winScpExecutable @arguments 2>&1 | ForEach-Object { $_.ToString() })
        if ($LASTEXITCODE -ne 0) {
            $displayLines = @(Get-ConciseWinScpOutput -Lines $winScpOutputLines)
            $hardFailures = @($displayLines | Where-Object {
                $_ -match '(?i)(failed|denied|abort|error|exception|timeout|disconnect)' -and
                $_ -notmatch "(?i)(cannot be listed|No such file|Could not retrieve file information|Can't get attributes of file)"
            })
            if ($hardFailures.Count -gt 0) {
                throw "WinSCP failed for target '$($targetSettings.targetProjectName)' with exit code $LASTEXITCODE.`n$($hardFailures -join [Environment]::NewLine)"
            }
            Write-Host '  Some remote deletes were already gone. Continuing.'
        }
    }
    finally {
        if (Test-Path -LiteralPath $scriptFile) {
            Remove-Item -LiteralPath $scriptFile -Force
        }
    }

    $conciseOutput = @(Get-ConciseWinScpOutput -Lines $winScpOutputLines)
    foreach ($line in $conciseOutput) {
        Write-Host ("  {0}" -f $line)
    }

    $deleteEntries = @($entries | Where-Object { $_.Action -eq 'Delete' })
    if ($deleteEntries.Count -gt 0) {
        try {
            $removedDirectories = @(Remove-EmptyDeletedRemoteDirectories -Entries $deleteEntries -Settings $targetSettings -WinScpExecutable $winScpExecutable)
            foreach ($removedDirectory in $removedDirectories) {
                $relativeDirectory = $removedDirectory
                $baseKey = ConvertTo-RemotePathKey -Path ([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'remotePath'))
                $prefix = if ($baseKey -eq '/') { '/' } else { $baseKey + '/' }
                if ($removedDirectory.StartsWith($prefix, [System.StringComparison]::Ordinal)) {
                    $relativeDirectory = $removedDirectory.Substring($prefix.Length)
                }
                Write-Host ("  OK DELETED FOLDER: {0}" -f $relativeDirectory)
            }
        }
        catch {
            Write-Host ("  Could not remove empty remote folders: {0}" -f $_.Exception.Message)
        }
    }

    if ($entries.Count -gt 0) {
        foreach ($entry in $entries) {
            $statusVerb = switch ([string]$entry.Action) {
                'Upload' { 'UPLOADED' }
                'Delete' { 'DELETED' }
                default { ([string]$entry.Action).ToUpperInvariant() }
            }
            Write-Host ("  OK {0}: {1}" -f $statusVerb, $entry.RelativePath)
        }
    }

    $actionLabel = if ($entries.Count -eq 1) { '1 action' } else { "$($entries.Count) actions" }
    Write-Host ("Completed {0} for '{1}'." -f $actionLabel, $targetLabelText)
    if ($deploymentCommit) {
        Set-LedgerTargetSuccess -Ledger $deploymentLedger -TargetKey $run.TargetKey -Commit $deploymentCommit -RemotePath ([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'remotePath'))
        Save-DeploymentLedger -Ledger $deploymentLedger -Path $ledgerPath
    }
    $entryDetailLines = @($entries | Select-Object -First 250 | ForEach-Object {
        "{0,-8} {1}" -f ([string]$_.Action).ToUpperInvariant(), $_.RelativePath
    })
    if ($entries.Count -gt $entryDetailLines.Count) {
        $entryDetailLines += "... plus $($entries.Count - $entryDetailLines.Count) more action(s)."
    }
    $deploymentDetails = @(
        "Status: Completed",
        "Initiated by: $deploymentInitiator",
        "Repository: $resolvedRepoRoot",
        "Target: $targetLabelText",
        "Remote path: $([string](Get-ObjectPropertyValue -Object $targetSettings -Name 'remotePath'))",
        "Mode: $Mode",
        "Commit: $(if ($deploymentCommit) { $deploymentCommit } else { 'Uncommitted staged changes' })",
        "Completed: $([DateTime]::Now.ToString('yyyy-MM-dd HH:mm:ss'))",
        '',
        "Actions ($($entries.Count)):",
        $entryDetailLines
    ) -join [Environment]::NewLine
    Show-GitZillaNotification -Title 'GitZilla deploy finished' -Message ("{0} completed for {1}. Click to view details." -f $actionLabel, $targetLabelText) -Details $deploymentDetails
}

Write-Host ''
if (-not $DryRun -and -not $PreflightComplete) {
    $postflight = & git -C $resolvedRepoRoot config --get gitzilla.postDeployScript
    if ($postflight) {
        $path = [IO.Path]::GetFullPath((Join-Path $resolvedRepoRoot ([string]$postflight)))
        if (-not $path.StartsWith($resolvedRepoRoot.Replace('/', '\') + '\', [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $path)) { throw 'Invalid repository post-deployment check.' }
        $shell = & git -C $resolvedRepoRoot config --get gitzilla.preDeployShell
        if (-not $shell) { $shell = 'pwsh.exe' }
        & $shell -NoProfile -File $path | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Public release verification failed.' }
    }
}
Write-Host 'Deployment completed successfully.'

} finally { if ($deploymentLock) { $deploymentLock.Dispose() } }
}
