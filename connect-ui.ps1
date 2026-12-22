[CmdletBinding()]
param(
    [string]$ConfigPath,
    [string]$InitialRepoPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# The compiled PS2EXE host does not populate PSScriptRoot.
$script:GitZillaRoot = if ($PSScriptRoot) {
    $PSScriptRoot
} else {
    Split-Path -Parent ([System.Reflection.Assembly]::GetEntryAssembly().Location)
}
if (-not $script:GitZillaRoot) { throw 'Unable to locate the GitZilla application directory.' }

if (-not $ConfigPath) {
    $ConfigPath = Join-Path $script:GitZillaRoot 'gitzilla.config.json'
}

$script:uiCrashLogPath = Join-Path $script:GitZillaRoot 'ui-crash.log'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies @('System.Drawing', 'System.Windows.Forms', 'System') @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

[ComImport]
[Guid("d57c7288-d4ad-4768-be02-9d969532d960")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IFileOpenDialog {
    [PreserveSig] int Show(IntPtr parent);
    void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
    void SetFileTypeIndex(uint iFileType);
    void GetFileTypeIndex(out uint piFileType);
    void Advise(IntPtr pfde, out uint pdwCookie);
    void Unadvise(uint dwCookie);
    void SetOptions(uint fos);
    void GetOptions(out uint pfos);
    void SetDefaultFolder(IShellItem psi);
    void SetFolder(IShellItem psi);
    void GetFolder(out IShellItem ppsi);
    void GetCurrentSelection(out IShellItem ppsi);
    void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
    void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
    void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
    void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
    void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
    void GetResult(out IShellItem ppsi);
    void AddPlace(IShellItem psi, uint fdap);
    void SetDefaultExtension([MarshalAs(UnmanagedType.LPWStr)] string pszDefaultExtension);
    void Close(int hr);
    void SetClientGuid(ref Guid guid);
    void ClearClientData();
    void SetFilter(IntPtr pFilter);
    void GetResults(out IntPtr ppenum);
    void GetSelectedItems(out IntPtr ppsai);
}

[ComImport]
[Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IShellItem {
    void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
    void GetParent(out IShellItem ppsi);
    void GetDisplayName(SIGDN sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
    void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
    void Compare(IShellItem psi, uint hint, out int piOrder);
}

enum SIGDN : uint {
    FILESYSPATH = 0x80058000
}

[ComImport]
[Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")]
class FileOpenDialogRCW {
}

public static class GitZillaNative {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern int SetCurrentProcessExplicitAppUserModelID(string appID);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName(
        [MarshalAs(UnmanagedType.LPWStr)] string pszPath,
        IntPtr pbc,
        ref Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IShellItem ppv
    );

    public static string ShowModernFolderPicker(IntPtr ownerHandle, string initialPath, string title) {
        var dialog = (IFileOpenDialog)new FileOpenDialogRCW();
        uint options;
        dialog.GetOptions(out options);
        dialog.SetOptions(options | 0x00000020u | 0x00000040u | 0x00000800u);
        dialog.SetTitle(title);
        dialog.SetOkButtonLabel("Select Folder");

        if (!string.IsNullOrWhiteSpace(initialPath) && Directory.Exists(initialPath)) {
            var shellItemGuid = typeof(IShellItem).GUID;
            IShellItem folder;
            SHCreateItemFromParsingName(initialPath, IntPtr.Zero, ref shellItemGuid, out folder);
            dialog.SetFolder(folder);
            dialog.SetDefaultFolder(folder);
        }

        int hr = dialog.Show(ownerHandle);
        const int ERROR_CANCELLED = unchecked((int)0x800704C7);
        if (hr == ERROR_CANCELLED) {
            return null;
        }
        if (hr != 0) {
            Marshal.ThrowExceptionForHR(hr);
        }

        IShellItem result;
        dialog.GetResult(out result);
        string path;
        result.GetDisplayName(SIGDN.FILESYSPATH, out path);
        return path;
    }
}

public class GitZillaButton : Button {
    public Color FillColor { get; set; }
    public Color HoverFillColor { get; set; }
    public Color PressedFillColor { get; set; }
    public int CornerRadius { get; set; }

    private bool _isHovered;
    private bool _isPressed;

    public GitZillaButton() {
        FillColor = Color.FromArgb(35, 107, 73);
        HoverFillColor = Color.FromArgb(46, 122, 84);
        PressedFillColor = Color.FromArgb(28, 90, 59);
        CornerRadius = 12;
        FlatStyle = FlatStyle.Flat;
        FlatAppearance.BorderSize = 0;
        BackColor = Color.Transparent;
        TabStop = true;
        DoubleBuffered = true;
        ResizeRedraw = true;
        SetStyle(
            ControlStyles.AllPaintingInWmPaint |
            ControlStyles.UserPaint |
            ControlStyles.OptimizedDoubleBuffer |
            ControlStyles.ResizeRedraw |
            ControlStyles.SupportsTransparentBackColor,
            true
        );
    }

    protected override void OnMouseEnter(EventArgs e) {
        _isHovered = true;
        Invalidate();
        base.OnMouseEnter(e);
    }

    protected override void OnMouseLeave(EventArgs e) {
        _isHovered = false;
        _isPressed = false;
        Invalidate();
        base.OnMouseLeave(e);
    }

    protected override void OnMouseDown(MouseEventArgs mevent) {
        if (mevent.Button == MouseButtons.Left) {
            _isPressed = true;
            Invalidate();
        }
        base.OnMouseDown(mevent);
    }

    protected override void OnMouseUp(MouseEventArgs mevent) {
        _isPressed = false;
        Invalidate();
        base.OnMouseUp(mevent);
    }

    protected override void OnEnabledChanged(EventArgs e) {
        Invalidate();
        base.OnEnabledChanged(e);
    }

    protected override void OnPaint(PaintEventArgs e) {
        e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        e.Graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
        e.Graphics.Clear(Parent != null ? Parent.BackColor : Color.White);

        Rectangle rect = new Rectangle(0, 0, Width - 1, Height - 1);
        int radius = Math.Max(4, Math.Min(CornerRadius, Math.Min(Width, Height) / 2));

        using (GraphicsPath path = CreateRoundRect(rect, radius)) {
            Color fill = FillColor;
            if (!Enabled) {
                fill = Color.FromArgb(210, 220, 214);
            } else if (_isPressed) {
                fill = PressedFillColor;
            } else if (_isHovered) {
                fill = HoverFillColor;
            }

            using (SolidBrush brush = new SolidBrush(fill)) {
                e.Graphics.FillPath(brush, path);
            }
        }

        TextRenderer.DrawText(
            e.Graphics,
            Text,
            Font,
            rect,
            Enabled ? ForeColor : Color.FromArgb(112, 121, 115),
            TextFormatFlags.HorizontalCenter |
            TextFormatFlags.VerticalCenter |
            TextFormatFlags.EndEllipsis |
            TextFormatFlags.SingleLine
        );
    }

    private static GraphicsPath CreateRoundRect(Rectangle rect, int radius) {
        GraphicsPath path = new GraphicsPath();
        int diameter = radius * 2;
        path.AddArc(rect.X, rect.Y, diameter, diameter, 180, 90);
        path.AddArc(rect.Right - diameter, rect.Y, diameter, diameter, 270, 90);
        path.AddArc(rect.Right - diameter, rect.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(rect.X, rect.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }
}

public class GitZillaComboBox : ComboBox {
    protected override void OnMouseWheel(MouseEventArgs e) {
        if (DroppedDown) {
            base.OnMouseWheel(e);
            return;
        }
    }
}
'@

[System.Windows.Forms.Application]::EnableVisualStyles()
[void][GitZillaNative]::SetCurrentProcessExplicitAppUserModelID('HardcodeStudios.GitZilla')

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

function ConvertTo-ObjectArray {
    param($Value)

    $items = New-Object System.Collections.Generic.List[object]
    if ($null -eq $Value) {
        return ,[object[]]@()
    }

    foreach ($item in @($Value)) {
        if ($null -eq $item) {
            continue
        }

        # Flatten the common PowerShell trap: ,@($array) returned, then wrapped again with @().
        if (($item -is [System.Array]) -and -not ($item -is [string]) -and -not ($item -is [byte[]])) {
            foreach ($nested in @($item)) {
                if ($null -ne $nested) {
                    [void]$items.Add($nested)
                }
            }
            continue
        }

        [void]$items.Add($item)
    }

    return ,[object[]]$items.ToArray()
}

function Get-CollectionCount {
    param($Value)

    return (ConvertTo-ObjectArray -Value $Value).Count
}

function Get-Projects {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return ,[object[]]@()
    }

    $config = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $projectsObject = Get-ObjectPropertyValue -Object $config -Name 'projects'
    if ($null -eq $projectsObject) {
        return ,[object[]]@()
    }

    $projects = foreach ($property in $projectsObject.PSObject.Properties) {
        [pscustomobject]@{
            Key              = $property.Name
            DisplayName      = Get-ObjectPropertyValue -Object $property.Value -Name 'displayName'
            Host             = Get-ObjectPropertyValue -Object $property.Value -Name 'host'
            RepoPath         = Get-ObjectPropertyValue -Object $property.Value -Name 'repoPath'
            ImportSource     = Get-ObjectPropertyValue -Object $property.Value -Name 'importSource'
            FileZillaLocalDir = Get-ObjectPropertyValue -Object $property.Value -Name 'fileZillaLocalDir'
        }
    }

    return ,[object[]]@($projects | Sort-Object Key)
}

function Normalize-RepoPath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }

    try {
        return ([System.IO.Path]::GetFullPath([string]$Path)).Replace('/', '\').TrimEnd('\', '/')
    }
    catch {
        return $null
    }
}

function Get-ProjectMatchDedupKey {
    param($Project)

    if (-not $Project) {
        return ''
    }

    $displayName = [string](Get-ObjectPropertyValue -Object $Project -Name 'DisplayName' '')
    $hostName = [string](Get-ObjectPropertyValue -Object $Project -Name 'Host' '')
    $repoPath = Normalize-RepoPath -Path (Get-ObjectPropertyValue -Object $Project -Name 'RepoPath')
    $fileZillaLocalDir = Normalize-RepoPath -Path (Get-ObjectPropertyValue -Object $Project -Name 'FileZillaLocalDir')
    $pathToken = if ($fileZillaLocalDir) { $fileZillaLocalDir } elseif ($repoPath) { $repoPath } else { '' }

    return (($displayName, $hostName, $pathToken) -join '|').ToLowerInvariant()
}

function Select-PreferredProjects {
    param([object[]]$Projects)

    $preferredByKey = @{}
    foreach ($project in @($Projects)) {
        $dedupKey = Get-ProjectMatchDedupKey -Project $project
        if ([string]::IsNullOrWhiteSpace($dedupKey)) {
            $dedupKey = [string](Get-ObjectPropertyValue -Object $project -Name 'Key' '')
        }

        if (-not $preferredByKey.ContainsKey($dedupKey)) {
            $preferredByKey[$dedupKey] = $project
            continue
        }

        $current = $preferredByKey[$dedupKey]
        $projectScore = 0
        $currentScore = 0

        if ([string](Get-ObjectPropertyValue -Object $project -Name 'ImportSource' '') -eq 'filezilla') { $projectScore += 2 }
        if ([string](Get-ObjectPropertyValue -Object $current -Name 'ImportSource' '') -eq 'filezilla') { $currentScore += 2 }
        if (-not [string]::IsNullOrWhiteSpace([string](Get-ObjectPropertyValue -Object $project -Name 'FileZillaLocalDir' ''))) { $projectScore += 1 }
        if (-not [string]::IsNullOrWhiteSpace([string](Get-ObjectPropertyValue -Object $current -Name 'FileZillaLocalDir' ''))) { $currentScore += 1 }

        if ($projectScore -gt $currentScore) {
            $preferredByKey[$dedupKey] = $project
        }
    }

    return ,[object[]]@($preferredByKey.Values | Sort-Object DisplayName, Host, Key)
}

function Get-MatchingImportedProjectsForRepo {
    param([string]$RepoRoot)

    $normalizedRepoRoot = Normalize-RepoPath -Path $RepoRoot
    if (-not $normalizedRepoRoot) {
        return ,[object[]]@()
    }

    return ,(ConvertTo-ObjectArray -Value (Select-PreferredProjects -Projects @(
        $script:projects |
        Where-Object {
            -not [string]::IsNullOrWhiteSpace($_.Host) -and (
                (Normalize-RepoPath -Path $_.RepoPath) -eq $normalizedRepoRoot -or
                (Normalize-RepoPath -Path $_.FileZillaLocalDir) -eq $normalizedRepoRoot
            )
        } |
        Sort-Object DisplayName, Host, Key
    )))
}

function Get-ImportedProjectFamilyKey {
    param($Project)

    $displayName = if ($Project -and $Project.PSObject.Properties['DisplayName']) { [string]$Project.DisplayName } else { '' }
    if ([string]::IsNullOrWhiteSpace($displayName)) {
        return ''
    }

    $normalized = ($displayName.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    $tokens = @(
        $normalized -split '-' |
        Where-Object {
            $_ -and $_ -notin @('latest', 'staging', 'stage', 'production', 'prod', 'main', 'org', 'com', 'net', 'co', 'za')
        }
    )

    return ($tokens -join '-')
}

function Get-ProjectByKey {
    param([string]$ProjectKey)

    if ([string]::IsNullOrWhiteSpace($ProjectKey)) {
        return $null
    }

    return $script:projects | Where-Object { $_.Key -eq $ProjectKey } | Select-Object -First 1
}

function Get-SiblingImportedProjectsForProjectKey {
    param([string]$ProjectKey)

    $project = Get-ProjectByKey -ProjectKey $ProjectKey
    if (-not $project) {
        return ,[object[]]@()
    }

    $groupPath = Normalize-RepoPath -Path $(if ($project.FileZillaLocalDir) { $project.FileZillaLocalDir } else { $project.RepoPath })
    $familyKey = Get-ImportedProjectFamilyKey -Project $project

    return ,(ConvertTo-ObjectArray -Value (Select-PreferredProjects -Projects @(
        $script:projects |
        Where-Object {
            if ([string]::IsNullOrWhiteSpace($_.Host)) {
                return $false
            }

            $samePath = $false
            if ($groupPath) {
                $samePath = (
                    (Normalize-RepoPath -Path $_.FileZillaLocalDir) -eq $groupPath -or
                    (Normalize-RepoPath -Path $_.RepoPath) -eq $groupPath
                )
            }

            $sameFamily = $false
            if ($familyKey) {
                $sameFamily = ((Get-ImportedProjectFamilyKey -Project $_) -eq $familyKey)
            }

            return ($samePath -or $sameFamily)
        } |
        Sort-Object DisplayName, Host, Key
    )))
}

function Append-Log {
    param(
        [System.Windows.Forms.TextBox]$TextBox,
        [string]$Message
    )

    $TextBox.AppendText($Message + [Environment]::NewLine)
}

function Set-ButtonStyle {
    param(
        [System.Windows.Forms.Control]$Button,
        [System.Drawing.Color]$BackColor,
        [System.Drawing.Color]$ForeColor
    )

    if ($Button -is [GitZillaButton]) {
        $Button.FillColor = $BackColor
        $Button.HoverFillColor = if ($BackColor.GetBrightness() -gt 0.7) {
            [System.Drawing.Color]::FromArgb(222, 228, 224)
        }
        else {
            [System.Drawing.Color]::FromArgb(46, 122, 84)
        }
        $Button.PressedFillColor = if ($BackColor.GetBrightness() -gt 0.7) {
            [System.Drawing.Color]::FromArgb(208, 215, 210)
        }
        else {
            [System.Drawing.Color]::FromArgb(28, 90, 59)
        }
        $Button.CornerRadius = 12
        $Button.FlatStyle = 'Flat'
        $Button.FlatAppearance.BorderSize = 0
        $Button.BackColor = [System.Drawing.Color]::Transparent
        $Button.UseVisualStyleBackColor = $false
    }
    else {
        $Button.FlatStyle = 'Flat'
        $Button.FlatAppearance.BorderSize = 0
        $Button.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(46, 122, 84)
        $Button.FlatAppearance.MouseDownBackColor = [System.Drawing.Color]::FromArgb(28, 90, 59)
        $Button.BackColor = $BackColor
    }

    $Button.BackColor = $BackColor
    $Button.ForeColor = $ForeColor
    $Button.Cursor = 'Hand'
    $Button.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5, [System.Drawing.FontStyle]::Bold)
    $Button.Padding = New-Object System.Windows.Forms.Padding(10, 0, 10, 0)
}

function Set-InputStyle {
    param([System.Windows.Forms.Control]$Control)

    $Control.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $Control.BackColor = [System.Drawing.Color]::FromArgb(247, 250, 247)
}

function Set-FieldStyle {
    param([System.Windows.Forms.Control]$Control)

    Set-InputStyle -Control $Control
    $Control.ForeColor = [System.Drawing.Color]::FromArgb(28, 42, 35)

    if ($Control -is [System.Windows.Forms.TextBox]) {
        $Control.BorderStyle = 'FixedSingle'
        $Control.Margin = New-Object System.Windows.Forms.Padding(0)
    }

    if ($Control -is [System.Windows.Forms.ComboBox]) {
        $Control.FlatStyle = 'Flat'
    }
}

function Set-ComboBoxDrawStyle {
    param([System.Windows.Forms.ComboBox]$ComboBox)

    if (-not $ComboBox) {
        return
    }

    $ComboBox.DrawMode = [System.Windows.Forms.DrawMode]::OwnerDrawFixed
    $ComboBox.ItemHeight = 22
    $ComboBox.DropDownStyle = 'DropDownList'
    $ComboBox.Add_DrawItem({
        param($sender, $eventArgs)

        $eventArgs.DrawBackground()

        if ($eventArgs.Index -lt 0) {
            return
        }

        $rawItem = $sender.Items[$eventArgs.Index]
        $itemText = if ($rawItem -and $rawItem.PSObject.Properties['Label']) {
            [string]$rawItem.Label
        }
        else {
            [string]$rawItem
        }
        $isSelected = (($eventArgs.State -band [System.Windows.Forms.DrawItemState]::Selected) -eq [System.Windows.Forms.DrawItemState]::Selected)
        $textColor = if ($isSelected) {
            [System.Drawing.Color]::White
        }
        else {
            [System.Drawing.Color]::FromArgb(28, 42, 35)
        }

        [System.Windows.Forms.TextRenderer]::DrawText(
            $eventArgs.Graphics,
            $itemText,
            $sender.Font,
            $eventArgs.Bounds,
            $textColor,
            [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::Left -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis
        )

        $eventArgs.DrawFocusRectangle()
    })
}

function New-InputShell {
    param(
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height,
        [string]$Anchor = 'Top, Left'
    )

    $panel = New-Object System.Windows.Forms.Panel
    $panel.Location = New-Object System.Drawing.Point($X, $Y)
    $panel.Size = New-Object System.Drawing.Size($Width, $Height)
    $panel.Anchor = $Anchor
    $panel.BackColor = [System.Drawing.Color]::White
    $panel.Padding = New-Object System.Windows.Forms.Padding(1)

    $inner = New-Object System.Windows.Forms.Panel
    $inner.Dock = 'Fill'
    $inner.BackColor = [System.Drawing.Color]::FromArgb(247, 250, 247)
    [void]$panel.Controls.Add($inner)

    return $panel
}

function Put-ControlInInputShell {
    param(
        [System.Windows.Forms.Panel]$Shell,
        [System.Windows.Forms.Control]$Control
    )

    $Control.Location = New-Object System.Drawing.Point(10, 6)
    $Control.Width = [Math]::Max(10, $Shell.ClientSize.Width - 20)
    $Control.Anchor = 'Top, Left, Right'
    [void]$Shell.Controls[0].Controls.Add($Control)
}

function Set-PlaceholderText {
    param(
        [System.Windows.Forms.Control]$Control,
        [string]$Text
    )

    if (-not $Control -or -not $Text) {
        return
    }

    $applyPlaceholder = {
        param($sender, $eventArgs)
        [void][GitZillaNative]::SendMessage($sender.Handle, 0x1501, [IntPtr]1, $Text)
    }.GetNewClosure()

    if ($Control.IsHandleCreated) {
        & $applyPlaceholder $Control $null
    }
    else {
        $Control.Add_HandleCreated($applyPlaceholder)
    }
}

function Get-AdvancedToggleText {
    param([bool]$Expanded)

    $glyph = if ($Expanded) { [char]0x25BE } else { [char]0x25B8 }
    return ('{0} Advanced options' -f $glyph)
}

function Get-HardcodeLogoPath {
    $candidates = @(
        (Join-Path (Join-Path $script:GitZillaRoot 'assets') 'hardcode-studios-logo.png'),
        (Join-Path (Join-Path $script:GitZillaRoot 'assets') 'hardcode-logo.png')
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    return $null
}

function Get-GitZillaAssetPath {
    param([string[]]$Names)

    foreach ($name in $Names) {
        $candidate = Join-Path (Join-Path $script:GitZillaRoot 'assets') $name
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    return $null
}

function Get-TrimmedImage {
    param([string]$Path)

    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
        return $null
    }

    $source = New-Object System.Drawing.Bitmap $Path
    $minX = $source.Width
    $minY = $source.Height
    $maxX = -1
    $maxY = -1

    for ($y = 0; $y -lt $source.Height; $y++) {
        for ($x = 0; $x -lt $source.Width; $x++) {
            $pixel = $source.GetPixel($x, $y)
            if ($pixel.A -gt 0) {
                if ($x -lt $minX) { $minX = $x }
                if ($y -lt $minY) { $minY = $y }
                if ($x -gt $maxX) { $maxX = $x }
                if ($y -gt $maxY) { $maxY = $y }
            }
        }
    }

    if ($maxX -lt $minX -or $maxY -lt $minY) {
        $result = $source.Clone()
        $source.Dispose()
        return $result
    }

    $rect = New-Object System.Drawing.Rectangle($minX, $minY, ($maxX - $minX + 1), ($maxY - $minY + 1))
    $trimmed = $source.Clone($rect, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $source.Dispose()
    return $trimmed
}

function Get-HeaderMascotImage {
    param([string]$Path)

    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
        return $null
    }

    # The source lockup includes the wordmark below the mascot. Crop that lower
    # section for a recognisable mark that can be used at header scale.
    $source = New-Object System.Drawing.Bitmap $Path
    $mascotHeight = [Math]::Min($source.Height, [int]($source.Width * 0.74))
    $mascot = $source.Clone((New-Object System.Drawing.Rectangle 0, 0, $source.Width, $mascotHeight), [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $source.Dispose()

    return $mascot
}

function New-Card {
    param(
        [string]$Title,
        [string]$Body,
        [int]$X,
        [int]$Y,
        [int]$Width,
        [int]$Height
    )

    $panel = New-Object System.Windows.Forms.Panel
    $panel.Location = New-Object System.Drawing.Point($X, $Y)
    $panel.Size = New-Object System.Drawing.Size($Width, $Height)
    $panel.BackColor = [System.Drawing.Color]::White
    $panel.BorderStyle = 'FixedSingle'

    $titleLabel = New-Object System.Windows.Forms.Label
    $titleLabel.Text = $Title
    $titleLabel.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11, [System.Drawing.FontStyle]::Bold)
    $titleLabel.ForeColor = [System.Drawing.Color]::FromArgb(22, 49, 37)
    $titleLabel.Location = New-Object System.Drawing.Point(16, 14)
    $titleLabel.Size = New-Object System.Drawing.Size(($Width - 32), 24)
    [void]$panel.Controls.Add($titleLabel)

    $bodyLabel = New-Object System.Windows.Forms.Label
    $bodyLabel.Text = $Body
    $bodyLabel.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $bodyLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
    $bodyLabel.Location = New-Object System.Drawing.Point(16, 40)
    $bodyLabel.Size = New-Object System.Drawing.Size(($Width - 32), 36)
    [void]$panel.Controls.Add($bodyLabel)

    return $panel
}

function Invoke-GitZillaScript {
    param(
        [string]$ScriptPath,
        [string[]]$Arguments,
        [System.Windows.Forms.TextBox]$LogTextBox
    )

    $quoteArgument = {
        param([string]$Value)

        if ($null -eq $Value) {
            return '""'
        }

        if ($Value.Length -eq 0) {
            return '""'
        }

        if ($Value -match '^[A-Za-z0-9_:\\./-]+$') {
            return $Value
        }

        return '"' + ($Value -replace '(\\*)"', '$1$1\"') + '"'
    }

    $encodedArguments = @(
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-STA',
        '-File',
        $ScriptPath
    ) + @($Arguments)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = (($encodedArguments | ForEach-Object { & $quoteArgument $_ }) -join ' ')
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    [void]$process.Start()

    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()

    if ($stdout) {
        Append-Log -TextBox $LogTextBox -Message $stdout.TrimEnd()
    }

    if ($stderr) {
        Append-Log -TextBox $LogTextBox -Message $stderr.TrimEnd()
    }

    return $process.ExitCode
}

function Get-RepoProjectKey {
    param(
        [string]$RepoRoot,
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return $null
    }

    $normalizedRepoRoot = if ($RepoRoot) { ([System.IO.Path]::GetFullPath($RepoRoot)).Replace('/', '\').TrimEnd('\', '/') } else { $null }
    $config = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $projectsObject = Get-ObjectPropertyValue -Object $config -Name 'projects'
    if ($null -eq $projectsObject) {
        return $null
    }

    $repoMatches = New-Object System.Collections.Generic.List[string]
    foreach ($property in $projectsObject.PSObject.Properties) {
        $repoPath = Get-ObjectPropertyValue -Object $property.Value -Name 'repoPath'
        $normalizedProjectRepoPath = if ($repoPath) { ([System.IO.Path]::GetFullPath($repoPath)).Replace('/', '\').TrimEnd('\', '/') } else { $null }
        if ($normalizedProjectRepoPath -and $normalizedProjectRepoPath -eq $normalizedRepoRoot) {
            $repoMatches.Add($property.Name)
        }
    }

    if ($repoMatches.Count -eq 0) {
        return $null
    }

    $preferredMatch = @($repoMatches.ToArray()) |
        Where-Object {
            $property = $projectsObject.PSObject.Properties[$_]
            if (-not $property) {
                return $false
            }

            $importSource = [string](Get-ObjectPropertyValue -Object $property.Value -Name 'importSource' '')
            return ($importSource -ne 'filezilla')
        } |
        Select-Object -Last 1

    if ($preferredMatch) {
        return [string]$preferredMatch
    }

    return [string]$repoMatches[$repoMatches.Count - 1]
}

function Get-RepoProjectInfo {
    param(
        [string]$RepoRoot,
        [string]$Path
    )

    if (-not $RepoRoot -or -not (Test-Path -LiteralPath $Path)) {
        return $null
    }

    $normalizedRepoRoot = if ($RepoRoot) { ([System.IO.Path]::GetFullPath($RepoRoot)).Replace('/', '\').TrimEnd('\', '/') } else { $null }
    $config = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $projectsObject = Get-ObjectPropertyValue -Object $config -Name 'projects'
    if ($null -eq $projectsObject) {
        return $null
    }

    $repoMatches = New-Object System.Collections.Generic.List[object]
    foreach ($property in $projectsObject.PSObject.Properties) {
        $repoPath = Get-ObjectPropertyValue -Object $property.Value -Name 'repoPath'
        $normalizedProjectRepoPath = if ($repoPath) { ([System.IO.Path]::GetFullPath($repoPath)).Replace('/', '\').TrimEnd('\', '/') } else { $null }
        if ($normalizedProjectRepoPath -and $normalizedProjectRepoPath -eq $normalizedRepoRoot) {
            $repoMatches.Add([pscustomobject]@{
                ProjectKey  = $property.Name
                ImportSource = Get-ObjectPropertyValue -Object $property.Value -Name 'importSource'
                DisplayName = Get-ObjectPropertyValue -Object $property.Value -Name 'displayName'
                Host        = Get-ObjectPropertyValue -Object $property.Value -Name 'host'
                Username    = Get-ObjectPropertyValue -Object $property.Value -Name 'username'
                RemotePath  = Get-ObjectPropertyValue -Object $property.Value -Name 'remotePath'
                Protocol    = Get-ObjectPropertyValue -Object $property.Value -Name 'protocol'
                Port        = Get-ObjectPropertyValue -Object $property.Value -Name 'port'
                LocalRoot   = Get-ObjectPropertyValue -Object $property.Value -Name 'localRoot'
                AllowRemoteDeletes = Get-ObjectPropertyValue -Object $property.Value -Name 'allowRemoteDeletes'
                ExtraDeployPaths = Get-ObjectPropertyValue -Object $property.Value -Name 'extraDeployPaths'
                DeployTargets = Get-ObjectPropertyValue -Object $property.Value -Name 'deployTargets'
            })
        }
    }

    if ($repoMatches.Count -eq 0) {
        return $null
    }

    $preferredMatch = @($repoMatches.ToArray()) |
        Where-Object {
            $importSource = [string](Get-ObjectPropertyValue -Object $_ -Name 'ImportSource' '')
            return ($importSource -ne 'filezilla')
        } |
        Select-Object -Last 1

    if ($preferredMatch) {
        return $preferredMatch
    }

    return $repoMatches[$repoMatches.Count - 1]
}

function Get-InferredProjectKey {
    param([string]$RepoRoot)

    if (-not $RepoRoot) {
        return $null
    }

    $leaf = Split-Path -Path $RepoRoot.TrimEnd('\') -Leaf
    $key = ($leaf.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if (-not $key) {
        return 'project'
    }

    return $key
}

function Normalize-Text {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ''
    }

    return (($Value.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-'))
}

function Find-BestSavedProjectIndex {
    param(
        [string]$RepoRoot,
        [System.Windows.Forms.ComboBox]$ComboBox
    )

    if (-not $RepoRoot -or (Get-CollectionCount -Value $script:projects) -eq 0) {
        return -1
    }

    $normalizedRepoRoot = if ($RepoRoot) { ([System.IO.Path]::GetFullPath($RepoRoot)).Replace('/', '\').TrimEnd('\', '/') } else { $null }
    $repoLeaf = Split-Path -Path $RepoRoot.TrimEnd('\') -Leaf
    $repoKey = Normalize-Text -Value $repoLeaf
    $bestScore = -1
    $bestIndex = -1

    for ($index = 2; $index -lt $ComboBox.Items.Count; $index++) {
        $itemText = [string]$ComboBox.Items[$index]
        $projectKey = ($itemText -split '\s+\|\s+')[0]
        $project = $script:projects | Where-Object { $_.Key -eq $projectKey } | Select-Object -First 1
        if (-not $project) {
            continue
        }

        $score = 0
        $savedRepoLeaf = ''
        if ($project.RepoPath) {
            $savedRepoLeaf = Split-Path -Path $project.RepoPath.TrimEnd('\') -Leaf
        }
        $savedRepoKey = Normalize-Text -Value $savedRepoLeaf
        $displayKey = Normalize-Text -Value $project.DisplayName
        $projectNameKey = Normalize-Text -Value $project.Key

        $normalizedProjectRepoPath = if ($project.RepoPath) { ([System.IO.Path]::GetFullPath($project.RepoPath)).Replace('/', '\').TrimEnd('\', '/') } else { $null }
        if ($normalizedProjectRepoPath -and $normalizedProjectRepoPath -eq $normalizedRepoRoot) {
            $score = 100
        }
        elseif ($projectNameKey -eq $repoKey) {
            $score = 90
        }
        elseif ($savedRepoKey -eq $repoKey -and $repoKey) {
            $score = 80
        }
        elseif ($displayKey -eq $repoKey -and $repoKey) {
            $score = 70
        }
        elseif ($displayKey -like "*$repoKey*" -and $repoKey) {
            $score = 60
        }

        if ($score -gt $bestScore) {
            $bestScore = $score
            $bestIndex = $index
        }
    }

    return $bestIndex
}

function Find-SavedProjectIndexByKey {
    param(
        [string]$ProjectKey,
        [System.Windows.Forms.ComboBox]$ComboBox
    )

    if (-not $ProjectKey -or -not $ComboBox) {
        return -1
    }

    for ($index = 2; $index -lt $ComboBox.Items.Count; $index++) {
        $itemText = [string]$ComboBox.Items[$index]
        if ((($itemText -split '\s+\|\s+')[0]) -eq $ProjectKey) {
            return $index
        }
    }

    return -1
}

function Remove-SavedProjectEntry {
    param(
        [string]$ProjectKey,
        [string]$Path
    )

    if (-not $ProjectKey -or -not (Test-Path -LiteralPath $Path)) {
        return $false
    }

    $config = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $projectsObject = Get-ObjectPropertyValue -Object $config -Name 'projects'
    if (-not $projectsObject) {
        return $false
    }

    $property = $projectsObject.PSObject.Properties[$ProjectKey]
    if (-not $property) {
        return $false
    }

    $projectsObject.PSObject.Properties.Remove($ProjectKey)
    $config | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Path -Encoding UTF8
    return $true
}

function Get-DeployTargetProjectKeys {
    param($DeployTargets)

    $keys = New-Object System.Collections.Generic.List[string]
    foreach ($target in @($DeployTargets)) {
        if ($target -is [string]) {
            if (-not [string]::IsNullOrWhiteSpace($target)) {
                $keys.Add([string]$target)
            }
            continue
        }

        $projectKey = [string](Get-ObjectPropertyValue -Object $target -Name 'project')
        if (-not [string]::IsNullOrWhiteSpace($projectKey)) {
            $keys.Add($projectKey)
        }
    }

    return ,@($keys)
}

function Sync-RepoSelectionState {
    param([bool]$AllowAutoSelectSavedEntry = $true)

    $repoRoot = $repoText.Text.Trim()
    $repoInfo = Get-RepoProjectInfo -RepoRoot $repoText.Text -Path $ConfigPath
    if ($repoInfo) {
        $rawDeployTargets = Get-ObjectPropertyValue -Object $repoInfo -Name 'DeployTargets'
        $deployTargets = if ($null -eq $rawDeployTargets) { @() } else { ConvertTo-ObjectArray -Value $rawDeployTargets }
        if ((Get-CollectionCount -Value $deployTargets) -eq 0 -and $repoInfo.Host) {
            $matchedImportedProjects = ConvertTo-ObjectArray -Value (Get-MatchingImportedProjectsForRepo -RepoRoot $repoRoot)
            $legacyMatch = $matchedImportedProjects | Where-Object { $_.Host -eq $repoInfo.Host } | Select-Object -First 1
            if ($legacyMatch) {
                $deployTargets = @([pscustomobject]@{ project = [string]$legacyMatch.Key })
            }
        }

        Refresh-TargetRows -RepoRoot $repoRoot -SelectedTargets $deployTargets -SeedProjectKey $repoInfo.ProjectKey
        $linkedIndex = Find-SavedProjectIndexByKey -ProjectKey $repoInfo.ProjectKey -ComboBox $savedCombo
        $deployTargetKeys = @(Get-DeployTargetProjectKeys -DeployTargets $deployTargets)
        if ((Get-CollectionCount -Value $deployTargetKeys) -eq 1) {
            $linkedIndex = Find-SavedProjectIndexByKey -ProjectKey $deployTargetKeys[0] -ComboBox $savedCombo
        }
        if ($AllowAutoSelectSavedEntry -and $linkedIndex -ge 2 -and $savedCombo.SelectedIndex -ne 1) {
            Set-ComboSelectedIndexSafe -ComboBox $savedCombo -Index $linkedIndex -FallbackIndex 0
        }

        $advancedLocalRootText.Text = [string](Get-ObjectPropertyValue -Object $repoInfo -Name 'LocalRoot')
        $advancedRemotePathText.Text = [string](Get-ObjectPropertyValue -Object $repoInfo -Name 'RemotePath')
        $allowRemoteDeletesCheck.Checked = [bool](Get-ObjectPropertyValue -Object $repoInfo -Name 'AllowRemoteDeletes' -DefaultValue $false)
        $extraPaths = Get-ObjectPropertyValue -Object $repoInfo -Name 'ExtraDeployPaths'
        if ($extraPaths) {
            $advancedExtraPathsText.Text = ((ConvertTo-ObjectArray -Value $extraPaths) -join ', ')
        }
        else {
            $advancedExtraPathsText.Text = ''
        }

        $deployTargetCount = Get-CollectionCount -Value $deployTargetKeys
        if ($deployTargetCount -gt 1) {
            $statusLabel.Text = ("This repo is linked to {0} deploy targets." -f $deployTargetCount)
        }
        elseif ($deployTargetCount -eq 1) {
            $statusLabel.Text = 'This repo is already linked to a saved FTP entry.'
        }
        else {
            $statusLabel.Text = 'This repo already has saved GitZilla settings.'
        }
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
        return
    }

    $seedProjectKey = if ($savedCombo.SelectedIndex -ge 2 -and $savedCombo.SelectedItem) { (([string]$savedCombo.SelectedItem) -split '\s+\|\s+')[0] } else { $null }
    Refresh-TargetRows -RepoRoot $repoRoot -SelectedTargets @() -SeedProjectKey $seedProjectKey
    $matchedIndex = Find-BestSavedProjectIndex -RepoRoot $repoText.Text -ComboBox $savedCombo
    if ($AllowAutoSelectSavedEntry -and $matchedIndex -ge 2 -and $savedCombo.SelectedIndex -le 1) {
        Set-ComboSelectedIndexSafe -ComboBox $savedCombo -Index $matchedIndex -FallbackIndex 0
        $statusLabel.Text = 'A matching saved FTP entry was auto-selected for this repo.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
    }
    elseif ($savedCombo.SelectedIndex -ne 1) {
        Set-ComboSelectedIndexSafe -ComboBox $savedCombo -Index 0 -FallbackIndex 0
    }
    $advancedLocalRootText.Text = ''
    $advancedRemotePathText.Text = ''
    $allowRemoteDeletesCheck.Checked = $false
    $advancedExtraPathsText.Text = ''
}

function Get-SelectedTargetKeysFromText {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return @()
    }

    return @(
        $Text -split '\s*,\s*' |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        ForEach-Object { [string]$_ } |
        Select-Object -Unique
    )
}

function Set-SelectedTargetKeysText {
    param(
        [System.Windows.Forms.CheckedListBox]$ListBox,
        [string[]]$ProjectKeys
    )

    $normalizedKeys = @($ProjectKeys | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    for ($index = 0; $index -lt $ListBox.Items.Count; $index++) {
        $item = $ListBox.Items[$index]
        $projectKey = if ($item -and $item.PSObject.Properties['Key']) { [string]$item.Key } else { '' }
        $ListBox.SetItemChecked($index, ($normalizedKeys -contains $projectKey))
    }
}

function Get-SelectedTargetKeysFromList {
    param([System.Windows.Forms.CheckedListBox]$ListBox)

    $keys = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($ListBox.CheckedItems)) {
        if ($item -and $item.PSObject.Properties['Key']) {
            $key = [string]$item.Key
            if (-not [string]::IsNullOrWhiteSpace($key)) {
                $keys.Add($key)
            }
        }
    }

    return ,@($keys | Select-Object -Unique)
}

function Get-ProjectOptionItems {
    # Return each option as an item.  Wrapping the array here makes WinForms see
    # one array object instead of the FTP entries, leaving the dropdown blank.
    return (ConvertTo-ObjectArray -Value (
        (Select-PreferredProjects -Projects @(
        $script:projects |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_.Host) } |
        Sort-Object DisplayName, Host, Key
        )) |
        ForEach-Object {
            [pscustomobject]@{
                Key   = $_.Key
                Label = ('{0} | {1} | {2}' -f $(if ($_.DisplayName) { $_.DisplayName } else { $_.Key }), $(if ($_.Host) { $_.Host } else { 'No host' }), $_.Key)
            }
        }
    ))
}

function Update-TargetRowLayout {
    param(
        [System.Windows.Forms.Panel]$RowPanel,
        [int]$AvailableWidth = 0
    )

    if (-not $RowPanel -or -not $RowPanel.Tag) {
        return
    }

    $checkBox = $RowPanel.Tag.CheckBox
    $combo = $RowPanel.Tag.ComboBox
    $removeButton = $RowPanel.Tag.RemoveButton
    $remotePathText = $RowPanel.Tag.RemotePathText
    if (-not $checkBox -or -not $combo -or -not $removeButton -or -not $remotePathText) {
        return
    }

    $rowWidth = if ($AvailableWidth -gt 0) { $AvailableWidth } else { $RowPanel.Width }
    $rowWidth = [Math]::Max(460, $rowWidth)
    $checkWidth = 26
    $gap = 8
    $removeWidth = 96
    $comboLeft = $checkWidth + $gap
    $comboWidth = [Math]::Max(220, $rowWidth - $comboLeft - $removeWidth - $gap)
    $removeLeft = $comboLeft + $comboWidth + $gap
    $remoteTop = 38
    $remoteHeight = 28

    $RowPanel.Size = New-Object System.Drawing.Size($rowWidth, 72)
    $checkBox.Location = New-Object System.Drawing.Point(0, 7)
    $combo.Location = New-Object System.Drawing.Point($comboLeft, 2)
    $combo.Size = New-Object System.Drawing.Size($comboWidth, 30)
    $removeButton.Location = New-Object System.Drawing.Point($removeLeft, 0)
    $removeButton.Size = New-Object System.Drawing.Size($removeWidth, 34)
    $remotePathText.Location = New-Object System.Drawing.Point($comboLeft, $remoteTop)
    $remotePathText.Size = New-Object System.Drawing.Size([Math]::Max(220, $rowWidth - $comboLeft), $remoteHeight)
}

function New-TargetRow {
    param(
        [object[]]$Options,
        [string]$SelectedProjectKey = $null,
        [bool]$IsChecked = $true,
        [string]$TargetRemotePath = $null
    )

    $rowPanel = New-Object System.Windows.Forms.Panel
    $rowPanel.Size = New-Object System.Drawing.Size(760, 72)
    $rowPanel.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 8)

    $checkBox = New-Object System.Windows.Forms.CheckBox
    $checkBox.Size = New-Object System.Drawing.Size(24, 24)
    $checkBox.Checked = $IsChecked
    [void]$rowPanel.Controls.Add($checkBox)

    $combo = New-Object GitZillaComboBox
    $combo.DropDownStyle = 'DropDownList'
    $combo.DisplayMember = 'Label'
    Set-FieldStyle -Control $combo
    Set-ComboBoxDrawStyle -ComboBox $combo
    foreach ($option in @($Options)) {
        [void]$combo.Items.Add($option)
    }

    if ($SelectedProjectKey) {
        for ($index = 0; $index -lt $combo.Items.Count; $index++) {
            if ([string]$combo.Items[$index].Key -eq $SelectedProjectKey) {
                $combo.SelectedIndex = $index
                break
            }
        }
    }
    elseif ($combo.Items.Count -gt 0) {
        $combo.SelectedIndex = 0
    }

    [void]$rowPanel.Controls.Add($combo)

    $remotePathText = New-Object System.Windows.Forms.TextBox
    Set-FieldStyle -Control $remotePathText
    $remotePathText.Text = [string]$TargetRemotePath
    [void]$rowPanel.Controls.Add($remotePathText)
    Set-PlaceholderText -Control $remotePathText -Text 'This FTP only: blank uses the target/default root'

    $removeButton = New-Object GitZillaButton
    $removeButton.Text = 'Remove'
    Set-ButtonStyle -Button $removeButton -BackColor ([System.Drawing.Color]::FromArgb(248, 234, 231)) -ForeColor ([System.Drawing.Color]::FromArgb(122, 44, 32))
    [void]$rowPanel.Controls.Add($removeButton)

    $rowPanel.Tag = [pscustomobject]@{
        CheckBox     = $checkBox
        ComboBox     = $combo
        RemotePathText = $remotePathText
        RemoveButton = $removeButton
    }

    $availableRowWidth = if ($targetRowsPanel) { [Math]::Max(460, $targetRowsPanel.ClientSize.Width - 24) } else { 760 }
    Update-TargetRowLayout -RowPanel $rowPanel -AvailableWidth $availableRowWidth

    $rowPanelRef = $rowPanel
    $targetRowsPanelRef = $targetRowsPanel
    $statusLabelRef = $statusLabel
    $removeButton.Add_Click({
        if ($targetRowsPanelRef -and -not $targetRowsPanelRef.IsDisposed -and $rowPanelRef -and -not $rowPanelRef.IsDisposed) {
            $targetRowsPanelRef.Controls.Remove($rowPanelRef)
            $rowPanelRef.Dispose()
            if ($updateSetupLayout) {
                & $updateSetupLayout
            }
        }

        $checkedCount = if ($targetRowsPanelRef -and -not $targetRowsPanelRef.IsDisposed) {
            Get-CollectionCount -Value (Get-SelectedTargetKeysFromRows -RowsPanel $targetRowsPanelRef)
        }
        else {
            0
        }

        if ($statusLabelRef -and -not $statusLabelRef.IsDisposed) {
            $statusLabelRef.Text = if ($checkedCount -gt 0) { "{0} FTP target(s) selected for this repo." -f $checkedCount } else { 'No FTP targets selected for this repo.' }
            $statusLabelRef.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
        }
    }.GetNewClosure())

    return $rowPanel
}

function Get-SelectedTargetReferencesFromRows {
    param([System.Windows.Forms.FlowLayoutPanel]$RowsPanel)

    $targets = New-Object System.Collections.Generic.List[object]
    foreach ($row in @($RowsPanel.Controls)) {
        $tag = $row.Tag
        if (-not $tag) {
            continue
        }

        if (-not $tag.CheckBox.Checked) {
            continue
        }

        $selectedItem = $tag.ComboBox.SelectedItem
        if ($selectedItem -and $selectedItem.PSObject.Properties['Key']) {
            $key = [string]$selectedItem.Key
            if (-not [string]::IsNullOrWhiteSpace($key)) {
                $targetData = [ordered]@{
                    project = $key
                }

                $targetRemotePath = [string]$tag.RemotePathText.Text
                if (-not [string]::IsNullOrWhiteSpace($targetRemotePath)) {
                    $targetData['remotePath'] = $targetRemotePath.Trim()
                }

                $targets.Add([pscustomobject]$targetData)
            }
        }
    }

    $dedupedTargets = New-Object System.Collections.Generic.List[object]
    $seenProjects = @{}
    foreach ($target in $targets) {
        $projectKey = [string](Get-ObjectPropertyValue -Object $target -Name 'project')
        if ([string]::IsNullOrWhiteSpace($projectKey)) {
            continue
        }

        $seenProjects[$projectKey] = $target
    }

    foreach ($projectKey in $seenProjects.Keys) {
        [void]$dedupedTargets.Add($seenProjects[$projectKey])
    }

    return ,[object[]]$dedupedTargets.ToArray()
}

function Get-SelectedTargetKeysFromRows {
    param([System.Windows.Forms.FlowLayoutPanel]$RowsPanel)

    # The references helper returns an array as one pipeline object. Normalize
    # it before piping so each target's project property can be read.
    $targets = ConvertTo-ObjectArray -Value (Get-SelectedTargetReferencesFromRows -RowsPanel $RowsPanel)
    return ,[object[]]@(
        $targets |
        ForEach-Object { [string](Get-ObjectPropertyValue -Object $_ -Name 'project') } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )
}

function Refresh-TargetRows {
    param(
        [string]$RepoRoot,
        [object[]]$SelectedTargets = @(),
        [string]$SeedProjectKey = $null
    )

    $SelectedTargets = ConvertTo-ObjectArray -Value $SelectedTargets
    $repoMatches = ConvertTo-ObjectArray -Value (Get-MatchingImportedProjectsForRepo -RepoRoot $RepoRoot)
    if ((Get-CollectionCount -Value $repoMatches) -eq 0 -and $SeedProjectKey) {
        $repoMatches = ConvertTo-ObjectArray -Value (Get-SiblingImportedProjectsForProjectKey -ProjectKey $SeedProjectKey)
    }

    $options = ConvertTo-ObjectArray -Value (Get-ProjectOptionItems)
    $targetRowsPanel.Controls.Clear()

    if ((Get-CollectionCount -Value $SelectedTargets) -gt 0) {
        foreach ($selectedTarget in $SelectedTargets) {
            if ($null -eq $selectedTarget) {
                continue
            }

            if ($selectedTarget -is [string]) {
                [void]$targetRowsPanel.Controls.Add((New-TargetRow -Options $options -SelectedProjectKey ([string]$selectedTarget) -IsChecked $true))
                continue
            }

            $selectedKey = [string](Get-ObjectPropertyValue -Object $selectedTarget -Name 'project')
            $selectedRemotePath = [string](Get-ObjectPropertyValue -Object $selectedTarget -Name 'remotePath')
            [void]$targetRowsPanel.Controls.Add((New-TargetRow -Options $options -SelectedProjectKey $selectedKey -TargetRemotePath $selectedRemotePath -IsChecked $true))
        }
    }
    elseif ((Get-CollectionCount -Value $repoMatches) -gt 0) {
        foreach ($match in $repoMatches) {
            [void]$targetRowsPanel.Controls.Add((New-TargetRow -Options $options -SelectedProjectKey $match.Key -IsChecked $true))
        }
    }
    else {
        [void]$targetRowsPanel.Controls.Add((New-TargetRow -Options $options -SelectedProjectKey $SeedProjectKey -IsChecked $false))
    }

    $matchedTargetsHint.Text = if ((Get-CollectionCount -Value $repoMatches) -gt 0) {
        'Tick the FTP targets you want active for this repo. Add Row lets you include another target manually.'
    }
    else {
        'No exact imported path match was found. Use Add Row to choose the target manually.'
    }

    $availableRowWidth = [Math]::Max(460, $targetRowsPanel.ClientSize.Width - 24)
    foreach ($row in @($targetRowsPanel.Controls)) {
        Update-TargetRowLayout -RowPanel $row -AvailableWidth $availableRowWidth
    }

    if ($updateSetupLayout) {
        & $updateSetupLayout
    }
}

function Set-ComboSelectedIndexSafe {
    param(
        [System.Windows.Forms.ComboBox]$ComboBox,
        $Index,
        [int]$FallbackIndex = 0
    )

    if (-not $ComboBox) {
        return
    }

    $resolvedIndex = $FallbackIndex
    $candidate = @($Index) | Select-Object -First 1
    if ($null -ne $candidate) {
        $parsedIndex = 0
        if ([int]::TryParse([string]$candidate, [ref]$parsedIndex)) {
            $resolvedIndex = $parsedIndex
        }
    }

    if ($resolvedIndex -lt 0 -or $resolvedIndex -ge $ComboBox.Items.Count) {
        $resolvedIndex = $FallbackIndex
    }

    if ($resolvedIndex -ge 0 -and $resolvedIndex -lt $ComboBox.Items.Count) {
        $ComboBox.SelectedIndex = $resolvedIndex
    }
}

function Refresh-MatchedTargetsList {
    param(
        [string]$RepoRoot,
        [string[]]$SelectedProjectKeys = @()
    )

    $repoMatches = ConvertTo-ObjectArray -Value (Get-MatchingImportedProjectsForRepo -RepoRoot $RepoRoot)
    $matchedTargetsList.Items.Clear()

    foreach ($match in $repoMatches) {
        $label = '{0} | {1} | {2}' -f $match.DisplayName, $match.Host, $match.Key
        [void]$matchedTargetsList.Items.Add([pscustomobject]@{
            Key   = $match.Key
            Label = $label
        })
    }

    for ($index = 0; $index -lt $matchedTargetsList.Items.Count; $index++) {
        $item = $matchedTargetsList.Items[$index]
        $matchedTargetsList.SetItemChecked($index, (@($SelectedProjectKeys) -contains [string]$item.Key))
    }

    $hasMatches = ((Get-CollectionCount -Value $repoMatches) -gt 0)
    $matchedTargetsList.Visible = $hasMatches
    $matchedTargetsHint.Visible = $true
    $savedComboShell.Visible = -not $hasMatches
    $savedCombo.Visible = -not $hasMatches
    $ftpLabel.Text = if ($hasMatches) {
        'Matched imported FTP targets'
    }
    else {
        ('FTP Credentials ({0} entries available)' -f (Get-CollectionCount -Value $script:projects))
    }
    if ($hasMatches) {
        $matchedTargetsHint.Text = 'Pick which matched FTP credentials should be active for this repo.'
    }
    else {
        $matchedTargetsHint.Text = 'No imported FileZilla entries matched this repo path. Import or use custom/manual fallback.'
    }

    return $matches
}

function Get-IntValue {
    param(
        $Value,
        [int]$DefaultValue = 0
    )

    $candidate = @($Value) | Select-Object -First 1
    if ($null -eq $candidate) {
        return $DefaultValue
    }

    $parsed = 0
    if ([int]::TryParse([string]$candidate, [ref]$parsed)) {
        return $parsed
    }

    return $DefaultValue
}

function Invoke-Safely {
    param([scriptblock]$Action)

    try {
        & $Action
    }
    catch {
        # Let the UI keep opening even if a non-critical layout refresh fails.
    }
}

function Write-UiCrashLog {
    param(
        [string]$Stage,
        [System.Exception]$Exception = $null,
        [object]$Record = $null
    )

    try {
        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add(("Timestamp: {0}" -f [DateTime]::Now.ToString('s')))
        $lines.Add(("Stage: {0}" -f $Stage))

        if ($Exception) {
            $lines.Add(("Exception: {0}" -f $Exception.Message))
        }

        if ($Record) {
            if ($Record.ScriptStackTrace) {
                $lines.Add('ScriptStackTrace:')
                $lines.Add([string]$Record.ScriptStackTrace)
            }

            if ($Record.InvocationInfo) {
                $invocation = $Record.InvocationInfo
                $lines.Add(("ScriptName: {0}" -f $invocation.ScriptName))
                $lines.Add(("ScriptLineNumber: {0}" -f $invocation.ScriptLineNumber))
                $lines.Add(("Line: {0}" -f $invocation.Line))
                $lines.Add(("PositionMessage: {0}" -f $invocation.PositionMessage))
            }
        }

        $lines.Add('')
        Add-Content -LiteralPath $script:uiCrashLogPath -Value $lines -Encoding UTF8
    }
    catch {
    }
}

function Show-FolderPicker {
    param(
        [System.Windows.Forms.IWin32Window]$Owner,
        [string]$InitialPath
    )

    $ownerHandle = if ($Owner) { $Owner.Handle } else { [IntPtr]::Zero }
    return [GitZillaNative]::ShowModernFolderPicker($ownerHandle, $InitialPath, 'Choose the local Git repository folder')
}

function New-GitZillaBadgeBitmap {
    param(
        [int]$Width = 40,
        [int]$Height = 40
    )

    function New-RoundedPath {
        param(
            [int]$X,
            [int]$Y,
            [int]$Width,
            [int]$Height,
            [int]$Radius
        )

        $path = New-Object System.Drawing.Drawing2D.GraphicsPath
        $diameter = $Radius * 2
        $path.AddArc($X, $Y, $diameter, $diameter, 180, 90)
        $path.AddArc($X + $Width - $diameter, $Y, $diameter, $diameter, 270, 90)
        $path.AddArc($X + $Width - $diameter, $Y + $Height - $diameter, $diameter, $diameter, 0, 90)
        $path.AddArc($X, $Y + $Height - $diameter, $diameter, $diameter, 90, 90)
        $path.CloseFigure()
        return $path
    }

    $bitmap = New-Object System.Drawing.Bitmap $Width, $Height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $graphics.Clear([System.Drawing.Color]::Transparent)

    $outerMargin = [Math]::Max(2, [Math]::Floor([Math]::Min($Width, $Height) * 0.11))
    $outerWidth = $Width - ($outerMargin * 2)
    $outerHeight = $Height - ($outerMargin * 2)
    $outerRadius = [Math]::Max(6, [Math]::Floor([Math]::Min($outerWidth, $outerHeight) * 0.24))
    $innerInset = [Math]::Max(3, [Math]::Floor([Math]::Min($outerWidth, $outerHeight) * 0.16))
    $innerRadius = [Math]::Max(4, [Math]::Floor([Math]::Min($outerWidth, $outerHeight) * 0.18))

    $badgeBrush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Rectangle $outerMargin, $outerMargin, $outerWidth, $outerHeight),
        [System.Drawing.Color]::FromArgb(79, 224, 154),
        [System.Drawing.Color]::FromArgb(35, 154, 102),
        45
    )
    $outerPath = New-RoundedPath -X $outerMargin -Y $outerMargin -Width $outerWidth -Height $outerHeight -Radius $outerRadius
    $graphics.FillPath($badgeBrush, $outerPath)

    $innerBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(17, 37, 28))
    $innerPath = New-RoundedPath -X ($outerMargin + $innerInset) -Y ($outerMargin + $innerInset) -Width ($outerWidth - ($innerInset * 2)) -Height ($outerHeight - ($innerInset * 2)) -Radius $innerRadius
    $graphics.FillPath($innerBrush, $innerPath)

    $fontSize = [Math]::Max(12, [Math]::Floor([Math]::Min($Width, $Height) * 0.34))
    $font = New-Object System.Drawing.Font('Georgia', $fontSize, ([System.Drawing.FontStyle]::Bold -bor [System.Drawing.FontStyle]::Italic), [System.Drawing.GraphicsUnit]::Pixel)
    $textBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 253, 245))
    $format = New-Object System.Drawing.StringFormat
    $format.Alignment = [System.Drawing.StringAlignment]::Center
    $format.LineAlignment = [System.Drawing.StringAlignment]::Center
    $graphics.DrawString('GZ', $font, $textBrush, (New-Object System.Drawing.RectangleF ($outerMargin + $innerInset), ($outerMargin + $innerInset), ($outerWidth - ($innerInset * 2)), ($outerHeight - ($innerInset * 2))), $format)

    $font.Dispose()
    $textBrush.Dispose()
    $format.Dispose()
    $innerBrush.Dispose()
    $innerPath.Dispose()
    $outerPath.Dispose()
    $badgeBrush.Dispose()
    $graphics.Dispose()

    return $bitmap
}

function New-GitZillaIcon {
    $iconAssetPath = Get-GitZillaAssetPath -Names @('gitzilla-app-icon-256.png.tmp.png', 'gitzilla-favicon.png', 'gitzilla-favicon-32.png', 'gitzilla-lockup-source.png', 'gitzilla-logo-source.png')
    if ($iconAssetPath) {
        $bitmap = New-Object System.Drawing.Bitmap $iconAssetPath
    }
    else {
        $bitmap = New-GitZillaBadgeBitmap -Width 32 -Height 32
    }

    $icon = [System.Drawing.Icon]::FromHandle($bitmap.GetHicon())
    return $icon
}

$script:projects = Get-Projects -Path $ConfigPath
$script:hardcodeLogoPath = Get-HardcodeLogoPath
$script:gitzillaMascotPath = Get-GitZillaAssetPath -Names @('gitzilla-header-icon.png', 'gitzilla-icon-source.png', 'gitzilla-logo-source.png')
$script:gitzillaWordmarkPath = Get-GitZillaAssetPath -Names @('gitzilla-text-source.png')
$script:appVersion = '1.0.0'
$script:appYear = (Get-Date).Year
$script:isInitializingUi = $true

$form = New-Object System.Windows.Forms.Form
$form.Text = 'GitZilla'
$form.StartPosition = 'CenterScreen'
$form.MinimumSize = New-Object System.Drawing.Size(940, 656)
$form.Size = $form.MinimumSize
$form.BackColor = [System.Drawing.Color]::FromArgb(246, 247, 245)
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$form.Icon = New-GitZillaIcon
$form.ShowIcon = $true
$form.ShowInTaskbar = $true

$toolTip = New-Object System.Windows.Forms.ToolTip
$toolTip.AutoPopDelay = 10000
$toolTip.InitialDelay = 250
$toolTip.ReshowDelay = 120
$toolTip.ShowAlways = $true

$header = New-Object System.Windows.Forms.Panel
$header.Location = New-Object System.Drawing.Point(0, 0)
$header.Size = New-Object System.Drawing.Size(804, 76)
$header.Anchor = 'Top, Left, Right'
$header.BackColor = [System.Drawing.Color]::FromArgb(24, 39, 32)
$form.Controls.Add($header)

$mascotLogo = New-Object System.Windows.Forms.PictureBox
$mascotLogo.Location = New-Object System.Drawing.Point(10, 7)
$mascotLogo.Size = New-Object System.Drawing.Size(60, 60)
$mascotLogo.SizeMode = 'Zoom'
if ($script:gitzillaMascotPath) {
    $mascotLogo.Image = Get-HeaderMascotImage -Path $script:gitzillaMascotPath
}
$header.Controls.Add($mascotLogo)

$titleLogo = New-Object System.Windows.Forms.PictureBox
$titleLogo.Location = New-Object System.Drawing.Point(78, 12)
$titleLogo.Size = New-Object System.Drawing.Size(178, 28)
$titleLogo.SizeMode = 'Zoom'
if ($script:gitzillaWordmarkPath) {
    $titleLogo.Image = Get-TrimmedImage -Path $script:gitzillaWordmarkPath
}
$header.Controls.Add($titleLogo)

$title = New-Object System.Windows.Forms.Label
$title.Text = 'GitZilla'
$title.Location = New-Object System.Drawing.Point(78, 10)
$title.Size = New-Object System.Drawing.Size(220, 34)
$title.ForeColor = [System.Drawing.Color]::White
$title.Font = New-Object System.Drawing.Font('Georgia', 21, ([System.Drawing.FontStyle]::Bold -bor [System.Drawing.FontStyle]::Italic))
$title.Visible = -not $script:gitzillaWordmarkPath
$header.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = 'Import FTP entries, link repos, and keep deploy targets accurate.'
$subtitle.Location = New-Object System.Drawing.Point(80, 45)
$subtitle.Size = New-Object System.Drawing.Size(480, 18)
$subtitle.ForeColor = [System.Drawing.Color]::FromArgb(218, 232, 226)
$subtitle.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$header.Controls.Add($subtitle)

$contentPanel = New-Object System.Windows.Forms.Panel
$contentPanel.Location = New-Object System.Drawing.Point(8, 86)
$contentPanel.Size = New-Object System.Drawing.Size(788, 534)
$contentPanel.Anchor = 'Top, Left, Right, Bottom'
$contentPanel.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 250)
$contentPanel.BorderStyle = 'None'
$form.Controls.Add($contentPanel)

$importButton = New-Object GitZillaButton
$importButton.Text = 'Import FileZilla XML'
$importButton.Location = New-Object System.Drawing.Point(558, 322)
$importButton.Size = New-Object System.Drawing.Size(138, 34)
$importButton.Anchor = 'Top, Right'
Set-ButtonStyle -Button $importButton -BackColor ([System.Drawing.Color]::FromArgb(35, 107, 73)) -ForeColor ([System.Drawing.Color]::White)

$refreshButton = New-Object GitZillaButton
$refreshButton.Text = 'Refresh'
$refreshButton.Location = New-Object System.Drawing.Point(464, 322)
$refreshButton.Size = New-Object System.Drawing.Size(84, 34)
$refreshButton.Anchor = 'Top, Right'
Set-ButtonStyle -Button $refreshButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))

$aboutButton = New-Object GitZillaButton
$aboutButton.Text = 'About'
$aboutButton.Location = New-Object System.Drawing.Point(776, 20)
$aboutButton.Size = New-Object System.Drawing.Size(78, 32)
$aboutButton.Anchor = 'Top, Right'
$aboutButton.Visible = $false
Set-ButtonStyle -Button $aboutButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))
$header.Controls.Add($aboutButton)

$actionsPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$actionsPanel.Location = New-Object System.Drawing.Point(320, 320)
$actionsPanel.Size = New-Object System.Drawing.Size(506, 38)
$actionsPanel.Anchor = 'Top, Right'
$actionsPanel.FlowDirection = 'LeftToRight'
$actionsPanel.WrapContents = $false
$actionsPanel.AutoSize = $false
$actionsPanel.Margin = New-Object System.Windows.Forms.Padding(0)
$actionsPanel.Padding = New-Object System.Windows.Forms.Padding(0)
$actionsPanel.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 250)
$contentPanel.Controls.Add($actionsPanel)

$savedCount = New-Object System.Windows.Forms.Label
$savedCount.Location = New-Object System.Drawing.Point(14, 24)
$savedCount.Size = New-Object System.Drawing.Size(300, 24)
$savedCount.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11, [System.Drawing.FontStyle]::Bold)
$savedCount.ForeColor = [System.Drawing.Color]::FromArgb(35, 76, 57)
$savedCount.Visible = $false
$contentPanel.Controls.Add($savedCount)

$repoLabel = New-Object System.Windows.Forms.Label
$repoLabel.Text = 'Repo folder'
$repoLabel.Location = New-Object System.Drawing.Point(14, 40)
$repoLabel.Size = New-Object System.Drawing.Size(100, 20)
$contentPanel.Controls.Add($repoLabel)

$repoText = New-Object System.Windows.Forms.TextBox
$repoText.Size = New-Object System.Drawing.Size(652, 30)
$repoText.Text = if ($InitialRepoPath) { $InitialRepoPath } else { (Get-Location).Path }
Set-FieldStyle -Control $repoText

$repoTextShell = New-InputShell -X 14 -Y 64 -Width 620 -Height 34 -Anchor 'Top, Left, Right'
$contentPanel.Controls.Add($repoTextShell)
Put-ControlInInputShell -Shell $repoTextShell -Control $repoText

$browseButton = New-Object GitZillaButton
$browseButton.Text = 'Browse'
$browseButton.Location = New-Object System.Drawing.Point(650, 62)
$browseButton.Size = New-Object System.Drawing.Size(128, 34)
$browseButton.Anchor = 'Top, Right'
Set-ButtonStyle -Button $browseButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))
$contentPanel.Controls.Add($browseButton)

$repoHint = New-Object System.Windows.Forms.Label
$repoHint.Text = 'Choose the repo, then choose the FTP credentials you want GitZilla to use.'
$repoHint.Location = New-Object System.Drawing.Point(14, 112)
$repoHint.Size = New-Object System.Drawing.Size(520, 22)
$repoHint.Anchor = 'Top, Left'
$repoHint.ForeColor = [System.Drawing.Color]::FromArgb(93, 103, 96)
$repoHint.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$contentPanel.Controls.Add($repoHint)

$advancedToggle = New-Object System.Windows.Forms.LinkLabel
$advancedToggle.Text = Get-AdvancedToggleText -Expanded $false
$advancedToggle.Location = New-Object System.Drawing.Point(14, 138)
$advancedToggle.Size = New-Object System.Drawing.Size(176, 22)
$advancedToggle.LinkColor = [System.Drawing.Color]::FromArgb(35, 107, 73)
$advancedToggle.ActiveLinkColor = [System.Drawing.Color]::FromArgb(22, 49, 37)
$advancedToggle.VisitedLinkColor = [System.Drawing.Color]::FromArgb(35, 107, 73)
$advancedToggle.LinkBehavior = [System.Windows.Forms.LinkBehavior]::NeverUnderline
$advancedToggle.Font = New-Object System.Drawing.Font('Segoe UI Symbol', 9.5, [System.Drawing.FontStyle]::Bold)
$contentPanel.Controls.Add($advancedToggle)

$advancedPanel = New-Object System.Windows.Forms.Panel
$advancedPanel.Location = New-Object System.Drawing.Point(14, 164)
$advancedPanel.Size = New-Object System.Drawing.Size(760, 88)
$advancedPanel.Anchor = 'Top, Left, Right'
$advancedPanel.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 250)
$contentPanel.Controls.Add($advancedPanel)

$advancedLocalRootLabel = New-Object System.Windows.Forms.Label
$advancedLocalRootLabel.Text = 'Local Root Override'
$advancedLocalRootLabel.Location = New-Object System.Drawing.Point(0, 0)
$advancedLocalRootLabel.Size = New-Object System.Drawing.Size(260, 20)
$advancedPanel.Controls.Add($advancedLocalRootLabel)

$advancedLocalRootText = New-Object System.Windows.Forms.TextBox
$advancedLocalRootText.Location = New-Object System.Drawing.Point(0, 24)
$advancedLocalRootText.Size = New-Object System.Drawing.Size(260, 30)
Set-FieldStyle -Control $advancedLocalRootText
$advancedPanel.Controls.Add($advancedLocalRootText)
Set-PlaceholderText -Control $advancedLocalRootText -Text 'Example: internal'

$advancedLocalRootHint = New-Object System.Windows.Forms.Label
$advancedLocalRootHint.Text = 'Use when the app lives inside a repo subfolder.'
$advancedLocalRootHint.Location = New-Object System.Drawing.Point(0, 60)
$advancedLocalRootHint.Size = New-Object System.Drawing.Size(260, 24)
$advancedLocalRootHint.ForeColor = [System.Drawing.Color]::FromArgb(112, 121, 115)
$advancedLocalRootHint.Font = New-Object System.Drawing.Font('Segoe UI', 7.8)
$advancedPanel.Controls.Add($advancedLocalRootHint)

$advancedRemotePathLabel = New-Object System.Windows.Forms.Label
$advancedRemotePathLabel.Text = 'Server Root Override'
$advancedRemotePathLabel.Location = New-Object System.Drawing.Point(298, 0)
$advancedRemotePathLabel.Size = New-Object System.Drawing.Size(260, 20)
$advancedPanel.Controls.Add($advancedRemotePathLabel)

$advancedRemotePathText = New-Object System.Windows.Forms.TextBox
$advancedRemotePathText.Location = New-Object System.Drawing.Point(298, 24)
$advancedRemotePathText.Size = New-Object System.Drawing.Size(260, 30)
Set-FieldStyle -Control $advancedRemotePathText
$advancedPanel.Controls.Add($advancedRemotePathText)
Set-PlaceholderText -Control $advancedRemotePathText -Text 'Example: /public_html'

$advancedRemotePathHint = New-Object System.Windows.Forms.Label
$advancedRemotePathHint.Text = 'Override the FTP destination base folder.'
$advancedRemotePathHint.Location = New-Object System.Drawing.Point(298, 60)
$advancedRemotePathHint.Size = New-Object System.Drawing.Size(260, 24)
$advancedRemotePathHint.ForeColor = [System.Drawing.Color]::FromArgb(112, 121, 115)
$advancedRemotePathHint.Font = New-Object System.Drawing.Font('Segoe UI', 7.8)
$advancedPanel.Controls.Add($advancedRemotePathHint)

$advancedExtraPathsLabel = New-Object System.Windows.Forms.Label
$advancedExtraPathsLabel.Text = 'Additional Paths'
$advancedExtraPathsLabel.Location = New-Object System.Drawing.Point(596, 0)
$advancedExtraPathsLabel.Size = New-Object System.Drawing.Size(260, 20)
$advancedPanel.Controls.Add($advancedExtraPathsLabel)

$advancedExtraPathsText = New-Object System.Windows.Forms.TextBox
$advancedExtraPathsText.Location = New-Object System.Drawing.Point(596, 24)
$advancedExtraPathsText.Size = New-Object System.Drawing.Size(260, 30)
$advancedExtraPathsText.Anchor = 'Top, Left, Right'
Set-FieldStyle -Control $advancedExtraPathsText
$advancedPanel.Controls.Add($advancedExtraPathsText)
Set-PlaceholderText -Control $advancedExtraPathsText -Text 'Example: dist, public\\generated\\app.css'

$advancedExtraPathsHint = New-Object System.Windows.Forms.Label
$advancedExtraPathsHint.Text = 'Optional extra files or folders to always include.'
$advancedExtraPathsHint.Location = New-Object System.Drawing.Point(596, 60)
$advancedExtraPathsHint.Size = New-Object System.Drawing.Size(260, 24)
$advancedExtraPathsHint.Anchor = 'Top, Left, Right'
$advancedExtraPathsHint.ForeColor = [System.Drawing.Color]::FromArgb(112, 121, 115)
$advancedExtraPathsHint.Font = New-Object System.Drawing.Font('Segoe UI', 7.8)
$advancedPanel.Controls.Add($advancedExtraPathsHint)

$allowRemoteDeletesCheck = New-Object System.Windows.Forms.CheckBox
$allowRemoteDeletesCheck.Text = 'Allow deletes'
$allowRemoteDeletesCheck.Location = New-Object System.Drawing.Point(0, 96)
$allowRemoteDeletesCheck.Size = New-Object System.Drawing.Size(140, 22)
$allowRemoteDeletesCheck.Anchor = 'Top, Left'
$allowRemoteDeletesCheck.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$allowRemoteDeletesCheck.ForeColor = [System.Drawing.Color]::FromArgb(22, 49, 37)
$advancedPanel.Controls.Add($allowRemoteDeletesCheck)

$allowRemoteDeletesHint = New-Object System.Windows.Forms.Label
$allowRemoteDeletesHint.Text = 'If enabled, GitZilla may remove matching remote files and folders left empty, after confirmation.'
$allowRemoteDeletesHint.Location = New-Object System.Drawing.Point(24, 118)
$allowRemoteDeletesHint.Size = New-Object System.Drawing.Size(760, 24)
$allowRemoteDeletesHint.Anchor = 'Top, Left, Right'
$allowRemoteDeletesHint.ForeColor = [System.Drawing.Color]::FromArgb(93, 103, 96)
$allowRemoteDeletesHint.Font = New-Object System.Drawing.Font('Segoe UI', 8.25)
$advancedPanel.Controls.Add($allowRemoteDeletesHint)

$updateAdvancedLayout = {
    $gap = 20
    $availableWidth = [Math]::Max(540, $advancedPanel.ClientSize.Width)
    $columnWidth = [Math]::Floor(($availableWidth - ($gap * 2)) / 3)
    if ($columnWidth -lt 150) {
        $columnWidth = 150
    }

    $x1 = 0
    $x2 = $columnWidth + $gap
    $x3 = ($columnWidth * 2) + ($gap * 2)

    $advancedLocalRootLabel.Location = New-Object System.Drawing.Point($x1, 0)
    $advancedLocalRootLabel.Size = New-Object System.Drawing.Size($columnWidth, 20)
    $advancedLocalRootText.Location = New-Object System.Drawing.Point($x1, 24)
    $advancedLocalRootText.Size = New-Object System.Drawing.Size($columnWidth, 30)
    $advancedLocalRootHint.Location = New-Object System.Drawing.Point($x1, 60)
    $advancedLocalRootHint.Size = New-Object System.Drawing.Size($columnWidth, 24)

    $advancedRemotePathLabel.Location = New-Object System.Drawing.Point($x2, 0)
    $advancedRemotePathLabel.Size = New-Object System.Drawing.Size($columnWidth, 20)
    $advancedRemotePathText.Location = New-Object System.Drawing.Point($x2, 24)
    $advancedRemotePathText.Size = New-Object System.Drawing.Size($columnWidth, 30)
    $advancedRemotePathHint.Location = New-Object System.Drawing.Point($x2, 60)
    $advancedRemotePathHint.Size = New-Object System.Drawing.Size($columnWidth, 24)

    $advancedExtraPathsLabel.Location = New-Object System.Drawing.Point($x3, 0)
    $advancedExtraPathsLabel.Size = New-Object System.Drawing.Size($columnWidth, 20)
    $advancedExtraPathsText.Location = New-Object System.Drawing.Point($x3, 24)
    $advancedExtraPathsText.Size = New-Object System.Drawing.Size($columnWidth, 30)
    $advancedExtraPathsHint.Location = New-Object System.Drawing.Point($x3, 60)
    $advancedExtraPathsHint.Size = New-Object System.Drawing.Size($columnWidth, 24)

    $allowRemoteDeletesCheck.Location = New-Object System.Drawing.Point(0, 98)
    $allowRemoteDeletesCheck.Size = New-Object System.Drawing.Size([Math]::Max(160, $columnWidth), 22)
    $allowRemoteDeletesHint.Location = New-Object System.Drawing.Point(24, 120)
    $allowRemoteDeletesHint.Size = New-Object System.Drawing.Size([Math]::Max(420, $advancedPanel.ClientSize.Width - 24), 24)
}
$advancedPanel.Add_Resize($updateAdvancedLayout)
& $updateAdvancedLayout

$ftpLabel = New-Object System.Windows.Forms.Label
$ftpLabel.Text = 'FTP Credentials'
$ftpLabel.Location = New-Object System.Drawing.Point(14, 256)
$ftpLabel.Size = New-Object System.Drawing.Size(260, 20)
$ftpLabel.Visible = $false
$contentPanel.Controls.Add($ftpLabel)

$showCurrentFtpButton = New-Object GitZillaButton
$showCurrentFtpButton.Text = 'Show Current FTP'
$showCurrentFtpButton.Size = New-Object System.Drawing.Size(152, 34)
$showCurrentFtpButton.Visible = $false
Set-ButtonStyle -Button $showCurrentFtpButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))
$showCurrentFtpButton.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)

$deleteSavedFtpButton = New-Object GitZillaButton
$deleteSavedFtpButton.Text = 'Delete Saved FTP'
$deleteSavedFtpButton.Size = New-Object System.Drawing.Size(146, 34)
$deleteSavedFtpButton.Visible = $false
Set-ButtonStyle -Button $deleteSavedFtpButton -BackColor ([System.Drawing.Color]::FromArgb(248, 234, 231)) -ForeColor ([System.Drawing.Color]::FromArgb(122, 44, 32))
$deleteSavedFtpButton.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)

$refreshButton.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)
$importButton.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)
Set-ButtonStyle -Button $showCurrentFtpButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))

