BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\..\tools\GameCopy.psm1') -Force

    function New-TestFile([string] $Path, [string] $Content, [datetime] $Utc = [datetime]::UtcNow) {
        New-Item -ItemType Directory -Path (Split-Path $Path) -Force | Out-Null
        Set-Content -LiteralPath $Path -Value $Content -NoNewline
        (Get-Item -LiteralPath $Path).LastWriteTimeUtc = $Utc
    }

    function Get-Text([string] $Path) { Get-Content -Raw -LiteralPath $Path }

    function Get-Hash([string] $Path) {
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }

    # Writes a registry journal (format v1) by hand, as a launcher that was killed would have left it.
    # -Values maps a subkey name to @{ existed = <bool>; value = <string or $null> }.
    function New-TestJournal {
        param(
            [Parameter(Mandatory)] [string] $Path,
            [Parameter(Mandatory)] [string] $Key,
            [Parameter(Mandatory)] [Alias('Pid')] [int] $ProcessId,
            [Parameter(Mandatory)] [datetime] $Start,
            [Parameter(Mandatory)] [hashtable] $Values,
            [string[]] $CreatedKeys = @()
        )
        $journal = [ordered]@{
            version      = 1
            launcher     = 'test-launcher'
            pid          = $ProcessId
            processStart = $Start.ToUniversalTime().ToString('o')
            runDir       = 'C:\copy'
            key          = $Key
            values       = $Values
            createdKeys  = @($CreatedKeys)
        }
        New-Item -ItemType Directory -Path (Split-Path $Path) -Force | Out-Null
        [System.IO.File]::WriteAllText($Path, ($journal | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
    }

    function Set-TestRegistryValue([string] $Path, [string] $Value) {
        New-Item -Path $Path -Force | Out-Null
        Set-Item -LiteralPath $Path -Value $Value
    }
}

AfterAll {
    Remove-Module GameCopy -ErrorAction SilentlyContinue
}

Describe 'Sync-GameCopy' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $gog = Join-Path $root 'gog'
        $copy = Join-Path $root 'copy'
        $old = [datetime]::new(2020, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
        New-TestFile (Join-Path $gog 'WHSHR.EXE') 'exe' $old
        New-TestFile (Join-Path $gog 'FILE\a.dat') 'a' $old
        New-TestFile (Join-Path $gog 'wing32.dll') 'wing' $old
        New-TestFile (Join-Path $gog 'wing32_orig.dll') 'orig' $old
        New-TestFile (Join-Path $gog 'horned-rat.ini') 'gog ini' $old
        New-TestFile (Join-Path $gog 'horned-rat.log') 'gog log' $old
    }

    It 'copies a new game and skips the patch files and logs' {
        (Sync-GameCopy -GogDir $gog -CopyDir $copy | Sort-Object) | Should -Be @('FILE/a.dat', 'WHSHR.EXE')
        Join-Path $copy 'FILE\a.dat' | Should -Exist
        Join-Path $copy 'wing32.dll' | Should -Not -Exist
        Join-Path $copy 'wing32_orig.dll' | Should -Not -Exist
        Join-Path $copy 'horned-rat.ini' | Should -Not -Exist
        Join-Path $copy 'horned-rat.log' | Should -Not -Exist
    }

    It 'preserves timestamps' {
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Out-Null
        (Get-Item (Join-Path $copy 'FILE\a.dat')).LastWriteTimeUtc | Should -Be $old
    }

    It 'copies nothing the second time' {
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Out-Null
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Should -BeNullOrEmpty
    }

    It 'a file the game changed in the copy is kept' {
        New-TestFile (Join-Path $gog 'SAVE\s1.sav') 'gog save' $old
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Out-Null
        New-TestFile (Join-Path $copy 'SAVE\s1.sav') 'game save' $old.AddDays(10)
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Should -BeNullOrEmpty
        Get-Text (Join-Path $copy 'SAVE\s1.sav') | Should -Be 'game save'
    }

    It 'a newer GOG file is copied again' {
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Out-Null
        New-TestFile (Join-Path $gog 'FILE\a.dat') 'a v2' $old.AddDays(10)
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Should -Be @('FILE/a.dat')
        Get-Text (Join-Path $copy 'FILE\a.dat') | Should -Be 'a v2'
    }

    It 'the copy''s own ini is never overwritten' {
        New-TestFile (Join-Path $copy 'horned-rat.ini') 'my ini' $old.AddDays(-10)
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Out-Null
        Get-Text (Join-Path $copy 'horned-rat.ini') | Should -Be 'my ini'
    }

    It 'skips every top-level horned-rat.* file, whatever the case or extension' {
        New-TestFile (Join-Path $gog 'Horned-Rat.bak') 'bak' $old
        New-TestFile (Join-Path $gog 'FILE\horned-rat.bak') 'nested bak' $old
        $copied = @(Sync-GameCopy -GogDir $gog -CopyDir $copy)
        $copied | Should -Not -Contain 'Horned-Rat.bak'
        $copied | Should -Contain 'FILE/horned-rat.bak'
        Join-Path $copy 'Horned-Rat.bak' | Should -Not -Exist
    }


    It 'only skips the patch names at the top level' {
        New-TestFile (Join-Path $gog 'sub\wing32.dll') 'nested' $old
        Sync-GameCopy -GogDir $gog -CopyDir $copy | Should -Contain 'sub/wing32.dll'
    }
}

