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
    }

    AfterEach {
        Remove-Item -LiteralPath 'HKCU:\Software\HornedRatTest' -Recurse -Force -ErrorAction SilentlyContinue
    }

    AfterAll {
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
