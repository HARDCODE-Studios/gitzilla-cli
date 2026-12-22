[CmdletBinding()]
param(
    [string]$FileZillaXmlPath,

    [string]$OutputPath,

    [string]$TrustedCertificatesPath = (Join-Path $env:APPDATA 'FileZilla\trustedcerts.xml')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $OutputPath) {
    $OutputPath = Join-Path $PSScriptRoot 'gitzilla.config.json'
}

if (-not $FileZillaXmlPath) {
    throw 'Provide -FileZillaXmlPath pointing to your FileZilla.xml export.'
}

if (-not (Test-Path -LiteralPath $FileZillaXmlPath)) {
    throw "FileZilla XML file not found: $FileZillaXmlPath"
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

function Convert-FileZillaProtocol {
    param([string]$ProtocolCode)

    switch ($ProtocolCode) {
        '1' { return 'sftp' }
        default { return 'ftp' }
    }
}

function Test-FileZillaExplicitTls {
    param([string]$ProtocolCode)

    # FileZilla protocol code 4 is FTPES: FTP over explicit TLS.
    return $ProtocolCode -eq '4'
}

function Get-FileZillaTrustedCertificates {
    param([string]$Path)

    $trusted = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $trusted
    }

    try {
        [xml]$certificates = Get-Content -LiteralPath $Path -Raw
        foreach ($node in $certificates.SelectNodes('/FileZilla3/TrustedCerts/Certificate')) {
            $certificate = $null
            $sha256 = $null
            try {
                $hostName = Get-XmlChildText -Node $node -ChildName 'Host'
                $port = Get-XmlChildText -Node $node -ChildName 'Port'
                $hex = (Get-XmlChildText -Node $node -ChildName 'Data') -replace '\s', ''
                if (-not $hostName -or -not $port -or -not $hex -or $hex.Length % 2 -ne 0) { continue }

                $bytes = New-Object byte[] ($hex.Length / 2)
                for ($i = 0; $i -lt $bytes.Length; $i++) {
                    $bytes[$i] = [Convert]::ToByte($hex.Substring($i * 2, 2), 16)
                }
                $certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes)
                $now = Get-Date
                if ($certificate.NotBefore -gt $now -or $certificate.NotAfter -le $now) { continue }

                $key = ('{0}:{1}' -f $hostName.Trim().ToLowerInvariant(), [int]$port)
                if ($trusted.ContainsKey($key) -and $trusted[$key].NotBefore -ge $certificate.NotBefore) { continue }

                $sha256 = [Security.Cryptography.SHA256]::Create()
                $trusted[$key] = [pscustomobject]@{
                    Fingerprint = [BitConverter]::ToString($sha256.ComputeHash($certificate.RawData)).Replace('-', ':').ToLowerInvariant()
                    NotBefore = $certificate.NotBefore
                }
            }
            catch {
                # A malformed cache entry must not prevent importing other sites.
                continue
            }
            finally {
                if ($sha256) { $sha256.Dispose() }
                if ($certificate) { $certificate.Dispose() }
            }
        }
    }
    catch {
        Write-Warning 'Could not read FileZilla trusted certificates; existing GitZilla certificate settings will be preserved.'
    }
    return $trusted
}

function Get-XmlChildText {
    param(
        $Node,
        [string]$ChildName
    )

    if ($null -eq $Node) {
        return $null
    }

    $property = $Node.PSObject.Properties[$ChildName]
    if (-not $property) {
        return $null
    }

    if ($null -eq $property.Value) {
        return $null
    }

    return [string]$property.Value
}

function Convert-FileZillaRemoteDir {
    param([string]$RemoteDir)

    if ([string]::IsNullOrWhiteSpace($RemoteDir)) {
        return '/public_html'
    }

    $tokens = $RemoteDir -split ' '
    if ($tokens.Count -lt 2) {
        return '/public_html'
    }

    $segments = New-Object System.Collections.Generic.List[string]
    $index = 2
    while ($index -lt $tokens.Count) {
        $segmentLength = 0
        if (-not [int]::TryParse($tokens[$index], [ref]$segmentLength)) {
            break
        }

        $index++
        if ($index -ge $tokens.Count) {
            break
        }

        $segments.Add($tokens[$index])
        $index++
    }

    if ($segments.Count -eq 0) {
        return '/public_html'
    }

    return '/' + ($segments -join '/')
}