$savedCombo = New-Object GitZillaComboBox
$savedCombo.Size = New-Object System.Drawing.Size(836, 30)
$savedCombo.DropDownStyle = 'DropDownList'
Set-FieldStyle -Control $savedCombo
Set-ComboBoxDrawStyle -ComboBox $savedCombo

$savedComboShell = New-InputShell -X 14 -Y 280 -Width 812 -Height 34 -Anchor 'Top, Left, Right'
$savedComboShell.BackColor = [System.Drawing.Color]::FromArgb(203, 214, 207)
$contentPanel.Controls.Add($savedComboShell)
Put-ControlInInputShell -Shell $savedComboShell -Control $savedCombo
$savedComboShell.Visible = $false
$savedCombo.Visible = $false

$selectedTargetsLabel = New-Object System.Windows.Forms.Label
$selectedTargetsLabel.Text = 'Matched FTP targets'
$selectedTargetsLabel.Location = New-Object System.Drawing.Point(14, 282)
$selectedTargetsLabel.Size = New-Object System.Drawing.Size(180, 20)
$contentPanel.Controls.Add($selectedTargetsLabel)

$addTargetRowButton = New-Object GitZillaButton
$addTargetRowButton.Text = 'Add Row'
$addTargetRowButton.Location = New-Object System.Drawing.Point(204, 278)
$addTargetRowButton.Size = New-Object System.Drawing.Size(100, 30)
$addTargetRowButton.Anchor = 'Top, Right'
Set-ButtonStyle -Button $addTargetRowButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))
$contentPanel.Controls.Add($addTargetRowButton)

$targetRowsPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$targetRowsPanel.Location = New-Object System.Drawing.Point(14, 316)
$targetRowsPanel.Size = New-Object System.Drawing.Size(812, 118)
$targetRowsPanel.Anchor = 'Top, Left, Right'
$targetRowsPanel.FlowDirection = 'TopDown'
$targetRowsPanel.WrapContents = $false
$targetRowsPanel.AutoScroll = $true
$targetRowsPanel.BackColor = [System.Drawing.Color]::White
$targetRowsPanel.BorderStyle = 'FixedSingle'
$targetRowsPanel.Padding = New-Object System.Windows.Forms.Padding(8, 8, 8, 8)
$contentPanel.Controls.Add($targetRowsPanel)

$matchedTargetsHint = New-Object System.Windows.Forms.Label
$matchedTargetsHint.Text = 'Pick which matched FTP credentials should be active for this repo.'
$matchedTargetsHint.Location = New-Object System.Drawing.Point(14, 440)
$matchedTargetsHint.Size = New-Object System.Drawing.Size(640, 18)
$matchedTargetsHint.ForeColor = [System.Drawing.Color]::FromArgb(93, 103, 96)
$matchedTargetsHint.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$contentPanel.Controls.Add($matchedTargetsHint)

$manualPanel = New-Object System.Windows.Forms.Panel
$manualPanel.Location = New-Object System.Drawing.Point(14, 470)
$manualPanel.Size = New-Object System.Drawing.Size(812, 74)
$manualPanel.Anchor = 'Top, Left, Right'
$manualPanel.BackColor = [System.Drawing.Color]::White
$contentPanel.Controls.Add($manualPanel)