Describe 'Install-PatchIntoCopy' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $gog = Join-Path $root 'gog'
        $copy = Join-Path $root 'copy'
        $source = Join-Path $root 'proxy.dll'
        New-TestFile (Join-Path $gog 'wing32.dll') 'original wing'
        New-TestFile $source 'proxy wing'
        New-Item -ItemType Directory -Path $copy | Out-Null
    }

    It 'puts the original WinG aside and the patch in place' {
        Install-PatchIntoCopy -GogDir $gog -CopyDir $copy -SourceDll $source `
            -OriginalWingHash (Get-Hash (Join-Path $gog 'wing32.dll'))
        Get-Text (Join-Path $copy 'wing32_orig.dll') | Should -Be 'original wing'
        Get-Text (Join-Path $copy 'wing32.dll') | Should -Be 'proxy wing'
    }

    It 'replaces a patch left in the copy by an earlier run' {
        New-TestFile (Join-Path $copy 'wing32.dll') 'old proxy'
        Install-PatchIntoCopy -GogDir $gog -CopyDir $copy -SourceDll $source `
            -OriginalWingHash (Get-Hash (Join-Path $gog 'wing32.dll'))
        Get-Text (Join-Path $copy 'wing32.dll') | Should -Be 'proxy wing'
    }

    It 'a patched GOG install is refused' {
        { Install-PatchIntoCopy -GogDir $gog -CopyDir $copy -SourceDll $source -OriginalWingHash ('0' * 64) } |
            Should -Throw '*not the original WinG*'
        Join-Path $copy 'wing32.dll' | Should -Not -Exist
        Join-Path $copy 'wing32_orig.dll' | Should -Not -Exist
    }
}