function Convert-Base64Password {
    param($ServerNode)

    $passNode = $ServerNode.PSObject.Properties['Pass']
    if (-not $passNode -or $null -eq $passNode.Value) {
        return $null
    }

    $passNode = $passNode.Value
    $encoding = $passNode.encoding
    $rawValue = [string]$passNode.'#text'

    if ([string]::IsNullOrWhiteSpace($rawValue)) {
        return $null
    }

    if ($encoding -eq 'base64') {
        return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($rawValue))
    }

    return $rawValue
}

function Get-ProjectKey {
    param(
        [string]$SiteName,
        [string]$LocalDir,
        [hashtable]$UsedKeys,
        [string]$ExistingKey = $null
    )

    $base = if ($LocalDir) {
        Split-Path -Path $LocalDir.TrimEnd('\') -Leaf
    }
    else {
        $SiteName
    }

    $key = ($base.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if (-not $key) {
        $key = 'project'
    }

    if ($ExistingKey) {
        $UsedKeys[$ExistingKey] = $true
        return $ExistingKey
    }

    $candidate = $key
    $suffix = 2
    while ($UsedKeys.ContainsKey($candidate)) {
        $candidate = "$key-$suffix"
        $suffix++
    }

    $UsedKeys[$candidate] = $true
    return $candidate
}

function Ensure-ConfigSkeleton {
    param($Config)

    if ($null -eq $Config) {
        $Config = [pscustomobject]@{}
    }

    if (-not (Get-ObjectPropertyValue -Object $Config -Name 'winScpPath')) {
        $Config | Add-Member -NotePropertyName winScpPath -NotePropertyValue 'C:\Program Files (x86)\WinSCP\WinSCP.com' -Force
    }

    $defaults = Get-ObjectPropertyValue -Object $Config -Name 'defaults'
    if ($null -eq $defaults) {
        $defaults = [pscustomobject]@{}
        $Config | Add-Member -NotePropertyName defaults -NotePropertyValue $defaults -Force
    }

    if (-not (Get-ObjectPropertyValue -Object $defaults -Name 'protocol')) {
        $defaults | Add-Member -NotePropertyName protocol -NotePropertyValue 'ftp' -Force
    }

    if ($null -eq (Get-ObjectPropertyValue -Object $defaults -Name 'port')) {
        $defaults | Add-Member -NotePropertyName port -NotePropertyValue 21 -Force
    }

    if (-not (Get-ObjectPropertyValue -Object $defaults -Name 'remotePath')) {
        $defaults | Add-Member -NotePropertyName remotePath -NotePropertyValue '/public_html' -Force
    }

    $projects = Get-ObjectPropertyValue -Object $Config -Name 'projects'
    if ($null -eq $projects) {
        $projects = [pscustomobject]@{}
        $Config | Add-Member -NotePropertyName projects -NotePropertyValue $projects -Force
    }

    return $Config
}

function Get-ImportedProjectSignature {
    param($Project)

    $displayName = [string](Get-ObjectPropertyValue -Object $Project -Name 'displayName' '')
    $hostName = [string](Get-ObjectPropertyValue -Object $Project -Name 'host' '')
    $port = [string](Get-ObjectPropertyValue -Object $Project -Name 'port' '')
    $protocol = [string](Get-ObjectPropertyValue -Object $Project -Name 'protocol' '')
    $username = [string](Get-ObjectPropertyValue -Object $Project -Name 'username' '')
    $remotePath = [string](Get-ObjectPropertyValue -Object $Project -Name 'remotePath' '')
    return (($displayName, $hostName, $port, $protocol, $username, $remotePath) -join '|').ToLowerInvariant()
}

function Get-ImportedProjectIdentity {
    param($Project)

    $siteName = [string](Get-ObjectPropertyValue -Object $Project -Name 'fileZillaSiteName' '')
    $displayName = [string](Get-ObjectPropertyValue -Object $Project -Name 'displayName' '')
    $hostName = [string](Get-ObjectPropertyValue -Object $Project -Name 'host' '')
    $localDir = [string](Get-ObjectPropertyValue -Object $Project -Name 'fileZillaLocalDir' '')
    $repoPath = [string](Get-ObjectPropertyValue -Object $Project -Name 'repoPath' '')
    $protocol = [string](Get-ObjectPropertyValue -Object $Project -Name 'protocol' '')
    $remotePath = [string](Get-ObjectPropertyValue -Object $Project -Name 'remotePath' '')

    $nameValue = if ([string]::IsNullOrWhiteSpace($siteName)) { $displayName } else { $siteName }
    $pathValue = if ([string]::IsNullOrWhiteSpace($localDir)) { $repoPath } else { $localDir }
    return (($nameValue, $hostName, $pathValue, $protocol, $remotePath) -join '|').ToLowerInvariant()
}

function Set-ImportedProjectValue {
    param(
        [hashtable]$Target,
        [string]$Name,
        $Value
    )

    if ($null -eq $Value) {
        return
    }

    if ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value)) {
        return
    }

    $Target[$Name] = $Value
}