$manualHostLabel = New-Object System.Windows.Forms.Label
$manualHostLabel.Text = 'Host'
$manualHostLabel.Location = New-Object System.Drawing.Point(0, 0)
$manualHostLabel.Size = New-Object System.Drawing.Size(60, 20)
$manualPanel.Controls.Add($manualHostLabel)

$manualHostText = New-Object System.Windows.Forms.TextBox
$manualHostText.Size = New-Object System.Drawing.Size(150, 30)
Set-FieldStyle -Control $manualHostText
$manualHostShell = New-InputShell -X 0 -Y 24 -Width 170 -Height 34
$manualPanel.Controls.Add($manualHostShell)
Put-ControlInInputShell -Shell $manualHostShell -Control $manualHostText

$manualProtocolLabel = New-Object System.Windows.Forms.Label
$manualProtocolLabel.Text = 'Protocol'
$manualProtocolLabel.Location = New-Object System.Drawing.Point(184, 0)
$manualProtocolLabel.Size = New-Object System.Drawing.Size(70, 20)
$manualPanel.Controls.Add($manualProtocolLabel)

$manualProtocolCombo = New-Object GitZillaComboBox
$manualProtocolCombo.Size = New-Object System.Drawing.Size(70, 30)
$manualProtocolCombo.DropDownStyle = 'DropDownList'
[void]$manualProtocolCombo.Items.Add('ftp')
[void]$manualProtocolCombo.Items.Add('sftp')
Set-FieldStyle -Control $manualProtocolCombo
Set-ComboBoxDrawStyle -ComboBox $manualProtocolCombo
$manualProtocolShell = New-InputShell -X 184 -Y 24 -Width 90 -Height 34
$manualPanel.Controls.Add($manualProtocolShell)
Put-ControlInInputShell -Shell $manualProtocolShell -Control $manualProtocolCombo