Describe 'Invoke-WithGameRegistry' {
    BeforeEach {
        $base = "Software\HornedRatTest\$([guid]::NewGuid())"
        $key = "$base\WarHammFB"
        $copy = Join-Path $TestDrive ([guid]::NewGuid())
        # Never the real journal under %USERPROFILE%.
        $journal = Join-Path $TestDrive 'journal.json'
        $PSDefaultParameterValues['Invoke-WithGameRegistry:JournalPath'] = $journal
        $PSDefaultParameterValues['Restore-RegistryFromJournal:JournalPath'] = $journal
    }

    AfterEach {
        $PSDefaultParameterValues.Remove('Invoke-WithGameRegistry:JournalPath')
        $PSDefaultParameterValues.Remove('Restore-RegistryFromJournal:JournalPath')
        Remove-Item -LiteralPath 'HKCU:\Software\HornedRatTest' -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -Path "$TestDrive\journal.json*" -Force -ErrorAction SilentlyContinue
    }

    BeforeAll {
        # A live process that is not this one stands in for another launcher: a journal with this
        # process's own pid is one it left itself.
        $other = Start-Process -FilePath (Get-Process -Id $PID).Path -PassThru -WindowStyle Hidden `
            -ArgumentList '-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 600'
    }

    AfterAll {
        Stop-Process -Id $other.Id -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath 'HKCU:\Software\HornedRatTest' -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'points the path subkeys at the copy during the run' {
        $seen = Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock {
            [pscustomobject]@{
                Install = (Get-Item "HKCU:\$key\InstallDir").GetValue('')
                Local   = (Get-Item "HKCU:\$key\LocalDir").GetValue('')
                Remote  = (Get-Item "HKCU:\$key\RemoteDir").GetValue('')
                Save    = (Get-Item "HKCU:\$key\SaveDir").GetValue('')
                Update  = (Get-Item "HKCU:\$key\UpdateDir").GetValue('')
            }
        }
        $seen.Install | Should -Be $copy
        $seen.Local | Should -Be (Join-Path $copy 'FILE')
        $seen.Remote | Should -Be (Join-Path $copy 'REMOTE')
        $seen.Save | Should -Be (Join-Path $copy 'SAVE')
        $seen.Update | Should -Be (Join-Path $copy 'Update')
    }

    It 'returns the script block output' {
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 42 } | Should -Be 42
    }

    It 'the registry is restored when the run throws' {
        New-Item -Path "HKCU:\$key\SaveDir" -Force | Out-Null
        Set-Item -LiteralPath "HKCU:\$key\SaveDir" -Value 'C:\old'
        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { throw 'boom' } } | Should -Throw '*boom*'
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\old'
        "HKCU:\$key\LocalDir" | Should -Not -Exist
    }

    It 'warns when a saved value already points into the copy' {
        New-Item -Path "HKCU:\$key\SaveDir" -Force | Out-Null
        Set-Item -LiteralPath "HKCU:\$key\SaveDir" -Value (Join-Path $copy 'SAVE')
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        "$warned" | Should -BeLike '*earlier run did not restore*'
    }

    It 'does not warn when the saved values point at the GOG install' {
        New-Item -Path "HKCU:\$key\SaveDir" -Force | Out-Null
        Set-Item -LiteralPath "HKCU:\$key\SaveDir" -Value 'C:\gog\SAVE'
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        $warned | Should -BeNullOrEmpty
    }

    It 'with -GogDir, warns about a saved value that is not the GOG folder, and still restores it' {
        New-Item -Path "HKCU:\$key\SaveDir" -Force | Out-Null
        Set-Item -LiteralPath "HKCU:\$key\SaveDir" -Value 'C:\elsewhere\SAVE'
        Invoke-WithGameRegistry -CopyDir $copy -GogDir 'C:\gog' -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        "$warned" | Should -BeLike "*points at 'C:\elsewhere\SAVE'*'C:\gog\SAVE'*"
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\elsewhere\SAVE'
    }

    It 'with -GogDir, does not warn when the saved value is the GOG folder (case, trailing slash)' -ForEach @('C:\gog\SAVE\', 'c:\GOG\save') {
        New-Item -Path "HKCU:\$key\SaveDir" -Force | Out-Null
        Set-Item -LiteralPath "HKCU:\$key\SaveDir" -Value $_
        Invoke-WithGameRegistry -CopyDir $copy -GogDir 'C:\gog' -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        $warned | Should -BeNullOrEmpty
    }

    It 'without -GogDir, a sibling folder that merely shares the copy prefix does not warn' {
        New-Item -Path "HKCU:\$key\SaveDir" -Force | Out-Null
        Set-Item -LiteralPath "HKCU:\$key\SaveDir" -Value ("$copy" + '2\SAVE')
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        $warned | Should -BeNullOrEmpty
    }

    It 'keys the run created are removed, older ones stay' {
        New-Item -Path "HKCU:\$base" -Force | Out-Null
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } | Out-Null
        "HKCU:\$base" | Should -Exist
        "HKCU:\$key" | Should -Not -Exist
    }

    It 'writes the journal before redirecting and deletes it after a clean run' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\gog\SAVE'
        $seen = Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock {
            [pscustomobject]@{
                Redirected = (Get-Item "HKCU:\$key\SaveDir").GetValue('')
                Exists     = Test-Path -LiteralPath $journal
                Raw        = [System.IO.File]::ReadAllBytes($journal)
                Json       = (Get-Content -Raw -LiteralPath $journal | ConvertFrom-Json)
            }
        }
        $seen.Redirected | Should -Be (Join-Path $copy 'SAVE')
        $seen.Exists | Should -BeTrue
        # UTF-8 without a BOM.
        $seen.Raw[0] | Should -Be ([byte][char] '{')
        $seen.Json.version | Should -Be 1
        $seen.Json.pid | Should -Be $PID
        $seen.Json.launcher | Should -Be 'run-game.ps1'
        $seen.Json.runDir | Should -Be $copy
        $seen.Json.key | Should -Be $key
        ([datetime] $seen.Json.processStart).ToUniversalTime() |
            Should -Be (Get-Process -Id $PID).StartTime.ToUniversalTime()
        $seen.Json.values.SaveDir.existed | Should -BeTrue
        $seen.Json.values.SaveDir.value | Should -Be 'C:\gog\SAVE'
        $seen.Json.values.LocalDir.existed | Should -BeFalse
        $seen.Json.values.LocalDir.value | Should -BeNullOrEmpty
        @($seen.Json.values.PSObject.Properties.Name) | Should -Be @('InstallDir', 'LocalDir', 'RemoteDir', 'SaveDir', 'UpdateDir')
        # The test made the key before the run, so the run created none of the keys on its path.
        @($seen.Json.createdKeys) | Should -Not -Contain $key
        @($seen.Json.createdKeys) | Should -Not -Contain $base
        $journal | Should -Not -Exist
    }

    It 'journals the keys the run creates, shallowest first, and not the older ones' {
        $seen = Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock {
            Get-Content -Raw -LiteralPath $journal | ConvertFrom-Json
        }
        $created = @($seen.createdKeys)
        $created | Should -Not -Contain 'Software'
        $created[-2..-1] | Should -Be @($base, $key)
    }

    It 'the journal is on disk before the first registry write' {
        Set-TestRegistryValue "HKCU:\$key\InstallDir" 'C:\gog'
        $observed = @{ JournalExisted = $null; Json = $null }
        $probe = $journal
        # The first redirect write throws, so nothing is written; the restore's Set-Item calls are no-ops.
        Mock -ModuleName GameCopy Set-Item { }
        Mock -ModuleName GameCopy Set-Item {
            $observed.JournalExisted = Test-Path -LiteralPath $probe
            if ($observed.JournalExisted) { $observed.Json = Get-Content -Raw -LiteralPath $probe | ConvertFrom-Json }
            throw 'first redirect write failed'
        }.GetNewClosure() -ParameterFilter { $Value -eq $copy }

        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } } | Should -Throw '*first redirect write failed*'

        $observed.JournalExisted | Should -BeTrue
        $observed.Json.values.InstallDir.value | Should -Be 'C:\gog'
        # The failed run is still restored and its journal deleted.
        (Get-Item "HKCU:\$key\InstallDir").GetValue('') | Should -Be 'C:\gog'
        $journal | Should -Not -Exist
    }

    It 'a non-ASCII path survives the journal round trip byte for byte' {
        $path = 'C:\Spiele\M' + [char] 0xFC + 'll\' + [char] 0x4E2D + [char] 0x6587 + '\SAVE'
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        New-TestJournal -Path $journal -Key $key -Pid ([int]::MaxValue) -Start ([datetime]::UtcNow) -Values @{
            SaveDir = @{ existed = $true; value = $path }
        }
        # What the writer produces: UTF-8 without a BOM.
        $bytes = [System.IO.File]::ReadAllBytes($journal)
        $bytes[0] | Should -Be ([byte][char] '{')
        [System.Text.Encoding]::UTF8.GetString($bytes) | Should -BeLike ('*M' + [char] 0xFC + 'll*')

        Restore-RegistryFromJournal -JournalPath $journal | Should -Be @('SaveDir')
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -BeExactly $path
    }

    It 'deletes the journal when the run throws, after restoring' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\gog\SAVE'
        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { throw 'boom' } } | Should -Throw '*boom*'
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\gog\SAVE'
        $journal | Should -Not -Exist
    }

    It 'restores the registry from a dead launcher''s journal, warns, and deletes it' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        Set-TestRegistryValue "HKCU:\$key\LocalDir" 'C:\copy\FILE'
        New-TestJournal -Path $journal -Key $key -Pid ([int]::MaxValue) -Start ([datetime]::UtcNow) -Values @{
            SaveDir  = @{ existed = $true; value = 'C:\gog\SAVE' }
            LocalDir = @{ existed = $false; value = $null }
        }
        $state = @{ Ran = $false }
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock {
            $state.Ran = $true
            # The heal happens before the run's own redirect is saved.
            (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be (Join-Path $copy 'SAVE')
        } -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        $state.Ran | Should -BeTrue
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\gog\SAVE'
        "HKCU:\$key\LocalDir" | Should -Not -Exist
        @($warned) | Should -HaveCount 1
        "$warned" | Should -BeLike '*restored the registry from an earlier run (test-launcher, pid 2147483647) that was killed*'
        $journal | Should -Not -Exist
    }

    It 'refuses to start when the journal''s launcher is alive' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        New-TestJournal -Path $journal -Key $key -Pid $other.Id -Start $other.StartTime -Values @{
            SaveDir = @{ existed = $true; value = 'C:\gog\SAVE' }
        }
        $before = Get-Text $journal
        $state = @{ Ran = $false }
        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { $state.Ran = $true } } |
            Should -Throw "*another launcher (test-launcher, pid $($other.Id)) is running on this game; nothing was changed*"
        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { $state.Ran = $true } } |
            Should -Throw "*If no launcher is running, delete '$journal'*"
        $state.Ran | Should -BeFalse
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\copy\SAVE'
        "HKCU:\$key\LocalDir" | Should -Not -Exist
        Get-Text $journal | Should -Be $before
    }

    It 'a start time within two seconds still counts as the same process' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        New-TestJournal -Path $journal -Key $key -Pid $other.Id -Start $other.StartTime.AddSeconds(1.5) -Values @{
            SaveDir = @{ existed = $true; value = 'C:\gog\SAVE' }
        }
        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } } | Should -Throw '*another launcher*'
    }

    It 'a processStart without a zone is read as UTC, so a live launcher is not judged dead' {
        # Written raw, as the Python launcher might: no Z. pwsh 7 turns this into a [datetime] of Kind
        # Unspecified, which must not be read as local time (off by the UTC offset on any other zone).
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        $stamp = $other.StartTime.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffffff', [cultureinfo]::InvariantCulture)
        $raw = '{"version":1,"launcher":"test-launcher","pid":' + $other.Id + ',"processStart":"' + $stamp + '","runDir":"C:\\copy","key":"' +
            $key.Replace('\', '\\') + '","values":{"SaveDir":{"existed":true,"value":"C:\\gog\\SAVE"}},"createdKeys":[]}'
        New-Item -ItemType Directory -Path (Split-Path $journal) -Force | Out-Null
        [System.IO.File]::WriteAllText($journal, $raw, [System.Text.UTF8Encoding]::new($false))
        $state = @{ Ran = $false }
        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { $state.Ran = $true } } | Should -Throw '*another launcher*'
        $state.Ran | Should -BeFalse
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\copy\SAVE'
        $journal | Should -Exist
    }

    It 'a journal with <Name> pid is moved aside with a warning and does not block a start' -ForEach @(
        @{ Name = 'a missing'; PidJson = '' }
        @{ Name = 'a null'; PidJson = '"pid":null,' }
        @{ Name = 'a zero'; PidJson = '"pid":0,' }
        @{ Name = 'a negative'; PidJson = '"pid":-5,' }
    ) {
        $raw = '{"version":1,"launcher":"test-launcher",' + $PidJson + '"processStart":"' + [datetime]::UtcNow.ToString('o') +
            '","runDir":"C:\\copy","key":"' + $key.Replace('\', '\\') +
            '","values":{"SaveDir":{"existed":true,"value":"C:\\gog\\SAVE"}},"createdKeys":[]}'
        New-Item -ItemType Directory -Path (Split-Path $journal) -Force | Out-Null
        [System.IO.File]::WriteAllText($journal, $raw, [System.Text.UTF8Encoding]::new($false))
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue |
            Should -Be 1
        "$journal.bad" | Should -Exist
        "$warned" | Should -BeLike '*unreadable*no valid pid*'
        $journal | Should -Not -Exist
    }

    It 'a pid that is alive but started at another time counts as dead' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        New-TestJournal -Path $journal -Key $key -Pid $other.Id -Start $other.StartTime.AddDays(-1) -Values @{
            SaveDir = @{ existed = $true; value = 'C:\gog\SAVE' }
        }
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        "$warned" | Should -BeLike '*restored the registry from an earlier run*'
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\gog\SAVE'
        $journal | Should -Not -Exist
    }

    It 'heals a journal this process left itself (its restore failed) instead of refusing' {
        # Same pid, same start: no other launcher, only an earlier run in this shell.
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        New-TestJournal -Path $journal -Key $key -Pid $PID -Start (Get-Process -Id $PID).StartTime -Values @{
            SaveDir = @{ existed = $true; value = 'C:\gog\SAVE' }
        }
        $state = @{ Ran = $false }
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { $state.Ran = $true } `
            -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        $state.Ran | Should -BeTrue
        "$warned" | Should -BeLike "*restored the registry from an earlier run (test-launcher, pid $PID)*"
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\gog\SAVE'
        $journal | Should -Not -Exist
    }

    It 'refuses a nested run in the same process and leaves the outer run alone' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\gog\SAVE'
        $seen = Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock {
            $message = try {
                Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 'the inner run ran' }
            } catch { $_.Exception.Message }
            [pscustomobject]@{
                Message    = $message
                Redirected = (Get-Item "HKCU:\$key\SaveDir").GetValue('')
                Journal    = Test-Path -LiteralPath $journal
            }
        }
        $seen.Message | Should -BeLike '*already running in this process*nothing was changed*'
        $seen.Redirected | Should -Be (Join-Path $copy 'SAVE')
        $seen.Journal | Should -BeTrue
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\gog\SAVE'
        $journal | Should -Not -Exist
    }

    It 'writes through a temp file of its own, leaving another writer''s alone' {
        # An older run-game.ps1, mid-write on the fixed name '<journal>.tmp', holds it open.
        $foreign = "$journal.tmp"
        Set-Content -LiteralPath $foreign -Value 'theirs' -NoNewline
        $hold = [System.IO.File]::Open($foreign, 'Open', 'Read', 'None')
        try {
            $seen = Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock {
                Get-Content -Raw -LiteralPath $journal | ConvertFrom-Json
            }
        } finally {
            $hold.Dispose()
        }
        $seen.pid | Should -Be $PID
        Get-Text $foreign | Should -Be 'theirs'
        @(Get-ChildItem -LiteralPath $TestDrive -Filter 'journal.json.*.tmp') | Should -HaveCount 0
    }

    It 'names its temp file after its pid, as hr does, and changes nothing when it cannot write it' {
        # hr sweeps '<journal>.<digits>.tmp' only once it is a minute old, so never one in use.
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\gog\SAVE'
        $ours = "$journal.$PID.tmp"
        Set-Content -LiteralPath $ours -Value 'held' -NoNewline
        $hold = [System.IO.File]::Open($ours, 'Open', 'Read', 'None')
        $state = @{ Ran = $false }
        try {
            { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { $state.Ran = $true } } |
                Should -Throw '*cannot write the registry journal*nothing was changed*'
        } finally {
            $hold.Dispose()
        }
        $state.Ran | Should -BeFalse
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\gog\SAVE'
        $journal | Should -Not -Exist
    }

    It 'never replaces a journal another launcher wrote after the check, and changes nothing' {
        # hr creates its journal in the instant between this run's check and its own write.
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\gog\SAVE'
        New-TestJournal -Path $journal -Key $key -Pid $other.Id -Start $other.StartTime -Values @{
            SaveDir = @{ existed = $true; value = 'C:\gog\SAVE' }
        }
        $before = Get-Text $journal
        Mock -ModuleName GameCopy Read-RegistryJournal { $null }
        $state = @{ Ran = $false }
        { Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { $state.Ran = $true } } |
            Should -Throw '*another launcher wrote*while this one was starting; nothing was changed*'
        $state.Ran | Should -BeFalse
        Get-Text $journal | Should -Be $before
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\gog\SAVE'
        @(Get-ChildItem -LiteralPath $TestDrive -Filter 'journal.json.*.tmp') | Should -HaveCount 0
    }

    It 'moves an unreadable journal aside and carries on' {
        Set-Content -LiteralPath $journal -Value 'not json' -NoNewline
        Invoke-WithGameRegistry -CopyDir $copy -Key $key -ScriptBlock { 1 } -WarningVariable warned -WarningAction SilentlyContinue |
            Should -Be 1
        "$journal.bad" | Should -Exist
        Get-Text "$journal.bad" | Should -Be 'not json'
        "$warned" | Should -BeLike '*unreadable*'
        $journal | Should -Not -Exist
    }

    It 'moves aside a journal whose created keys are not on its key''s path, and touches nothing' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        New-TestJournal -Path $journal -Key $key -Pid ([int]::MaxValue) -Start ([datetime]::UtcNow) -CreatedKeys @('Software\Elsewhere') -Values @{
            SaveDir = @{ existed = $true; value = 'C:\gog\SAVE' }
        }
        Restore-RegistryFromJournal -JournalPath $journal -WarningVariable warned -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        "$journal.bad" | Should -Exist
        "$warned" | Should -BeLike '*unreadable*'
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'C:\copy\SAVE'
    }

    It 'moves aside a journal that names a subkey the game does not use' {
        New-TestJournal -Path $journal -Key $key -Pid ([int]::MaxValue) -Start ([datetime]::UtcNow) -Values @{
            Elsewhere = @{ existed = $false; value = $null }
        }
        Restore-RegistryFromJournal -JournalPath $journal -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        "$journal.bad" | Should -Exist
    }

    It 'a journal naming a subkey that is gone restores without error' -ForEach @(
        @{ Existed = $true; Expect = 'C:\gog\SAVE' }
        @{ Existed = $false; Expect = $null }
    ) {
        New-TestJournal -Path $journal -Key $key -Pid ([int]::MaxValue) -Start ([datetime]::UtcNow) -CreatedKeys @($base, $key) -Values @{
            SaveDir = @{ existed = $Existed; value = if ($Existed) { 'C:\gog\SAVE' } else { $null } }
        }
        $restored = Restore-RegistryFromJournal -JournalPath $journal
        $restored | Should -Be @('SaveDir')
        if ($Existed) {
            (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be $Expect
        } else {
            "HKCU:\$key\SaveDir" | Should -Not -Exist
        }
        $journal | Should -Not -Exist
    }

    It 'restoring removes the keys the dead run created, deepest first, and stops at one that is not empty' {
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'C:\copy\SAVE'
        Set-ItemProperty -LiteralPath "HKCU:\$base" -Name 'other' -Value 'someone else'
        New-TestJournal -Path $journal -Key $key -Pid ([int]::MaxValue) -Start ([datetime]::UtcNow) -CreatedKeys @('Software\HornedRatTest', $base, $key) -Values @{
            SaveDir = @{ existed = $false; value = $null }
        }
        Restore-RegistryFromJournal -JournalPath $journal | Should -Be @('SaveDir')
        "HKCU:\$key" | Should -Not -Exist
        "HKCU:\$base" | Should -Exist
        'HKCU:\Software\HornedRatTest' | Should -Exist
    }

    It 'restoring with no journal does nothing' {
        Restore-RegistryFromJournal -JournalPath $journal | Should -BeNullOrEmpty
    }

    It 'the golden file has the bytes of hr''s copy' {
        # The decompilation repo's tools/tests/fixtures/registry-journal-v1.json, LF line ends and
        # all; .gitattributes keeps a checkout from turning them into CRLF.
        Get-Hash (Join-Path $PSScriptRoot 'fixtures\registry-journal-v1.json') |
            Should -Be '2076673784e26fb8d3bfea928ba7f5d601e8a417647492c8a8bedae76d04bc99'
    }

    It 'reads the golden file as it is' {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures\registry-journal-v1.json') -Destination $journal
        $read = & (Get-Module GameCopy) { param($Path) Read-RegistryJournal -JournalPath $Path } $journal
        $read.Launcher | Should -BeExactly 'run-game.ps1'
        $read.Pid | Should -Be 1234
        $read.ProcessStart.Kind | Should -Be ([DateTimeKind]::Utc)
        $read.ProcessStart | Should -Be ([datetime]::new(2026, 12, 19, 15, 0, 0, [DateTimeKind]::Utc))
        $read.RunDir | Should -BeExactly 'C:\copy'
        $read.Key | Should -BeExactly 'Software\Mindscape\WarHammerFB'
        @($read.Values.Keys) | Should -Be @('InstallDir', 'LocalDir')
        $read.Values.InstallDir.Existed | Should -BeTrue
        $read.Values.InstallDir.Value | Should -BeExactly 'C:\gog'
        $read.Values.LocalDir.Existed | Should -BeFalse
        $read.Values.LocalDir.Value | Should -BeNullOrEmpty
        $read.CreatedKeys | Should -Be @('Software\Mindscape', 'Software\Mindscape\WarHammerFB')
        "$journal.bad" | Should -Not -Exist
    }

    It 'restores from the golden file' {
        # Its bytes as they are, except the real game key, which a test must never act on.
        $text = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'fixtures\registry-journal-v1.json'))
        $gameKey = '"Software\\Mindscape\\WarHammerFB"'
        $gameParent = '"Software\\Mindscape"'
        ([regex]::Matches($text, [regex]::Escape($gameKey))).Count | Should -Be 2
        ([regex]::Matches($text, [regex]::Escape($gameParent))).Count | Should -Be 1
        $text = $text.Replace($gameKey, '"' + $key.Replace('\', '\\') + '"').Replace($gameParent, '"' + $base.Replace('\', '\\') + '"')
        [System.IO.File]::WriteAllText($journal, $text, [System.Text.UTF8Encoding]::new($false))
        Set-TestRegistryValue "HKCU:\$key\InstallDir" 'C:\copy'
        Set-TestRegistryValue "HKCU:\$key\LocalDir" 'C:\copy\FILE'
        Set-TestRegistryValue "HKCU:\$key\SaveDir" 'not in the journal'

        Restore-RegistryFromJournal -JournalPath $journal | Should -Be @('InstallDir', 'LocalDir')
        (Get-Item "HKCU:\$key\InstallDir").GetValue('') | Should -Be 'C:\gog'
        "HKCU:\$key\LocalDir" | Should -Not -Exist
        (Get-Item "HKCU:\$key\SaveDir").GetValue('') | Should -Be 'not in the journal'
        $journal | Should -Not -Exist
    }
}