function Build-ImportedProjectEntry {
    param(
        $ServerNode,
        [hashtable]$TrustedCertificates = @{}
    )

    $localDir = Get-XmlChildText -Node $ServerNode -ChildName 'LocalDir'
    $name = Get-XmlChildText -Node $ServerNode -ChildName 'Name'
    $protocolCode = Get-XmlChildText -Node $ServerNode -ChildName 'Protocol'
    $protocol = Convert-FileZillaProtocol -ProtocolCode $protocolCode
    $password = Convert-Base64Password -ServerNode $ServerNode
    $username = Get-XmlChildText -Node $ServerNode -ChildName 'User'
    $keyFile = Get-XmlChildText -Node $ServerNode -ChildName 'Keyfile'
    $portText = Get-XmlChildText -Node $ServerNode -ChildName 'Port'

    $entry = [ordered]@{
        importSource    = 'filezilla'
        fileZillaSiteName = $name
        fileZillaLocalDir = $localDir
        displayName     = $name
        host            = Get-XmlChildText -Node $ServerNode -ChildName 'Host'
        port            = if ([string]::IsNullOrWhiteSpace($portText)) { if ($protocol -eq 'sftp') { 22 } else { 21 } } else { [int]$portText }
        protocol        = $protocol
        remotePath      = Convert-FileZillaRemoteDir -RemoteDir (Get-XmlChildText -Node $ServerNode -ChildName 'RemoteDir')
    }

    # Older FileZilla entries can say generic FTP after a host starts requiring
    # TLS. Preserve any existing GitZilla TLS override unless FTPS is explicit.
    if (Test-FileZillaExplicitTls -ProtocolCode $protocolCode) {
        $entry.enableTls = $true
    }
    elseif ($protocolCode -eq '6') {
        $entry.enableTls = $false
    }

    # Generic FTP in FileZilla negotiates TLS when available. Reuse only a
    # current certificate the user already trusted for this exact host/port.
    $certificateKey = ('{0}:{1}' -f ([string]$entry.host).Trim().ToLowerInvariant(), $entry.port)
    if ($protocolCode -in @('0', '4') -and $TrustedCertificates.ContainsKey($certificateKey)) {
        $entry.enableTls = $true
        $entry.tlsCertificateFingerprint = $TrustedCertificates[$certificateKey].Fingerprint
    }

    if (-not [string]::IsNullOrWhiteSpace($username)) {
        $entry.username = $username
    }

    if ($password) {
        $entry.password = $password
    }

    if (-not [string]::IsNullOrWhiteSpace($keyFile)) {
        $entry.keyFile = $keyFile
    }

    if (-not [string]::IsNullOrWhiteSpace($localDir)) {
        $entry.repoPath = $localDir
    }

    return [pscustomobject]$entry
}

function Merge-ImportedProjectEntry {
    param(
        $ExistingProject,
        $ImportedProject
    )

    $merged = @{}
    if ($ExistingProject) {
        foreach ($property in $ExistingProject.PSObject.Properties) {
            $merged[$property.Name] = $property.Value
        }
    }

    # Generic FTP entries do not state whether TLS is required. Preserve a
    # previously saved TLS setting unless FileZilla explicitly provides one.
    foreach ($propertyName in @('importSource', 'fileZillaSiteName', 'fileZillaLocalDir', 'displayName', 'host', 'port', 'protocol', 'remotePath', 'username', 'password', 'keyFile', 'tlsCertificateFingerprint')) {
        Set-ImportedProjectValue -Target $merged -Name $propertyName -Value (Get-ObjectPropertyValue -Object $ImportedProject -Name $propertyName)
    }

    $importedTlsProperty = $ImportedProject.PSObject.Properties['enableTls']
    if ($importedTlsProperty) {
        Set-ImportedProjectValue -Target $merged -Name 'enableTls' -Value $importedTlsProperty.Value
    }

    $existingRepoPath = Get-ObjectPropertyValue -Object $ExistingProject -Name 'repoPath'
    if ([string]::IsNullOrWhiteSpace([string]$existingRepoPath)) {
        $importedRepoPath = Get-ObjectPropertyValue -Object $ImportedProject -Name 'repoPath'
        if (-not [string]::IsNullOrWhiteSpace([string]$importedRepoPath)) {
            $merged['repoPath'] = $importedRepoPath
        }
    }

    if (-not (Get-ObjectPropertyValue -Object $ImportedProject -Name 'password')) {
        $merged.Remove('password')
    }

    if (-not (Get-ObjectPropertyValue -Object $ImportedProject -Name 'keyFile')) {
        $merged.Remove('keyFile')
    }

    return [pscustomobject]$merged
}