$manualPortLabel = New-Object System.Windows.Forms.Label
$manualPortLabel.Text = 'Port'
$manualPortLabel.Location = New-Object System.Drawing.Point(288, 0)
$manualPortLabel.Size = New-Object System.Drawing.Size(50, 20)
$manualPanel.Controls.Add($manualPortLabel)

$manualPortText = New-Object System.Windows.Forms.TextBox
$manualPortText.Size = New-Object System.Drawing.Size(48, 30)
$manualPortText.Text = '21'
Set-FieldStyle -Control $manualPortText
$manualPortShell = New-InputShell -X 288 -Y 24 -Width 68 -Height 34
$manualPanel.Controls.Add($manualPortShell)
Put-ControlInInputShell -Shell $manualPortShell -Control $manualPortText

$manualRemoteLabel = New-Object System.Windows.Forms.Label
$manualRemoteLabel.Text = 'Remote path'
$manualRemoteLabel.Location = New-Object System.Drawing.Point(370, 0)
$manualRemoteLabel.Size = New-Object System.Drawing.Size(100, 20)
$manualPanel.Controls.Add($manualRemoteLabel)

$manualRemoteText = New-Object System.Windows.Forms.TextBox
$manualRemoteText.Size = New-Object System.Drawing.Size(130, 30)
$manualRemoteText.Text = '/public_html'
Set-FieldStyle -Control $manualRemoteText
$manualRemoteShell = New-InputShell -X 370 -Y 24 -Width 150 -Height 34
$manualPanel.Controls.Add($manualRemoteShell)
Put-ControlInInputShell -Shell $manualRemoteShell -Control $manualRemoteText

$manualUserLabel = New-Object System.Windows.Forms.Label
$manualUserLabel.Text = 'Username'
$manualUserLabel.Location = New-Object System.Drawing.Point(534, 0)
$manualUserLabel.Size = New-Object System.Drawing.Size(80, 20)
$manualPanel.Controls.Add($manualUserLabel)

$manualUserText = New-Object System.Windows.Forms.TextBox
$manualUserText.Size = New-Object System.Drawing.Size(134, 30)
Set-FieldStyle -Control $manualUserText
$manualUserShell = New-InputShell -X 534 -Y 24 -Width 154 -Height 34
$manualPanel.Controls.Add($manualUserShell)
Put-ControlInInputShell -Shell $manualUserShell -Control $manualUserText

$manualPasswordLabel = New-Object System.Windows.Forms.Label
$manualPasswordLabel.Text = 'Password'
$manualPasswordLabel.Location = New-Object System.Drawing.Point(702, 0)
$manualPasswordLabel.Size = New-Object System.Drawing.Size(70, 20)
$manualPanel.Controls.Add($manualPasswordLabel)

$manualPasswordText = New-Object System.Windows.Forms.TextBox
$manualPasswordText.Size = New-Object System.Drawing.Size(134, 30)
$manualPasswordText.UseSystemPasswordChar = $true
Set-FieldStyle -Control $manualPasswordText
$manualPasswordShell = New-InputShell -X 702 -Y 24 -Width 154 -Height 34
$manualPanel.Controls.Add($manualPasswordShell)
Put-ControlInInputShell -Shell $manualPasswordShell -Control $manualPasswordText

$outputTitle = New-Object System.Windows.Forms.Label
$outputTitle.Text = 'Log:'
$outputTitle.Location = New-Object System.Drawing.Point(14, 376)
$outputTitle.Size = New-Object System.Drawing.Size(100, 20)
$outputTitle.Anchor = 'Left, Bottom'
$outputTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 10.5, [System.Drawing.FontStyle]::Bold)
$outputTitle.ForeColor = [System.Drawing.Color]::FromArgb(22, 49, 37)
$contentPanel.Controls.Add($outputTitle)

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = 'Ready.'
$statusLabel.Location = New-Object System.Drawing.Point(128, 410)
$statusLabel.Size = New-Object System.Drawing.Size(470, 20)
$statusLabel.Anchor = 'Left, Right, Bottom'
$statusLabel.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
$contentPanel.Controls.Add($statusLabel)

