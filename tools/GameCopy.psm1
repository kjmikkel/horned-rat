# Helpers for running a patch build from its own copy of the game (build/game/), so the GOG
# install stays pristine. See docs/superpowers/specs/2026-12-19-patch-game-copy-design.md.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# SHA-256 of the original WinG wing32.dll, as in install.ps1.
$script:OriginalWingHash = 'dfc3a949141dad973ad2eb4b66e3c8dc8dc7851fe8f360cd42697aab439d70c0'

# SHA-256 of GOG's GAMEF.DLL; must equal kGogSha256 in src/core/gamef_layout.cpp (a test checks).
$script:GogGamefSha256 = 'e8afe836e9c99b54a76643b2adb4edb52f56a991d53ab8af60f746129b1132d6'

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

function Get-BuildStamp {
    <#
    .SYNOPSIS
    Hashes what a run will use: the patch just built, the wing32.dll in the copy and the copy's
    GAMEF.DLL (GOG's or a rebuilt one). Hashes are lower-case hex.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $CopyDir,
        [Parameter(Mandatory)] [string] $SourceDll,
        [string] $GogGamefSha256 = $script:GogGamefSha256
    )

    function Get-Sha256([string] $Path) {
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    $gamef = Join-Path $CopyDir 'GAMEF.DLL'
    $gamefHash = $null
    $kind = 'missing'
    if (Test-Path -LiteralPath $gamef -PathType Leaf) {
        $gamefHash = Get-Sha256 $gamef
        $kind = if ($gamefHash -eq $GogGamefSha256.ToLowerInvariant()) { 'GOG' } else { 'rebuilt' }
    }

    [pscustomobject]@{
        PatchSha256     = Get-Sha256 $SourceDll
        InstalledSha256 = Get-Sha256 (Join-Path $CopyDir 'wing32.dll')
        GamefSha256     = $gamefHash
        GamefKind       = $kind
    }
}

# The five path subkeys the game reads under its registry key; the journal holds exactly these.
$script:GameRegistryNames = @('InstallDir', 'LocalDir', 'RemoteDir', 'SaveDir', 'UpdateDir')

# True while Invoke-WithGameRegistry runs its script block in this process.
$script:RegistryRunActive = $false

function Get-RegistryJournalPath {
    <#
    .SYNOPSIS
    The registry journal's path: the given one, else one fixed per-user file, so that run-game.ps1
    and `hr` (which use different run folders) find the same journal. It is in the home folder, not
    under %LOCALAPPDATA%: hr runs under the Microsoft Store's Python, whose writes there go to a
    private copy (AppData\Local\Packages\<python>\LocalCache) that this script never sees.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string] $Path)

    if ($Path) { return $Path }
    Join-Path $env:USERPROFILE '.horned-rat\registry-journal.json'
}