Describe 'Get-RegistryJournalPath' {
    It 'is the given path' {
        Get-RegistryJournalPath -Path 'X:\somewhere\j.json' | Should -Be 'X:\somewhere\j.json'
    }

    It 'defaults to one fixed per-user file in the home folder, not under LOCALAPPDATA' {
        # hr runs under the Microsoft Store's Python, whose writes under %LOCALAPPDATA% go to a
        # private copy this script never sees; the home folder is the same for both.
        Get-RegistryJournalPath | Should -Be (Join-Path $env:USERPROFILE '.horned-rat\registry-journal.json')
    }
}

Describe 'Test-OriginalWing' {
    It 'is true for the original and false for anything else' {
        $dir = Join-Path $TestDrive ([guid]::NewGuid())
        New-TestFile (Join-Path $dir 'wing32.dll') 'wing'
        $hash = Get-Hash (Join-Path $dir 'wing32.dll')
        Test-OriginalWing -GogDir $dir -OriginalWingHash $hash | Should -BeTrue
        Test-OriginalWing -GogDir $dir -OriginalWingHash ('0' * 64) | Should -BeFalse
    }
}

Describe 'Remove-GameFonts' {
    It 'removes every registration of every font' {
        $copy = Join-Path $TestDrive ([guid]::NewGuid())
        New-TestFile (Join-Path $copy 'A.FON') 'f'
        New-TestFile (Join-Path $copy 'sub\b.fon') 'f'
        New-TestFile (Join-Path $copy 'c.txt') 'not a font'
        $script:calls = @{}
        $remover = {
            param($path)
            $script:calls[$path] = 1 + [int]$script:calls[$path]
            $script:calls[$path] -le 2
        }
        Remove-GameFonts -CopyDir $copy -Remover $remover | Should -Be 4
        $script:calls.Count | Should -Be 2
        $script:calls.Keys | Where-Object { $_ -like '*c.txt' } | Should -BeNullOrEmpty
    }

    It 'gives up after 64 registrations of one font' {
        $copy = Join-Path $TestDrive ([guid]::NewGuid())
        New-TestFile (Join-Path $copy 'A.FON') 'f'
        Remove-GameFonts -CopyDir $copy -Remover { $true } | Should -Be 64
    }

    It 'removes nothing when there are no fonts' {
        $copy = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $copy | Out-Null
        Remove-GameFonts -CopyDir $copy -Remover { $true } | Should -Be 0
    }
}