$footerInstallButton = New-Object GitZillaButton
$footerInstallButton.Text = 'Save Repo Setup'
$footerInstallButton.Location = New-Object System.Drawing.Point(372, 322)
$footerInstallButton.Size = New-Object System.Drawing.Size(178, 34)
$footerInstallButton.Anchor = 'Top, Right'
Set-ButtonStyle -Button $footerInstallButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))
$footerInstallButton.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5, [System.Drawing.FontStyle]::Bold)
$footerInstallButton.CornerRadius = 14
$footerInstallButton.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)

$footerDryRunButton = New-Object GitZillaButton
$footerDryRunButton.Text = 'Dry Run'
$footerDryRunButton.Location = New-Object System.Drawing.Point(560, 322)
$footerDryRunButton.Size = New-Object System.Drawing.Size(120, 34)
$footerDryRunButton.Anchor = 'Top, Right'
Set-ButtonStyle -Button $footerDryRunButton -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))
$footerDryRunButton.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9.5, [System.Drawing.FontStyle]::Bold)
$footerDryRunButton.CornerRadius = 14
$footerDryRunButton.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)
$footerDryRunButton.Visible = $false

$footerDeployButton = New-Object GitZillaButton
$footerDeployButton.Text = 'Deploy'
$footerDeployButton.Location = New-Object System.Drawing.Point(690, 322)
$footerDeployButton.Size = New-Object System.Drawing.Size(136, 34)
$footerDeployButton.Anchor = 'Top, Right'
Set-ButtonStyle -Button $footerDeployButton -BackColor ([System.Drawing.Color]::FromArgb(18, 128, 78)) -ForeColor ([System.Drawing.Color]::White)
$footerDeployButton.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 10, [System.Drawing.FontStyle]::Bold)
$footerDeployButton.CornerRadius = 14
$footerDeployButton.Margin = New-Object System.Windows.Forms.Padding(0)
$footerDeployButton.Visible = $false

$actionsPanel.Controls.Add($showCurrentFtpButton)
$actionsPanel.Controls.Add($deleteSavedFtpButton)
$actionsPanel.Controls.Add($refreshButton)
$actionsPanel.Controls.Add($importButton)
$actionsPanel.Controls.Add($footerInstallButton)
$actionsPanel.Controls.Add($footerDryRunButton)
$actionsPanel.Controls.Add($footerDeployButton)

$logText = New-Object System.Windows.Forms.TextBox
$logText.Location = New-Object System.Drawing.Point(14, 402)
$logText.Size = New-Object System.Drawing.Size(812, 56)
$logText.Anchor = 'Left, Right, Bottom'
$logText.Multiline = $true
$logText.ScrollBars = 'Vertical'
$logText.ReadOnly = $true
$logText.BackColor = [System.Drawing.Color]::FromArgb(246, 247, 245)
$logText.BorderStyle = 'None'
$logText.Font = New-Object System.Drawing.Font('Consolas', 9)
$contentPanel.Controls.Add($logText)

$footerPanel = New-Object System.Windows.Forms.Panel
$footerPanel.Location = New-Object System.Drawing.Point(8, 632)
$footerPanel.Size = New-Object System.Drawing.Size(788, 40)
$footerPanel.Anchor = 'Left, Right, Bottom'
$footerPanel.BackColor = [System.Drawing.Color]::Transparent
$form.Controls.Add($footerPanel)

$updateWindowLayout = {
    $clientWidth = Get-IntValue -Value $form.ClientSize.Width -DefaultValue $form.Width
    $clientHeight = Get-IntValue -Value $form.ClientSize.Height -DefaultValue $form.Height
    $contentWidth = [int][Math]::Max(760, ($clientWidth - 16))
    $contentHeight = [int][Math]::Max(520, ($clientHeight - 174))
    $footerTop = [int][Math]::Max(0, ($clientHeight - 48))
    $browseLeft = [int][Math]::Max(14, ($contentWidth - $browseButton.Width - 28))
    $repoShellWidth = [int][Math]::Max(360, ($browseLeft - 14))
    $advancedWidth = [int][Math]::Max(520, ($contentWidth - 28))

    $header.Width = $clientWidth
    $contentPanel.Size = [System.Drawing.Size]::new($contentWidth, $contentHeight)
    $footerPanel.Location = [System.Drawing.Point]::new(8, $footerTop)
    $footerPanel.Size = [System.Drawing.Size]::new($contentWidth, 40)

    $browseButton.Location = [System.Drawing.Point]::new($browseLeft, 62)
    $repoTextShell.Size = [System.Drawing.Size]::new($repoShellWidth, 34)
    $advancedPanel.Size = [System.Drawing.Size]::new($advancedWidth, 146)
}
$form.Add_Resize($updateWindowLayout)

$updateSetupLayout = {
    $contentWidth = Get-IntValue -Value $contentPanel.ClientSize.Width -DefaultValue $contentPanel.Width
    $availableActionsWidth = [Math]::Max(434, $contentWidth - 28)
    $installWidth = 188
    $importWidth = 148
    $refreshWidth = 94
    $hasRepo = -not [string]::IsNullOrWhiteSpace($repoText.Text.Trim())
    $refreshButton.Visible = $true
    $importButton.Visible = $true

    if ($availableActionsWidth -lt ($installWidth + $importWidth + $refreshWidth)) {
        $refreshButton.Visible = $false
    }

    if ($availableActionsWidth -lt ($installWidth + $importWidth)) {
        $importButton.Visible = $false
    }

    $actionsWidth = $installWidth
    if ($importButton.Visible) { $actionsWidth += $importWidth }
    if ($refreshButton.Visible) { $actionsWidth += $refreshWidth }

    $actionsPanel.Size = New-Object System.Drawing.Size($actionsWidth, 38)
    $actionsPanel.Location = New-Object System.Drawing.Point([Math]::Max(14, $contentWidth - $actionsWidth - 14), 278)
    $footerInstallButton.Visible = $hasRepo
    $footerDryRunButton.Visible = $false
    $footerDeployButton.Visible = $false

    # Keep this beside the section heading.  The setup action panel occupies the
    # right side of this row, so anchoring Add Row there hides it underneath.
    $addTargetRowButton.Location = New-Object System.Drawing.Point(204, 278)
    # Give each FTP target a full row.  The panel expands through three targets
    # and then scrolls, keeping the setup controls usable on smaller windows.
    $targetRowCount = $targetRowsPanel.Controls.Count
    $targetRowsHeight = [Math]::Max(118, [Math]::Min(256, (16 + ($targetRowCount * 80))))
    $targetRowsPanel.Size = New-Object System.Drawing.Size([Math]::Max(520, $contentWidth - 28), $targetRowsHeight)
    $matchedTargetsHint.Size = New-Object System.Drawing.Size([Math]::Max(420, $contentWidth - 28), 18)
    $matchedTargetsHint.Location = New-Object System.Drawing.Point(14, (316 + $targetRowsHeight + 6))

    $manualPanelTop = 316 + $targetRowsHeight + 36
    $manualPanel.Location = New-Object System.Drawing.Point(14, $manualPanelTop)
    $manualPanel.Size = New-Object System.Drawing.Size([Math]::Max(520, $contentWidth - 28), 74)

    $availableRowWidth = [Math]::Max(460, $targetRowsPanel.ClientSize.Width - 24)
    foreach ($row in @($targetRowsPanel.Controls)) {
        Update-TargetRowLayout -RowPanel $row -AvailableWidth $availableRowWidth
    }

    if ($manualPanel.Visible) {
        $outputTop = $manualPanelTop + 90
        $outputTitle.Location = New-Object System.Drawing.Point(14, $outputTop)
        $statusLabel.Location = New-Object System.Drawing.Point(128, $outputTop)
        $statusLabel.Size = New-Object System.Drawing.Size([Math]::Max(240, $contentWidth - 142), 20)
        $logText.Location = New-Object System.Drawing.Point(14, ($outputTop + 26))
        $logText.Size = New-Object System.Drawing.Size([Math]::Max(520, $contentWidth - 28), 108)
    }
    else {
        $outputTop = $manualPanelTop + 16
        $outputTitle.Location = New-Object System.Drawing.Point(14, $outputTop)
        $statusLabel.Location = New-Object System.Drawing.Point(128, $outputTop)
        $statusLabel.Size = New-Object System.Drawing.Size([Math]::Max(240, $contentWidth - 142), 20)
        $logText.Location = New-Object System.Drawing.Point(14, ($outputTop + 26))
        $logText.Size = New-Object System.Drawing.Size([Math]::Max(520, $contentWidth - 28), 112)
    }
}
$contentPanel.Add_Resize($updateSetupLayout)

$updateHeaderLayout = {
    $aboutButton.Location = New-Object System.Drawing.Point([Math]::Max(24, $header.ClientSize.Width - $aboutButton.Width - 30), 20)
}
$header.Add_Resize($updateHeaderLayout)

$positionAboutCard = {
    $cardWidth = [Math]::Min($aboutOverlay.ClientSize.Width, [Math]::Max(640, $aboutOverlay.ClientSize.Width - 80))
    $cardHeight = [Math]::Min($aboutOverlay.ClientSize.Height, [Math]::Max(460, $aboutOverlay.ClientSize.Height - 80))
    $aboutCard.Size = New-Object System.Drawing.Size($cardWidth, $cardHeight)
    $aboutCard.Location = New-Object System.Drawing.Point(
        [Math]::Max(0, [int](($aboutOverlay.ClientSize.Width - $cardWidth) / 2)),
        [Math]::Max(0, [int](($aboutOverlay.ClientSize.Height - $cardHeight) / 2))
    )
}

$updateAboutLayout = {
    $bodyWidth = [Math]::Max(560, $aboutBody.ClientSize.Width)
    $aboutTagline.Size = New-Object System.Drawing.Size($bodyWidth, 46)
    $aboutMetaPanel.Size = New-Object System.Drawing.Size($bodyWidth, 76)
    $aboutStudioPanel.Size = New-Object System.Drawing.Size($bodyWidth, 144)
    $aboutCliPanel.Size = New-Object System.Drawing.Size($bodyWidth, 168)
    $aboutFooter.Size = New-Object System.Drawing.Size($bodyWidth, 34)
}

if ($script:hardcodeLogoPath) {
    $hardcodeLogo = New-Object System.Windows.Forms.PictureBox
    $hardcodeLogo.Location = New-Object System.Drawing.Point(0, 4)
    $hardcodeLogo.Size = New-Object System.Drawing.Size(28, 28)
    $hardcodeLogo.SizeMode = 'Zoom'
    $hardcodeLogo.Image = [System.Drawing.Image]::FromFile($script:hardcodeLogoPath)
    $hardcodeLogo.Cursor = 'Hand'
    $hardcodeLogo.Add_Click({ Start-Process 'https://hardcode-studios.com' })
    $footerPanel.Controls.Add($hardcodeLogo)
}

$footerMadeBy = New-Object System.Windows.Forms.Label
$footerMadeBy.Text = 'Made by'
$footerMadeBy.Location = New-Object System.Drawing.Point(38, 9)
$footerMadeBy.Size = New-Object System.Drawing.Size(52, 18)
$footerMadeBy.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
$footerMadeBy.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$footerPanel.Controls.Add($footerMadeBy)

$footerBrand = New-Object System.Windows.Forms.LinkLabel
$footerBrand.Text = 'Hardcode Studios'
$footerBrand.Location = New-Object System.Drawing.Point(92, 8)
$footerBrand.Size = New-Object System.Drawing.Size(120, 20)
$footerBrand.LinkColor = [System.Drawing.Color]::FromArgb(35, 107, 73)
$footerBrand.ActiveLinkColor = [System.Drawing.Color]::FromArgb(22, 49, 37)
$footerBrand.VisitedLinkColor = [System.Drawing.Color]::FromArgb(35, 107, 73)
$footerBrand.LinkBehavior = [System.Windows.Forms.LinkBehavior]::NeverUnderline
$footerBrand.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 8.5, [System.Drawing.FontStyle]::Bold)
$footerBrand.Add_Click({ Start-Process 'https://hardcode-studios.com' })
$footerPanel.Controls.Add($footerBrand)

$footerMeta = New-Object System.Windows.Forms.Label
$footerMeta.Text = ("{0}   v{1}" -f $script:appYear, $script:appVersion)
$footerMeta.Location = New-Object System.Drawing.Point(216, 9)
$footerMeta.Size = New-Object System.Drawing.Size(120, 18)
$footerMeta.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
$footerMeta.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$footerPanel.Controls.Add($footerMeta)

$toolTip.SetToolTip($advancedToggle, 'Optional overrides for repos that need a different local root, remote folder, or extra always-uploaded paths.')
$toolTip.SetToolTip($advancedLocalRootLabel, 'Optional repo subfolder to treat as the deploy root.')
$toolTip.SetToolTip($advancedLocalRootText, 'Example: internal')
$toolTip.SetToolTip($advancedRemotePathLabel, 'Optional FTP base folder override.')
$toolTip.SetToolTip($advancedRemotePathText, 'Example: /public_html')
$toolTip.SetToolTip($advancedExtraPathsLabel, 'Optional extra files or folders to always include.')
$toolTip.SetToolTip($advancedExtraPathsText, 'Example: dist, public\\generated\\app.css')
$toolTip.SetToolTip($allowRemoteDeletesCheck, 'If enabled, GitZilla can remove matching remote files and folders left empty, but it will show a confirmation dialog listing the files before deletion.')
$toolTip.SetToolTip($titleLogo, 'GitZilla')
$toolTip.SetToolTip($browseButton, 'Pick the local Git repository folder you want GitZilla to install into.')
$toolTip.SetToolTip($aboutButton, 'Open information about GitZilla and Hardcode Studios.')
$toolTip.SetToolTip($refreshButton, 'Reload the saved FTP entries from your GitZilla config file.')
$toolTip.SetToolTip($importButton, 'Import FTP sites from a FileZilla XML export into GitZilla.')
$toolTip.SetToolTip($showCurrentFtpButton, 'Show the FTP settings currently linked to this repo.')
$toolTip.SetToolTip($footerInstallButton, 'Save the selected FTP settings for this repo without deploying anything.')
$toolTip.SetToolTip($footerDryRunButton, 'Preview which staged files GitZilla would upload, without changing the server.')
$toolTip.SetToolTip($footerDeployButton, 'Upload the currently staged files for this repo to the configured server now.')

$xmlDialog = New-Object System.Windows.Forms.OpenFileDialog
$xmlDialog.Filter = 'FileZilla XML (*.xml)|*.xml|All files (*.*)|*.*'
$xmlDialog.Title = 'Choose FileZilla XML Export'

$aboutOverlay = New-Object System.Windows.Forms.Panel
$aboutOverlay.Dock = 'Fill'
$aboutOverlay.BackColor = [System.Drawing.Color]::FromArgb(190, 10, 18, 14)
$aboutOverlay.Visible = $false
$form.Controls.Add($aboutOverlay)
$aboutOverlay.BringToFront()

$aboutCard = New-Object System.Windows.Forms.Panel
$aboutCard.Dock = 'Fill'
$aboutCard.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 250)
$aboutCard.BorderStyle = 'None'
$aboutOverlay.Controls.Add($aboutCard)

$aboutOverlay.Add_Resize($positionAboutCard)
& $positionAboutCard

$aboutHeader = New-Object System.Windows.Forms.Panel
$aboutHeader.Dock = 'Top'
$aboutHeader.Height = 98
$aboutHeader.BackColor = [System.Drawing.Color]::FromArgb(24, 39, 32)
$aboutCard.Controls.Add($aboutHeader)

$aboutHeaderAccent = New-Object System.Windows.Forms.Panel
$aboutHeaderAccent.Dock = 'Left'
$aboutHeaderAccent.Width = 6
$aboutHeaderAccent.BackColor = [System.Drawing.Color]::FromArgb(41, 232, 157)
$aboutHeader.Controls.Add($aboutHeaderAccent)

$aboutTitle = New-Object System.Windows.Forms.Label
$aboutTitle.Text = 'About GitZilla'
$aboutTitle.Location = New-Object System.Drawing.Point(24, 16)
$aboutTitle.Size = New-Object System.Drawing.Size(220, 30)
$aboutTitle.ForeColor = [System.Drawing.Color]::White
$aboutTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14, [System.Drawing.FontStyle]::Bold)
$aboutHeader.Controls.Add($aboutTitle)

$aboutHeaderCopy = New-Object System.Windows.Forms.Label
$aboutHeaderCopy.Text = 'Connect repos, reuse saved FTP credentials, and install Git-powered deployment in a few clicks.'
$aboutHeaderCopy.Location = New-Object System.Drawing.Point(24, 48)
$aboutHeaderCopy.Size = New-Object System.Drawing.Size(430, 34)
$aboutHeaderCopy.ForeColor = [System.Drawing.Color]::FromArgb(216, 231, 224)
$aboutHeaderCopy.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$aboutHeader.Controls.Add($aboutHeaderCopy)