[xml]$xml = Get-Content -LiteralPath $FileZillaXmlPath -Raw
$trustedCertificates = Get-FileZillaTrustedCertificates -Path $TrustedCertificatesPath
$serverNodes = Select-Xml -Xml $xml -XPath '//Server'
$usedKeys = @{}
$config = $null
if (Test-Path -LiteralPath $OutputPath) {
    $config = Get-Content -LiteralPath $OutputPath -Raw | ConvertFrom-Json
}

$config = Ensure-ConfigSkeleton -Config $config
$projectEntries = [ordered]@{}
foreach ($property in $config.projects.PSObject.Properties) {
    $projectEntries[$property.Name] = $property.Value
    $usedKeys[$property.Name] = $true
}

$existingImportedBySignature = @{}
$existingImportedByIdentity = @{}
foreach ($property in $config.projects.PSObject.Properties) {
    $importSource = [string](Get-ObjectPropertyValue -Object $property.Value -Name 'importSource' '')
    if ($importSource -eq 'filezilla') {
        $signature = Get-ImportedProjectSignature -Project $property.Value
        if (-not $existingImportedBySignature.ContainsKey($signature)) {
            $existingImportedBySignature[$signature] = $property.Name
        }

        $identity = Get-ImportedProjectIdentity -Project $property.Value
        if (-not $existingImportedByIdentity.ContainsKey($identity)) {
            $existingImportedByIdentity[$identity] = $property.Name
        }
    }
}

$importedSiteCount = 0
foreach ($match in $serverNodes) {
    $server = $match.Node
    $name = Get-XmlChildText -Node $server -ChildName 'Name'

    if ([string]::IsNullOrWhiteSpace($name)) {
        continue
    }

    $importedSiteCount++
    $importedProject = Build-ImportedProjectEntry -ServerNode $server -TrustedCertificates $trustedCertificates
    $signature = Get-ImportedProjectSignature -Project $importedProject
    $identity = Get-ImportedProjectIdentity -Project $importedProject
    $localDir = Get-XmlChildText -Node $server -ChildName 'LocalDir'
    $preferredKey = Get-ProjectKey -SiteName $name -LocalDir $localDir -UsedKeys @{}
    $existingKey = $null

    if ($existingImportedByIdentity.ContainsKey($identity)) {
        $existingKey = [string]$existingImportedByIdentity[$identity]
    }
    elseif ($projectEntries.Contains($preferredKey)) {
        $preferredProject = $projectEntries[$preferredKey]
        $preferredImportSource = [string](Get-ObjectPropertyValue -Object $preferredProject -Name 'importSource' '')
        $preferredSignature = Get-ImportedProjectSignature -Project $preferredProject
        $preferredIdentity = Get-ImportedProjectIdentity -Project $preferredProject
        if ($preferredSignature -eq $signature -or ($preferredImportSource -eq 'filezilla' -and $preferredIdentity -eq $identity)) {
            $existingKey = $preferredKey
        }
    }
    elseif ($existingImportedBySignature.ContainsKey($signature)) {
        $existingKey = [string]$existingImportedBySignature[$signature]
    }

    $projectKey = Get-ProjectKey -SiteName $name -LocalDir $localDir -UsedKeys $usedKeys -ExistingKey $existingKey
    $existingProject = if ($projectEntries.Contains($projectKey)) { $projectEntries[$projectKey] } else { $null }
    $projectEntries[$projectKey] = Merge-ImportedProjectEntry -ExistingProject $existingProject -ImportedProject $importedProject
    $existingImportedBySignature[$signature] = $projectKey
    $existingImportedByIdentity[$identity] = $projectKey
}

$config | Add-Member -NotePropertyName generatedFrom -NotePropertyValue $FileZillaXmlPath -Force
$config.projects = [pscustomobject]$projectEntries

$config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputPath -Encoding UTF8
Write-Host "Imported $importedSiteCount FileZilla entries to $OutputPath"