function Read-RegistryJournal {
    # Returns the journal (format v1) as an object, or $null when there is no file. A file that
    # cannot be used is moved to <path>.bad with a warning and also gives $null, so it never
    # blocks a start.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $JournalPath)

    if (-not (Test-Path -LiteralPath $JournalPath -PathType Leaf)) { return $null }

    function Get-JournalField($Object, [string] $Name) {
        $property = $Object.PSObject.Properties[$Name]
        if ($property) { $property.Value }
    }

    try {
        # The writer emits UTF-8 without a BOM; Windows PowerShell 5.1's Get-Content would read that as ANSI.
        $text = [System.IO.File]::ReadAllText($JournalPath, [System.Text.UTF8Encoding]::new($false))
        $json = $text | ConvertFrom-Json -ErrorAction Stop
        if ($json -isnot [pscustomobject]) { throw 'not a JSON object' }
        if ((Get-JournalField $json 'version') -ne 1) { throw 'unsupported version' }

        $key = ([string] (Get-JournalField $json 'key')).Trim('\')
        if (-not $key) { throw 'no key' }
        $processId = [int] (Get-JournalField $json 'pid')
        # pid 0 is the Idle process, whose start time cannot be read: it would count as alive for ever.
        if ($processId -le 0) { throw 'journal has no valid pid' }

        # ConvertFrom-Json turns an ISO date into a [datetime]; accept a string too.
        $start = Get-JournalField $json 'processStart'
        if ($start -is [datetime]) {
            # pwsh 7 gives a value without a zone Kind Unspecified, and ToUniversalTime() would read that as
            # local time. The writers use UTC, as the string branch below does.
            if ($start.Kind -eq [DateTimeKind]::Unspecified) {
                $start = [datetime]::SpecifyKind($start, [DateTimeKind]::Utc)
            } else {
                $start = $start.ToUniversalTime()
            }
        } else {
            $start = [datetime]::Parse([string] $start, [cultureinfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal)
        }

        $valuesObject = Get-JournalField $json 'values'
        if ($valuesObject -isnot [pscustomobject]) { throw 'no values' }
        $values = [ordered]@{}
        foreach ($property in $valuesObject.PSObject.Properties) {
            if ($property.Name -notin $script:GameRegistryNames) { throw "unknown subkey '$($property.Name)'" }
            $existed = Get-JournalField $property.Value 'existed'
            if ($existed -isnot [bool]) { throw "no existed flag for '$($property.Name)'" }
            $value = Get-JournalField $property.Value 'value'
            $values[$property.Name] = [pscustomobject]@{ Existed = $existed; Value = $(if ($null -ne $value) { [string] $value }) }
        }

        # Only keys on the path of the game's key may be removed.
        $keyPrefixes = @()
        $parts = $key -split '\\'
        for ($i = 1; $i -le $parts.Count; $i++) { $keyPrefixes += ($parts[0..($i - 1)] -join '\') }
        $createdKeys = @(Get-JournalField $json 'createdKeys' | ForEach-Object { ([string] $_).Trim('\') })
        foreach ($created in $createdKeys) {
            if ($keyPrefixes -inotcontains $created) { throw "created key '$created' is not on the path of '$key'" }
        }

        [pscustomobject]@{
            Launcher     = [string] (Get-JournalField $json 'launcher')
            Pid          = $processId
            ProcessStart = $start
            RunDir       = [string] (Get-JournalField $json 'runDir')
            Key          = $key
            Values       = $values
            CreatedKeys  = $createdKeys
        }
    } catch {
        $bad = "$JournalPath.bad"
        $reason = $_.Exception.Message
        Move-Item -LiteralPath $JournalPath -Destination $bad -Force
        Write-Warning "the registry journal '$JournalPath' is unreadable ($reason); moved it to '$bad' and carried on. The game's registry folders are as that run left them."
        $null
    }
}

function Restore-RegistryState {
    # Puts the saved values back and removes the keys that were created, deepest first, stopping
    # at the first that is not empty. $Saved maps a subkey name to Existed/Value; $CreatedKeys are
    # relative to HKCU, shallowest first. A subkey that is already gone is not an error.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Key,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Saved,
        [string[]] $CreatedKeys = @()
    )

    foreach ($name in $Saved.Keys) {
        $path = "HKCU:\$Key\$name"
        if ($Saved[$name].Existed) {
            $value = if ($null -eq $Saved[$name].Value) { '' } else { $Saved[$name].Value }
            if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
            Set-Item -LiteralPath $path -Value $value
        } elseif (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Recurse -Force
        }
    }
    for ($i = $CreatedKeys.Count - 1; $i -ge 0; $i--) {
        $path = "HKCU:\$($CreatedKeys[$i])"
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $item = Get-Item -LiteralPath $path
        if ($item.SubKeyCount -gt 0 -or $item.ValueCount -gt 0) { break }
        try { Remove-Item -LiteralPath $path -Force } catch { break }
    }
}

function Restore-RegistryFromJournal {
    <#
    .SYNOPSIS
    Restores the registry from a journal left by a launcher that was killed, deletes the journal
    and returns the subkey names it restored. No journal: returns an empty array. A journal that
    cannot be parsed is moved to <path>.bad with a warning.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)] [string] $JournalPath)

    $journal = Read-RegistryJournal -JournalPath $JournalPath
    if (-not $journal) { return @() }

    Restore-RegistryState -Key $journal.Key -Saved $journal.Values -CreatedKeys $journal.CreatedKeys
    Remove-Item -LiteralPath $JournalPath -Force
    @($journal.Values.Keys)
}

function Test-JournalLauncherAlive {
    # True when the journal's pid is a running process started at the journal's processStart (within
    # 2 s), so a reused pid does not count. A process whose start time cannot be read counts as alive.
    # This process is never alive here: Invoke-WithGameRegistry refuses a nested run itself, so a
    # journal with this pid and start is one an earlier run in this shell left (its restore failed).
    param([Parameter(Mandatory)] $Journal)

    if ($Journal.Pid -eq $PID) { return $false }
    $process = Get-Process -Id $Journal.Pid -ErrorAction SilentlyContinue
    if (-not $process) { return $false }
    try {
        # StartTime is local time, but it keeps .NET's flag for the repeated hour when DST ends, so
        # ToUniversalTime() gives back the exact creation time then too (checked on pwsh 7 and 5.1).
        $started = $process.StartTime.ToUniversalTime()
    } catch {
        return $true
    }
    [math]::Abs(($started - $Journal.ProcessStart).TotalSeconds) -le 2
}

function Invoke-WithGameRegistry {
    <#
    .SYNOPSIS
    Runs a script block with the game's registry folders pointing at the copy, and restores the
    registry afterwards, also when the block throws. The values it replaces are first written to a
    journal, so the next start can restore them if this process is killed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $CopyDir,
        [Parameter(Mandatory)] [scriptblock] $ScriptBlock,
        # When given, a saved value that is not the GOG folder is warned about, whoever left it.
        [string] $GogDir,
        # Relative to HKCU.
        [string] $Key = 'Software\Mindscape\WarHammerFB',
        [string] $JournalPath = (Get-RegistryJournalPath),
        # Named in the journal, for the other launcher's messages.
        [string] $Launcher = 'run-game.ps1'
    )

    $Key = $Key.Trim('\')
    # [System.IO.File] resolves a relative path against the process's folder, not the session's.
    $JournalPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($JournalPath)

    # A run inside a run would find its own process's journal and take it for a dead one.
    if ($script:RegistryRunActive) {
        throw "a run of the game is already running in this process; nothing was changed"
    }

    # A journal from a launcher that is still running means two launchers at once: change nothing.
    # One from a launcher that is gone is healed first, so the values saved below are the real ones.
    $earlier = Read-RegistryJournal -JournalPath $JournalPath
    if ($earlier) {
        if (Test-JournalLauncherAlive -Journal $earlier) {
            throw "another launcher ($($earlier.Launcher), pid $($earlier.Pid)) is running on this game; nothing was changed. If no launcher is running, delete '$JournalPath'"
        }
        if (@(Restore-RegistryFromJournal -JournalPath $JournalPath).Count -gt 0) {
            Write-Warning "restored the registry from an earlier run ($($earlier.Launcher), pid $($earlier.Pid)) that was killed"
        }
    }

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
    $segments = $Key -split '\\'
    $pathKeys = for ($i = 1; $i -le $segments.Count; $i++) { 'HKCU:\' + ($segments[0..($i - 1)] -join '\') }
    $pathExisted = @{}
    foreach ($p in $pathKeys) { $pathExisted[$p] = Test-Path -LiteralPath $p }
    # Relative to HKCU, as the journal keeps them.
    $createdKeys = @($pathKeys | Where-Object { -not $pathExisted[$_] } | ForEach-Object { $_.Substring('HKCU:\'.Length) })

    $saved = [ordered]@{}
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

    # The journal goes to disk, atomically, before the first registry write.
    $journalValues = [ordered]@{}
    foreach ($name in $saved.Keys) {
        $journalValues[$name] = [ordered]@{ existed = $saved[$name].Existed; value = $saved[$name].Value }
    }
    $journalText = [ordered]@{
        version      = 1
        launcher     = $Launcher
        pid          = $PID
        processStart = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
        runDir       = $CopyDir
        key          = $Key
        values       = $journalValues
        createdKeys  = $createdKeys
    } | ConvertTo-Json -Depth 5
    $journalFolder = Split-Path -Parent $JournalPath
    if ($journalFolder) { New-Item -ItemType Directory -Path $journalFolder -Force | Out-Null }
    # The temp file is named as hr names its own, '<journal>.<pid>.tmp': two launchers starting at
    # once never write the same one, and hr sweeps one left by a killed launcher once it is a minute
    # old (a write and a move take milliseconds, so never one in use).
    $temp = "$JournalPath.$PID.tmp"
    try {
        [System.IO.File]::WriteAllText($temp, $journalText, [System.Text.UTF8Encoding]::new($false))
    } catch {
        throw "cannot write the registry journal '$temp' ($($_.Exception.Message)); nothing was changed"
    }
    # File.Move never replaces a file, as hr's create does not: a journal another launcher wrote
    # since the check above is left as it is, and this run stops.
    try {
        [System.IO.File]::Move($temp, $JournalPath)
    } catch {
        $reason = $_.Exception.Message
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $JournalPath) {
            throw "another launcher wrote '$JournalPath' while this one was starting; nothing was changed"
        }
        throw "cannot write the registry journal '$JournalPath' ($reason); nothing was changed"
    }

    $script:RegistryRunActive = $true
    try {
        foreach ($name in $folders.Keys) {
            $path = "HKCU:\$Key\$name"
            if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
            Set-Item -LiteralPath $path -Value $folders[$name]
        }
        & $ScriptBlock
    } finally {
        try {
            Restore-RegistryState -Key $Key -Saved $saved -CreatedKeys $createdKeys
            # Only after the restore: a journal that survives a failed restore is the next start's way back.
            Remove-Item -LiteralPath $JournalPath -Force -ErrorAction SilentlyContinue
        } finally {
            $script:RegistryRunActive = $false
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

Export-ModuleMember -Function Sync-GameCopy, Test-OriginalWing, Install-PatchIntoCopy, Invoke-WithGameRegistry, Get-RegistryJournalPath, Restore-RegistryFromJournal, Remove-GameFonts, Get-BuildStamp