$aboutClose = New-Object GitZillaButton
$aboutClose.Text = 'Close'
$aboutClose.Size = New-Object System.Drawing.Size(88, 32)
Set-ButtonStyle -Button $aboutClose -BackColor ([System.Drawing.Color]::FromArgb(234, 240, 236)) -ForeColor ([System.Drawing.Color]::FromArgb(22, 49, 37))
$toolTip.SetToolTip($aboutClose, 'Close the About window.')
$aboutHeader.Controls.Add($aboutClose)
$positionAboutClose = {
    $x = [Math]::Max(24, $aboutHeader.ClientSize.Width - $aboutClose.Width - 24)
    $aboutClose.Location = New-Object System.Drawing.Point($x, 18)
    $aboutClose.BringToFront()
}
$aboutHeader.Add_Resize($positionAboutClose)
& $positionAboutClose

$aboutBody = New-Object System.Windows.Forms.Panel
$aboutBody.Dock = 'Fill'
$aboutBody.Padding = New-Object System.Windows.Forms.Padding(40, 32, 40, 32)
$aboutBody.BackColor = [System.Drawing.Color]::FromArgb(252, 252, 250)
$aboutCard.Controls.Add($aboutBody)
$aboutBody.Add_Resize($updateAboutLayout)

$aboutGitZillaLogo = New-Object System.Windows.Forms.PictureBox
$aboutGitZillaLogo.Location = New-Object System.Drawing.Point(0, 0)
$aboutGitZillaLogo.Size = New-Object System.Drawing.Size(260, 42)
$aboutGitZillaLogo.SizeMode = 'Zoom'
if ($script:gitzillaWordmarkPath) {
    $aboutGitZillaLogo.Image = Get-TrimmedImage -Path $script:gitzillaWordmarkPath
}
$aboutBody.Controls.Add($aboutGitZillaLogo)

$aboutTagline = New-Object System.Windows.Forms.Label
$aboutTagline.Text = 'Git to FTP deployment helper for connecting repos and reusing saved FTP credentials.'
$aboutTagline.Location = New-Object System.Drawing.Point(0, 52)
$aboutTagline.Size = New-Object System.Drawing.Size(720, 46)
$aboutTagline.ForeColor = [System.Drawing.Color]::FromArgb(52, 67, 59)
$aboutTagline.Font = New-Object System.Drawing.Font('Segoe UI', 10.5)
$aboutBody.Controls.Add($aboutTagline)

$aboutMetaPanel = New-Object System.Windows.Forms.Panel
$aboutMetaPanel.Location = New-Object System.Drawing.Point(0, 118)
$aboutMetaPanel.Size = New-Object System.Drawing.Size(720, 76)
$aboutMetaPanel.BackColor = [System.Drawing.Color]::FromArgb(244, 247, 244)
$aboutBody.Controls.Add($aboutMetaPanel)

$aboutVersionLabel = New-Object System.Windows.Forms.Label
$aboutVersionLabel.Text = 'Version'
$aboutVersionLabel.Location = New-Object System.Drawing.Point(18, 14)
$aboutVersionLabel.Size = New-Object System.Drawing.Size(80, 18)
$aboutVersionLabel.ForeColor = [System.Drawing.Color]::FromArgb(100, 112, 105)
$aboutVersionLabel.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$aboutMetaPanel.Controls.Add($aboutVersionLabel)

$aboutVersionValue = New-Object System.Windows.Forms.Label
$aboutVersionValue.Text = $script:appVersion
$aboutVersionValue.Location = New-Object System.Drawing.Point(18, 32)
$aboutVersionValue.Size = New-Object System.Drawing.Size(140, 24)
$aboutVersionValue.ForeColor = [System.Drawing.Color]::FromArgb(24, 39, 32)
$aboutVersionValue.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11, [System.Drawing.FontStyle]::Bold)
$aboutMetaPanel.Controls.Add($aboutVersionValue)

$aboutYearLabel = New-Object System.Windows.Forms.Label
$aboutYearLabel.Text = 'Year'
$aboutYearLabel.Location = New-Object System.Drawing.Point(220, 14)
$aboutYearLabel.Size = New-Object System.Drawing.Size(60, 18)
$aboutYearLabel.ForeColor = [System.Drawing.Color]::FromArgb(100, 112, 105)
$aboutYearLabel.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$aboutMetaPanel.Controls.Add($aboutYearLabel)

$aboutYearValue = New-Object System.Windows.Forms.Label
$aboutYearValue.Text = [string]$script:appYear
$aboutYearValue.Location = New-Object System.Drawing.Point(220, 32)
$aboutYearValue.Size = New-Object System.Drawing.Size(100, 24)
$aboutYearValue.ForeColor = [System.Drawing.Color]::FromArgb(24, 39, 32)
$aboutYearValue.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11, [System.Drawing.FontStyle]::Bold)
$aboutMetaPanel.Controls.Add($aboutYearValue)

$aboutStorageLabel = New-Object System.Windows.Forms.Label
$aboutStorageLabel.Text = 'Storage'
$aboutStorageLabel.Location = New-Object System.Drawing.Point(472, 14)
$aboutStorageLabel.Size = New-Object System.Drawing.Size(60, 18)
$aboutStorageLabel.ForeColor = [System.Drawing.Color]::FromArgb(100, 112, 105)
$aboutStorageLabel.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
$aboutMetaPanel.Controls.Add($aboutStorageLabel)

$aboutStorageValue = New-Object System.Windows.Forms.Label
$aboutStorageValue.Text = 'Portable JSON'
$aboutStorageValue.Location = New-Object System.Drawing.Point(472, 32)
$aboutStorageValue.Size = New-Object System.Drawing.Size(140, 24)
$aboutStorageValue.ForeColor = [System.Drawing.Color]::FromArgb(24, 39, 32)
$aboutStorageValue.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11, [System.Drawing.FontStyle]::Bold)
$aboutMetaPanel.Controls.Add($aboutStorageValue)

$aboutStudioPanel = New-Object System.Windows.Forms.Panel
$aboutStudioPanel.Location = New-Object System.Drawing.Point(0, 220)
$aboutStudioPanel.Size = New-Object System.Drawing.Size(720, 144)
$aboutStudioPanel.BackColor = [System.Drawing.Color]::White
$aboutBody.Controls.Add($aboutStudioPanel)

$aboutHardcodeIcon = New-Object System.Windows.Forms.PictureBox
$aboutHardcodeIcon.Location = New-Object System.Drawing.Point(12, 18)
$aboutHardcodeIcon.Size = New-Object System.Drawing.Size(160, 96)
$aboutHardcodeIcon.SizeMode = 'Zoom'
$aboutHardcodeIcon.BackColor = [System.Drawing.Color]::White
if ($script:hardcodeLogoPath) {
    $aboutHardcodeIcon.Image = Get-TrimmedImage -Path $script:hardcodeLogoPath
}
$aboutHardcodeIcon.Cursor = 'Hand'
$aboutHardcodeIcon.Add_Click({ Start-Process 'https://hardcode-studios.com' })
$aboutStudioPanel.Controls.Add($aboutHardcodeIcon)

$aboutMadeBy = New-Object System.Windows.Forms.Label
$aboutMadeBy.Text = 'Made by'
$aboutMadeBy.Location = New-Object System.Drawing.Point(172, 28)
$aboutMadeBy.Size = New-Object System.Drawing.Size(80, 18)
$aboutMadeBy.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
$aboutMadeBy.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$aboutStudioPanel.Controls.Add($aboutMadeBy)

$aboutHardcodeLink = New-Object System.Windows.Forms.LinkLabel
$aboutHardcodeLink.Text = 'Hardcode Studios'
$aboutHardcodeLink.Location = New-Object System.Drawing.Point(172, 52)
$aboutHardcodeLink.Size = New-Object System.Drawing.Size(260, 28)
$aboutHardcodeLink.LinkColor = [System.Drawing.Color]::FromArgb(35, 107, 73)
$aboutHardcodeLink.ActiveLinkColor = [System.Drawing.Color]::FromArgb(22, 49, 37)
$aboutHardcodeLink.VisitedLinkColor = [System.Drawing.Color]::FromArgb(35, 107, 73)
$aboutHardcodeLink.LinkBehavior = [System.Windows.Forms.LinkBehavior]::NeverUnderline
$aboutHardcodeLink.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14, [System.Drawing.FontStyle]::Bold)
$aboutHardcodeLink.Add_Click({ Start-Process 'https://hardcode-studios.com' })
$aboutStudioPanel.Controls.Add($aboutHardcodeLink)

$aboutUrl = New-Object System.Windows.Forms.Label
$aboutUrl.Text = 'hardcode-studios.com'
$aboutUrl.Location = New-Object System.Drawing.Point(172, 88)
$aboutUrl.Size = New-Object System.Drawing.Size(220, 24)
$aboutUrl.ForeColor = [System.Drawing.Color]::FromArgb(35, 107, 73)
$aboutUrl.Font = New-Object System.Drawing.Font('Segoe UI', 10)
$aboutStudioPanel.Controls.Add($aboutUrl)

$aboutCliPanel = New-Object System.Windows.Forms.Panel
$aboutCliPanel.Location = New-Object System.Drawing.Point(0, 388)
$aboutCliPanel.Size = New-Object System.Drawing.Size(720, 168)
$aboutCliPanel.BackColor = [System.Drawing.Color]::FromArgb(244, 247, 244)
$aboutBody.Controls.Add($aboutCliPanel)

$aboutCliTitle = New-Object System.Windows.Forms.Label
$aboutCliTitle.Text = 'CLI Quick Start'
$aboutCliTitle.Location = New-Object System.Drawing.Point(18, 14)
$aboutCliTitle.Size = New-Object System.Drawing.Size(220, 24)
$aboutCliTitle.ForeColor = [System.Drawing.Color]::FromArgb(24, 39, 32)
$aboutCliTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11, [System.Drawing.FontStyle]::Bold)
$aboutCliPanel.Controls.Add($aboutCliTitle)

$aboutCliCopy = New-Object System.Windows.Forms.Label
$aboutCliCopy.Text = 'Use GitZilla from a terminal when you want commits and deploys to stay separate.'
$aboutCliCopy.Location = New-Object System.Drawing.Point(18, 42)
$aboutCliCopy.Size = New-Object System.Drawing.Size(660, 22)
$aboutCliCopy.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
$aboutCliCopy.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$aboutCliPanel.Controls.Add($aboutCliCopy)

$aboutCliCommands = New-Object System.Windows.Forms.Label
$aboutCliCommands.Text = @'
From inside your repo:

gitzilla help
gitzilla deploy -DryRun
gitzilla deploy -DryRun~1
gitzilla deploy
git commit -m "message"
gitzilla deploy -Mode head
'@
$aboutCliCommands.Location = New-Object System.Drawing.Point(18, 72)
$aboutCliCommands.Size = New-Object System.Drawing.Size(320, 90)
$aboutCliCommands.ForeColor = [System.Drawing.Color]::FromArgb(22, 49, 37)
$aboutCliCommands.Font = New-Object System.Drawing.Font('Consolas', 9.5)
$aboutCliPanel.Controls.Add($aboutCliCommands)

$aboutCliNotes = New-Object System.Windows.Forms.Label
$aboutCliNotes.Text = "Use `-DryRun~1` when you only want to preview the first planned upload. Use `Deploy` to upload staged files now. Use `-Mode head` after a commit when you want to deploy exactly the last commit."
$aboutCliNotes.Location = New-Object System.Drawing.Point(360, 74)
$aboutCliNotes.Size = New-Object System.Drawing.Size(320, 72)
$aboutCliNotes.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
$aboutCliNotes.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$aboutCliPanel.Controls.Add($aboutCliNotes)

$aboutFooter = New-Object System.Windows.Forms.Label
$aboutFooter.Text = 'Portable JSON config, reusable FTP site matching, and one-click repo hookup for small production sites.'
$aboutFooter.Location = New-Object System.Drawing.Point(0, 576)
$aboutFooter.Size = New-Object System.Drawing.Size(720, 34)
$aboutFooter.ForeColor = [System.Drawing.Color]::FromArgb(112, 121, 115)
$aboutFooter.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$aboutBody.Controls.Add($aboutFooter)
& $updateAboutLayout

$refreshProjects = {
    $previousInitializingState = $script:isInitializingUi
    $script:isInitializingUi = $true

    try {
    $selectedKey = $null
    if ($savedCombo.SelectedIndex -ge 2 -and $savedCombo.SelectedItem) {
        $selectedKey = (([string]$savedCombo.SelectedItem) -split '\s+\|\s+')[0]
    }

    $script:projects = Get-Projects -Path $ConfigPath
    $savedCombo.Items.Clear()
    [void]$savedCombo.Items.Add('Choose saved FTP entry')
    [void]$savedCombo.Items.Add('New / Custom FTP')

    foreach ($project in $script:projects) {
        $displayName = if ($project.DisplayName) { $project.DisplayName } else { 'No display name' }
        $hostName = if ($project.Host) { $project.Host } else { 'No host' }
        $label = ('{0} | {1} | {2}' -f $project.Key, $displayName, $hostName)
        [void]$savedCombo.Items.Add($label)
    }

    $matchedIndex = -1
    if ($selectedKey) {
        $matchedIndex = Find-SavedProjectIndexByKey -ProjectKey $selectedKey -ComboBox $savedCombo
    }
    elseif ($repoText.Text.Trim()) {
        $repoInfo = Get-RepoProjectInfo -RepoRoot $repoText.Text.Trim() -Path $ConfigPath
        if ($repoInfo) {
            $matchedIndex = Find-SavedProjectIndexByKey -ProjectKey $repoInfo.ProjectKey -ComboBox $savedCombo
        }
        elseif (-not $manualPanel.Visible) {
            $matchedIndex = Find-BestSavedProjectIndex -RepoRoot $repoText.Text.Trim() -ComboBox $savedCombo
        }
    }

    if ($matchedIndex -ge 2) {
        Set-ComboSelectedIndexSafe -ComboBox $savedCombo -Index $matchedIndex -FallbackIndex 0
    }
    else {
        Set-ComboSelectedIndexSafe -ComboBox $savedCombo -Index 0 -FallbackIndex 0
    }

    $savedCount.Text = ('Saved FTP entries: {0}' -f (Get-CollectionCount -Value $script:projects))
    }
    finally {
        $script:isInitializingUi = $previousInitializingState
    }
}

$invokeConnect = {
    param([bool]$UseSelectedEntry)

    $logText.Clear()
    $selectedTargetRefs = ConvertTo-ObjectArray -Value (Get-SelectedTargetReferencesFromRows -RowsPanel $targetRowsPanel)

    $args = @(
        '-RepoPath', $repoText.Text.Trim(),
        '-ConfigPath', $ConfigPath,
        '-InstallHook:$false'
    )

    if ($advancedLocalRootText.Text.Trim()) {
        $args += @('-LocalRoot', $advancedLocalRootText.Text.Trim())
    }
    else {
        $args += '-ClearLocalRoot'
    }

    if ($advancedRemotePathText.Text.Trim()) {
        $args += @('-RemotePath', $advancedRemotePathText.Text.Trim())
    }
    else {
        $args += '-ClearRemotePath'
    }

    if ($advancedExtraPathsText.Text.Trim()) {
        $extraPaths = @($advancedExtraPathsText.Text -split '\s*,\s*' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        foreach ($extraPath in $extraPaths) {
            $args += @('-ExtraDeployPaths', $extraPath)
        }
    }
    else {
        $args += '-ClearExtraDeployPaths'
    }

    if ($UseSelectedEntry) {
        if ((Get-CollectionCount -Value $selectedTargetRefs) -gt 0) {
            $deployTargetsJson = ConvertTo-Json -InputObject ([object[]]$selectedTargetRefs) -Depth 6 -Compress
            $deployTargetsJsonBase64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$deployTargetsJson))
            $args += @('-DeployTargetsJsonBase64', $deployTargetsJsonBase64)
        }
        elseif ($savedCombo.SelectedIndex -gt 1) {
            $selected = [string]$savedCombo.SelectedItem
            $projectKey = ($selected -split '\s+\|\s+')[0]
            $args += @('-FromProject', $projectKey)
        }
    }

    $args += @('-AllowRemoteDeletes', $allowRemoteDeletesCheck.Checked.ToString().ToLowerInvariant())

    $exitCode = Invoke-GitZillaScript -ScriptPath (Join-Path $script:GitZillaRoot 'connect.ps1') -Arguments $args -LogTextBox $logText
    if ($exitCode -eq 0) {
        Append-Log -TextBox $logText -Message 'GitZilla saved this repo successfully.'
        $statusLabel.Text = 'Repo setup saved.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(32, 115, 70)
        # The setup has already been saved. Rebuilding every saved-site control
        # here can block the WinForms message loop for many seconds on a large
        # FileZilla import, making the app appear to have crashed.
        return $true
    }
    else {
        Append-Log -TextBox $logText -Message ("Connect failed with exit code {0}." -f $exitCode)
        $statusLabel.Text = 'Setup failed. Check the repo and FTP selection.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
        return $false
    }
}

