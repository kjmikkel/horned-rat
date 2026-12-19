# Helpers for running a patch build from its own copy of the game (build/game/), so the GOG
# install stays pristine. See docs/superpowers/specs/2026-12-19-patch-game-copy-design.md.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# SHA-256 of the original WinG wing32.dll, as in install.ps1.
$script:OriginalWingHash = 'dfc3a949141dad973ad2eb4b66e3c8dc8dc7851fe8f360cd42697aab439d70c0'

# Top-level names the mirror never copies: the patch's files and the patch's own output.
$script:MirrorSkip = @('wing32.dll', 'wing32_orig.dll', 'horned-rat.*')

function Sync-GameCopy {
    <#
    .SYNOPSIS
    Mirrors the GOG game into the copy: files missing there or newer in GOG. Returns the relative
    paths copied, with forward slashes.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)] [string] $GogDir,
        [Parameter(Mandatory)] [string] $CopyDir
    )

    $gogRoot = (Resolve-Path -LiteralPath $GogDir).ProviderPath.TrimEnd('\')
    New-Item -ItemType Directory -Path $CopyDir -Force | Out-Null

    $copied = [System.Collections.Generic.List[string]]::new()
    foreach ($file in Get-ChildItem -LiteralPath $gogRoot -Recurse -File -Force) {
        $relative = $file.FullName.Substring($gogRoot.Length).TrimStart('\')
        if ($relative -notmatch '\\' -and ($script:MirrorSkip | Where-Object { $relative -like $_ })) { continue }

        $target = Join-Path $CopyDir $relative
        if (Test-Path -LiteralPath $target) {
            if ($file.LastWriteTimeUtc -le (Get-Item -LiteralPath $target).LastWriteTimeUtc) { continue }
        } else {
            New-Item -ItemType Directory -Path (Split-Path $target) -Force | Out-Null
        }
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
        # Copy-Item keeps the time on current PowerShell; set it so the rule never depends on that.
        (Get-Item -LiteralPath $target).LastWriteTimeUtc = $file.LastWriteTimeUtc
        $copied.Add($relative.Replace('\', '/'))
    }
    $copied.ToArray()
}

function Test-OriginalWing {
    <#
    .SYNOPSIS
    True when the game folder's wing32.dll is the original WinG.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $GogDir,
        [string] $OriginalWingHash = $script:OriginalWingHash
    )

    $hash = (Get-FileHash -LiteralPath (Join-Path $GogDir 'wing32.dll') -Algorithm SHA256).Hash.ToLowerInvariant()
    $hash -eq $OriginalWingHash.ToLowerInvariant()
}

function Install-PatchIntoCopy {
    <#
    .SYNOPSIS
    Puts GOG's original WinG aside as wing32_orig.dll in the copy and the patch in as wing32.dll.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $GogDir,
        [Parameter(Mandatory)] [string] $CopyDir,
        [Parameter(Mandatory)] [string] $SourceDll,
        [string] $OriginalWingHash = $script:OriginalWingHash
    )

    $gogWing = Join-Path $GogDir 'wing32.dll'
    if (-not (Test-OriginalWing -GogDir $GogDir -OriginalWingHash $OriginalWingHash)) {
        throw "GOG's wing32.dll is not the original WinG; restore it with tools/install.ps1 -Uninstall first."
    }

    New-Item -ItemType Directory -Path $CopyDir -Force | Out-Null
    Copy-Item -LiteralPath $gogWing -Destination (Join-Path $CopyDir 'wing32_orig.dll') -Force
    Copy-Item -LiteralPath $SourceDll -Destination (Join-Path $CopyDir 'wing32.dll') -Force
}

function Invoke-WithGameRegistry {
    <#
    .SYNOPSIS
    Runs a script block with the game's registry folders pointing at the copy, and restores the
    registry afterwards, also when the block throws.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $CopyDir,
        [Parameter(Mandatory)] [scriptblock] $ScriptBlock,
        # When given, a saved value that is not the GOG folder is warned about, whoever left it.
        [string] $GogDir,
        # Relative to HKCU.
        [string] $Key = 'Software\Mindscape\WarHammerFB'
    )

    $folders = [ordered]@{
        InstallDir = $CopyDir
        LocalDir   = Join-Path $CopyDir 'FILE'
        RemoteDir  = Join-Path $CopyDir 'REMOTE'
        SaveDir    = Join-Path $CopyDir 'SAVE'
        UpdateDir  = Join-Path $CopyDir 'Update'
    }

    $gogFolders = $null
    if ($GogDir) {
        $gogFolders = [ordered]@{
            InstallDir = $GogDir
            LocalDir   = Join-Path $GogDir 'FILE'
            RemoteDir  = Join-Path $GogDir 'REMOTE'
            SaveDir    = Join-Path $GogDir 'SAVE'
            UpdateDir  = Join-Path $GogDir 'Update'
        }
    }
    $copyPrefix = $CopyDir.TrimEnd('\') + '\'

    # Every key on the path, shallowest first: remember which ones the call creates.
    $segments = $Key.Trim('\') -split '\\'
    $pathKeys = for ($i = 1; $i -le $segments.Count; $i++) { 'HKCU:\' + ($segments[0..($i - 1)] -join '\') }
    $pathExisted = @{}
    foreach ($p in $pathKeys) { $pathExisted[$p] = Test-Path -LiteralPath $p }

    $saved = @{}
    foreach ($name in $folders.Keys) {
        $path = "HKCU:\$Key\$name"
        if (Test-Path -LiteralPath $path) {
            $saved[$name] = [pscustomobject]@{ Existed = $true; Value = (Get-Item -LiteralPath $path).GetValue('') }
            $value = [string] $saved[$name].Value
            if ($gogFolders) {
                $expected = $gogFolders[$name]
                if ($value.TrimEnd('\') -ine $expected.TrimEnd('\')) {
                    Write-Warning "$path points at '$value', not at '$expected': an earlier run (hr run or run-game.ps1) did not restore the registry, and the game started from GOG Galaxy would use that folder. It is left as it was; set it to '$expected' to fix it."
                }
            } elseif ($value -and ($value -ieq $CopyDir -or $value.StartsWith($copyPrefix, [System.StringComparison]::OrdinalIgnoreCase))) {
                Write-Warning "$path already points into the copy ('$value'): an earlier run did not restore the registry. It should normally point at the GOG install."
            }
        } else {
            $saved[$name] = [pscustomobject]@{ Existed = $false; Value = $null }
        }
    }

    try {
        foreach ($name in $folders.Keys) {
            $path = "HKCU:\$Key\$name"
            if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
            Set-Item -LiteralPath $path -Value $folders[$name]
        }
        & $ScriptBlock
    } finally {
        foreach ($name in $folders.Keys) {
            $path = "HKCU:\$Key\$name"
            if ($saved[$name].Existed) {
                $value = if ($null -eq $saved[$name].Value) { '' } else { $saved[$name].Value }
                Set-Item -LiteralPath $path -Value $value
            } elseif (Test-Path -LiteralPath $path) {
                Remove-Item -LiteralPath $path -Recurse -Force
            }
        }
        # Keys this call created, deepest first; stop at the first that is not empty.
        for ($i = $pathKeys.Count - 1; $i -ge 0; $i--) {
            $p = $pathKeys[$i]
            if ($pathExisted[$p] -or -not (Test-Path -LiteralPath $p)) { continue }
            $item = Get-Item -LiteralPath $p
            if ($item.SubKeyCount -gt 0 -or $item.ValueCount -gt 0) { break }
            try { Remove-Item -LiteralPath $p -Force } catch { break }
        }
    }
}

function Remove-GameFonts {
    <#
    .SYNOPSIS
    Removes every system registration of the copy's .FON files, which the game adds with
    AddFontResource and never removes when it is killed. Returns the number removed.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] [string] $CopyDir,
        # Called with a full path; returns $true while a registration was removed.
        [scriptblock] $Remover = {
            param([string] $Path)
            if (-not ('HornedRat.GdiFonts' -as [type])) {
                Add-Type -Namespace HornedRat -Name GdiFonts -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("gdi32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
public static extern bool RemoveFontResourceW(string lpFileName);
'@
            }
            [HornedRat.GdiFonts]::RemoveFontResourceW($Path)
        }
    )

    $removed = 0
    foreach ($font in Get-ChildItem -LiteralPath $CopyDir -Recurse -File -Filter '*.fon') {
        for ($n = 0; $n -lt 64; $n++) {
            if (-not (& $Remover $font.FullName)) { break }
            $removed++
        }
    }
    $removed
}

Export-ModuleMember -Function Sync-GameCopy, Test-OriginalWing, Install-PatchIntoCopy, Invoke-WithGameRegistry, Remove-GameFonts