Describe 'Get-BuildStamp' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $copy = Join-Path $root 'copy'
        $proxy = Join-Path $root 'proxy.dll'
        New-TestFile $proxy 'proxy wing'
    }

    It 'reports equal patch and installed hashes after the patch is installed' {
        $gog = Join-Path $root 'gog'
        New-TestFile (Join-Path $gog 'wing32.dll') 'original wing'
        Install-PatchIntoCopy -GogDir $gog -CopyDir $copy -SourceDll $proxy -OriginalWingHash (Get-Hash (Join-Path $gog 'wing32.dll'))
        $stamp = Get-BuildStamp -CopyDir $copy -SourceDll $proxy
        $stamp.PatchSha256 | Should -Be (Get-Hash $proxy)
        $stamp.InstalledSha256 | Should -Be $stamp.PatchSha256
        $stamp.PatchSha256 | Should -Match '^[0-9a-f]{64}$'
    }

    It 'reports a different installed hash when the copy holds other bytes' {
        New-TestFile (Join-Path $copy 'wing32.dll') 'something else'
        $stamp = Get-BuildStamp -CopyDir $copy -SourceDll $proxy
        $stamp.InstalledSha256 | Should -Be (Get-Hash (Join-Path $copy 'wing32.dll'))
        $stamp.InstalledSha256 | Should -Not -Be $stamp.PatchSha256
    }

    It 'calls a GAMEF.DLL with the given GOG hash GOG, in lower case hex' {
        New-TestFile (Join-Path $copy 'wing32.dll') 'x'
        New-TestFile (Join-Path $copy 'GAMEF.DLL') 'gog gamef'
        $hash = Get-Hash (Join-Path $copy 'GAMEF.DLL')
        $stamp = Get-BuildStamp -CopyDir $copy -SourceDll $proxy -GogGamefSha256 $hash.ToUpperInvariant()
        $stamp.GamefSha256 | Should -Be $hash
        $stamp.GamefKind | Should -Be 'GOG'
    }

    It 'calls any other GAMEF.DLL rebuilt' {
        New-TestFile (Join-Path $copy 'wing32.dll') 'x'
        New-TestFile (Join-Path $copy 'GAMEF.DLL') 'my own build'
        $stamp = Get-BuildStamp -CopyDir $copy -SourceDll $proxy -GogGamefSha256 ('0' * 64)
        $stamp.GamefKind | Should -Be 'rebuilt'
        $stamp.GamefSha256 | Should -Be (Get-Hash (Join-Path $copy 'GAMEF.DLL'))
    }

    It 'reports a missing GAMEF.DLL as missing, with no hash' {
        New-TestFile (Join-Path $copy 'wing32.dll') 'x'
        $stamp = Get-BuildStamp -CopyDir $copy -SourceDll $proxy
        $stamp.GamefKind | Should -Be 'missing'
        $stamp.GamefSha256 | Should -BeNullOrEmpty
    }

    It 'knows the GOG GAMEF.DLL hash the C++ side checks' {
        $cpp = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\..\src\core\gamef_layout.cpp')
        $cpp -match 'kGogSha256 =\s*"([0-9a-f]{64})"' | Should -BeTrue
        # The module's default for -GogGamefSha256.
        (& (Get-Module GameCopy) { $script:GogGamefSha256 }) | Should -Be $Matches[1]
    }
}