$invokeManualConnect = {
    $logText.Clear()

    $repoRoot = $repoText.Text.Trim()
    if (-not $repoRoot) {
        Append-Log -TextBox $logText -Message 'Choose a repo folder first.'
        $statusLabel.Text = 'Choose a repo folder first.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
        return
    }

    if (-not $manualHostText.Text.Trim() -or -not $manualUserText.Text.Trim() -or -not $manualPasswordText.Text.Trim()) {
        Append-Log -TextBox $logText -Message 'Manual FTP requires host, username, and password.'
        $statusLabel.Text = 'Enter host, username, and password for manual FTP.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
        return
    }

    $portValue = 0
    if (-not [int]::TryParse($manualPortText.Text.Trim(), [ref]$portValue)) {
        Append-Log -TextBox $logText -Message 'Port must be a number.'
        $statusLabel.Text = 'Enter a valid numeric port.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
        return
    }

    $args = @(
        '-RepoPath', $repoRoot,
        '-ConfigPath', $ConfigPath,
        '-FtpHost', $manualHostText.Text.Trim(),
        '-Protocol', ($(if ($manualProtocolCombo.SelectedItem) { [string]$manualProtocolCombo.SelectedItem } else { 'ftp' })),
        '-Port', $portValue,
        '-RemotePath', $manualRemoteText.Text.Trim(),
        '-Username', $manualUserText.Text.Trim(),
        '-Password', $manualPasswordText.Text.Trim(),
        '-AllowRemoteDeletes', $allowRemoteDeletesCheck.Checked.ToString().ToLowerInvariant(),
        '-InstallHook:$false'
    )

    if ($advancedLocalRootText.Text.Trim()) {
        $args += @('-LocalRoot', $advancedLocalRootText.Text.Trim())
    }
    else {
        $args += '-ClearLocalRoot'
    }

    if ($advancedRemotePathText.Text.Trim()) {
        $args += @('-RemotePath', $advancedRemotePathText.Text.Trim())
    }
    else {
        $args += '-ClearRemotePath'
    }

    if ($advancedExtraPathsText.Text.Trim()) {
        $extraPaths = @($advancedExtraPathsText.Text -split '\s*,\s*' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        foreach ($extraPath in $extraPaths) {
            $args += @('-ExtraDeployPaths', $extraPath)
        }
    }
    else {
        $args += '-ClearExtraDeployPaths'
    }

    $exitCode = Invoke-GitZillaScript -ScriptPath (Join-Path $script:GitZillaRoot 'init-project.ps1') -Arguments $args -LogTextBox $logText
    if ($exitCode -eq 0) {
        Append-Log -TextBox $logText -Message 'Manual FTP saved and this repo is ready for explicit deploys.'
        $statusLabel.Text = 'Repo connected with custom FTP credentials.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(32, 115, 70)
        [void](& $refreshProjects)
        return $true
    }
    else {
        Append-Log -TextBox $logText -Message ("Manual FTP save failed with exit code {0}." -f $exitCode)
        $statusLabel.Text = 'Manual FTP setup failed.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
        return $false
    }
}

$invokeInstall = {
    try {
        Write-UiCrashLog -Stage 'invokeInstall:start'
        $logText.Clear()
        $repoRoot = $repoText.Text.Trim()
        Write-UiCrashLog -Stage ("invokeInstall:repoRoot={0}" -f $repoRoot)
        $selectedTargetKeys = @(Get-SelectedTargetKeysFromRows -RowsPanel $targetRowsPanel)
        Write-UiCrashLog -Stage ("invokeInstall:selectedTargets={0}" -f (Get-CollectionCount -Value $selectedTargetKeys))

        if (-not $repoRoot) {
            Append-Log -TextBox $logText -Message 'Choose a repo folder first.'
            $statusLabel.Text = 'Choose a repo folder first.'
            $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
            return
        }

        Write-UiCrashLog -Stage ("invokeInstall:savedComboIndex={0}" -f $savedCombo.SelectedIndex)
        if ($savedCombo.SelectedIndex -le 0 -and (Get-CollectionCount -Value $selectedTargetKeys) -eq 0) {
            Append-Log -TextBox $logText -Message 'Choose a saved FTP entry or New / Custom FTP first.'
            $statusLabel.Text = 'Select FTP credentials first.'
            $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
            return
        }

        if ((Get-CollectionCount -Value $selectedTargetKeys) -gt 0 -or $savedCombo.SelectedIndex -ge 2) {
            Write-UiCrashLog -Stage 'invokeInstall:connectSaved'
            if ((Get-CollectionCount -Value $selectedTargetKeys) -gt 0) {
                Append-Log -TextBox $logText -Message ("Linking {0} saved FTP target(s) to this repo..." -f (Get-CollectionCount -Value $selectedTargetKeys))
            }
            else {
                Append-Log -TextBox $logText -Message 'Applying selected saved FTP entry to this repo...'
            }
            $connected = [bool](& $invokeConnect $true)
            Write-UiCrashLog -Stage ("invokeInstall:connectSavedResult={0}" -f $connected)
            if (-not $connected) {
                return
            }
        }
        elseif ($savedCombo.SelectedIndex -eq 1) {
            Write-UiCrashLog -Stage 'invokeInstall:connectManual'
            if (-not $manualHostText.Text.Trim() -or -not $manualUserText.Text.Trim() -or -not $manualPasswordText.Text.Trim()) {
                Append-Log -TextBox $logText -Message 'Enter custom FTP credentials before installing.'
                $statusLabel.Text = 'Enter custom FTP credentials first.'
                $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
                return
            }

            Append-Log -TextBox $logText -Message 'Applying custom FTP credentials to this repo...'
            $connected = [bool](& $invokeManualConnect)
            Write-UiCrashLog -Stage ("invokeInstall:connectManualResult={0}" -f $connected)
            if (-not $connected) {
                return
            }
        }

        Write-UiCrashLog -Stage 'invokeInstall:lookupProjectKey'
        $projectKey = Get-RepoProjectKey -RepoRoot $repoRoot -Path $ConfigPath
        Write-UiCrashLog -Stage ("invokeInstall:projectKey={0}" -f $projectKey)
        if (-not $projectKey) {
            Append-Log -TextBox $logText -Message 'GitZilla could not install into this repo. Check the FTP selection and try again.'
            $statusLabel.Text = 'Install could not be completed.'
            $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
            return
        }

        $statusLabel.Text = 'Repo setup saved.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(32, 115, 70)
    }
    catch {
        Write-UiCrashLog -Stage 'invokeInstall:catch' -Exception $_.Exception -Record $_
        throw
    }
}

$invokeDeploy = {
    param([bool]$IsDryRun)

    $logText.Clear()
    $repoRoot = $repoText.Text.Trim()

    if (-not $repoRoot) {
        Append-Log -TextBox $logText -Message 'Choose a repo folder first.'
        $statusLabel.Text = 'Choose a repo folder first.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
        return
    }

    $projectInfo = Get-RepoProjectInfo -RepoRoot $repoRoot -Path $ConfigPath
    if (-not $projectInfo) {
        Append-Log -TextBox $logText -Message 'This repo is not connected yet. Click Install Into Repo first so GitZilla knows which FTP settings to use.'
        $statusLabel.Text = 'Install this repo into GitZilla first.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
        return
    }

    $args = @(
        '-RepoPath', $repoRoot,
        '-ConfigPath', $ConfigPath,
        '-Project', $projectInfo.ProjectKey,
        '-Mode', 'staged'
    )

    if ($allowRemoteDeletesCheck.Checked) {
        $args += '-AllowRemoteDeletes'
    }

    if ($IsDryRun) {
        $args += '-DryRun'
        Append-Log -TextBox $logText -Message ('Previewing staged deploy for project "{0}"...' -f $projectInfo.ProjectKey)
    }
    else {
        Append-Log -TextBox $logText -Message ('Deploying staged files for project "{0}"...' -f $projectInfo.ProjectKey)
    }

    $exitCode = Invoke-GitZillaScript -ScriptPath (Join-Path $script:GitZillaRoot 'deploy.ps1') -Arguments $args -LogTextBox $logText
    if ($exitCode -eq 0) {
        if ($IsDryRun) {
            $statusLabel.Text = 'Dry run complete. Review the planned upload in the log.'
        }
        else {
            $statusLabel.Text = 'Deploy completed successfully.'
        }
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(32, 115, 70)
    }
    else {
        if ($IsDryRun) {
            $statusLabel.Text = 'Dry run failed. Review the log for details.'
        }
        else {
            $statusLabel.Text = 'Deploy failed. Review the log for details.'
        }
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
    }
}

$browseButton.Add_Click({
    $startingPath = $repoText.Text.Trim()
    if (-not $startingPath -or -not (Test-Path -LiteralPath $startingPath)) {
        $startingPath = [Environment]::GetFolderPath('MyDocuments')
    }

    $selectedPath = Show-FolderPicker -Owner $form -InitialPath $startingPath
    if ($selectedPath) {
        $repoText.Text = $selectedPath
        $matchedIndex = Find-BestSavedProjectIndex -RepoRoot $selectedPath -ComboBox $savedCombo
        if ($matchedIndex -ge 2) {
            Set-ComboSelectedIndexSafe -ComboBox $savedCombo -Index $matchedIndex -FallbackIndex 0
            $statusLabel.Text = 'Repo selected. Matching FTP targets were found for this repo.'
        }
        else {
            Set-ComboSelectedIndexSafe -ComboBox $savedCombo -Index 0 -FallbackIndex 0
            $statusLabel.Text = 'Repo selected. Review the matched FTP targets below.'
        }
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
        $form.Activate()
    }
})

$refreshButton.Add_Click({
    & $refreshProjects
    Refresh-TargetRows -RepoRoot $repoText.Text.Trim() -SelectedTargets (ConvertTo-ObjectArray -Value (Get-SelectedTargetReferencesFromRows -RowsPanel $targetRowsPanel))
    Append-Log -TextBox $logText -Message 'Saved FTP entries refreshed.'
    $statusLabel.Text = 'Saved FTP entries refreshed.'
    $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
})

$addTargetRowButton.Add_Click({
    $options = ConvertTo-ObjectArray -Value (Get-ProjectOptionItems)
    [void]$targetRowsPanel.Controls.Add((New-TargetRow -Options $options -SelectedProjectKey $null -IsChecked $true))
    & $updateSetupLayout
    $statusLabel.Text = 'Added a new FTP target row.'
    $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
})

$aboutButton.Add_Click({
    $aboutOverlay.Visible = $true
    $aboutOverlay.BringToFront()
    $aboutClose.Focus()
})

$aboutClose.Add_Click({
    $aboutOverlay.Visible = $false
})

$aboutOverlay.Add_Click({
    $aboutOverlay.Visible = $false
})

$aboutCard.Add_Click({
    if ((Get-CollectionCount -Value $args) -gt 0 -and $args[0] -is [System.Windows.Forms.MouseEventArgs]) {
        return
    }
})

$importButton.Add_Click({
    if ($xmlDialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        return
    }

    $logText.Clear()
    Append-Log -TextBox $logText -Message ('Importing FileZilla XML: {0}' -f $xmlDialog.FileName)

    $args = @(
        '-FileZillaXmlPath', $xmlDialog.FileName,
        '-OutputPath', $ConfigPath
    )

    $exitCode = Invoke-GitZillaScript -ScriptPath (Join-Path $script:GitZillaRoot 'import-filezilla.ps1') -Arguments $args -LogTextBox $logText
    if ($exitCode -eq 0) {
        & $refreshProjects
        Append-Log -TextBox $logText -Message 'Import complete.'
        $statusLabel.Text = 'Import complete. Saved FTP entries are ready.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(32, 115, 70)
    }
    else {
        Append-Log -TextBox $logText -Message ("Import failed with exit code {0}." -f $exitCode)
        $statusLabel.Text = 'Import failed. Check the XML export and try again.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
    }
})

$savedCombo.Add_SelectedIndexChanged({
    if ($script:isInitializingUi) {
        return
    }

    $isManual = ($savedCombo.SelectedIndex -eq 1)
    $manualPanel.Visible = $isManual
    & $updateSetupLayout
    $repoRoot = $repoText.Text.Trim()
    if ($savedCombo.SelectedIndex -ge 2) {
        $selectedProjectKey = (([string]$savedCombo.SelectedItem) -split '\s+\|\s+')[0]
        $selectedTargets = ConvertTo-ObjectArray -Value (Get-SelectedTargetReferencesFromRows -RowsPanel $targetRowsPanel)
        if ((Get-CollectionCount -Value $selectedTargets) -eq 0) {
            $selectedTargets = @([pscustomobject]@{ project = $selectedProjectKey })
        }
        Refresh-TargetRows -RepoRoot $repoRoot -SelectedTargets $selectedTargets -SeedProjectKey $selectedProjectKey
        $statusLabel.Text = 'Saved FTP entry selected. Related imported domains were loaded below.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
    }
    elseif ($isManual) {
        $statusLabel.Text = 'Enter custom FTP credentials, then save the repo setup.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
    }
})

$deleteSavedFtpButton.Add_Click({
    if ($savedCombo.SelectedIndex -lt 2 -or -not $savedCombo.SelectedItem) {
        return
    }

    $selected = [string]$savedCombo.SelectedItem
    $projectKey = ($selected -split '\s+\|\s+')[0]
    $repoInfo = if ($repoText.Text.Trim()) { Get-RepoProjectInfo -RepoRoot $repoText.Text.Trim() -Path $ConfigPath } else { $null }
    $warningSuffix = if ($repoInfo -and $repoInfo.ProjectKey -eq $projectKey) {
        "`n`nThis entry is currently linked to the selected repo. Deleting it will remove that connection."
    }
    else {
        ''
    }

    $result = [System.Windows.Forms.MessageBox]::Show(
        ("Delete saved FTP entry '{0}'?{1}" -f $projectKey, $warningSuffix),
        'Delete Saved FTP',
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    )

    if ($result -ne [System.Windows.Forms.DialogResult]::Yes) {
        return
    }

    if (Remove-SavedProjectEntry -ProjectKey $projectKey -Path $ConfigPath) {
        Append-Log -TextBox $logText -Message ("Deleted saved FTP entry '{0}'." -f $projectKey)
        $statusLabel.Text = 'Saved FTP entry deleted.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(32, 115, 70)
        & $refreshProjects
        Refresh-TargetRows -RepoRoot $repoText.Text.Trim() -SelectedTargets @()
    }
    else {
        Append-Log -TextBox $logText -Message ("Could not delete saved FTP entry '{0}'." -f $projectKey)
        $statusLabel.Text = 'Could not delete the selected FTP entry.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 63, 45)
    }
})

$allowRemoteDeletesCheck.Add_CheckedChanged({
    if ($allowRemoteDeletesCheck.Checked) {
        $statusLabel.Text = 'Remote deletes are enabled for this repo. GitZilla will still ask for confirmation before deleting anything remotely.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 92, 22)
    }
    else {
        $statusLabel.Text = 'Remote deletes are disabled. Local file removals will not delete production files.'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)
    }
})

$advancedToggle.Add_Click({
    $advancedPanel.Visible = -not $advancedPanel.Visible
    $advancedToggle.Text = Get-AdvancedToggleText -Expanded $advancedPanel.Visible
})

$showCurrentFtpButton.Add_Click({
    $repoRoot = $repoText.Text.Trim()
    if (-not $repoRoot) {
        [System.Windows.Forms.MessageBox]::Show(
            'Choose a repo first.',
            'GitZilla',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        return
    }

    $info = Get-RepoProjectInfo -RepoRoot $repoRoot -Path $ConfigPath
    if (-not $info) {
        [System.Windows.Forms.MessageBox]::Show(
            'This repo is not currently linked to any GitZilla FTP entry.',
            'GitZilla',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        return
    }

    $message = @(
        "Project key: $($info.ProjectKey)"
        "Display name: $($info.DisplayName)"
        "Host: $($info.Host)"
        "Username: $($info.Username)"
        "Remote path: $($info.RemotePath)"
        "Local root: $($info.LocalRoot)"
        "Protocol: $($info.Protocol)"
        "Port: $($info.Port)"
    ) -join [Environment]::NewLine

    Append-Log -TextBox $logText -Message $message
    $statusLabel.Text = 'Current FTP details shown.'
    $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(78, 92, 85)

    [System.Windows.Forms.MessageBox]::Show(
        $message,
        'Current GitZilla FTP',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information
    ) | Out-Null
})

$footerInstallButton.Add_Click({
    try {
        Write-UiCrashLog -Stage 'footerInstallButton:click'
        [void](& $invokeInstall)
    }
    catch {
        Write-UiCrashLog -Stage 'footerInstallButton:catch' -Exception $_.Exception -Record $_
        throw
    }
})

$footerDryRunButton.Add_Click({
    [void](& $invokeDeploy $true)
})

$footerDeployButton.Add_Click({
    [void](& $invokeDeploy $false)
})

$script:isInitializingUi = $true
& $refreshProjects
$manualPanel.Visible = $false
$advancedPanel.Visible = $false
$advancedToggle.Text = Get-AdvancedToggleText -Expanded $false
Invoke-Safely -Action $updateWindowLayout
Invoke-Safely -Action $updateSetupLayout
Invoke-Safely -Action $updateHeaderLayout
Sync-RepoSelectionState
$script:isInitializingUi = $false

$form.Add_Shown({
    Invoke-Safely -Action $updateWindowLayout
    Invoke-Safely -Action $updateHeaderLayout
    Invoke-Safely -Action $updateSetupLayout
    $contentPanel.PerformLayout()
    $header.PerformLayout()
    $form.Refresh()
})

$repoText.Add_TextChanged({
    if ($script:isInitializingUi) {
        return
    }

    Sync-RepoSelectionState
    & $updateSetupLayout
})

[void]$form.ShowDialog()
