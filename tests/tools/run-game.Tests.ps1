BeforeAll {
    $script:RunGame = Join-Path $PSScriptRoot '..\..\tools\run-game.ps1'

    function New-FakeGame([string] $Root) {
        $warfb = Join-Path $Root 'WARFB'
        New-Item -ItemType Directory -Path $warfb -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $warfb 'WHSHR.EXE') -Value 'fake exe' -NoNewline
        Set-Content -LiteralPath (Join-Path $warfb 'wing32.dll') -Value 'original wing' -NoNewline
        Set-Content -LiteralPath (Join-Path $warfb 'GAMEF.DLL') -Value 'fake gamef' -NoNewline
        Set-Content -LiteralPath (Join-Path $Root 'proxy.dll') -Value 'proxy wing' -NoNewline
    }
}

Describe 'run-game.ps1' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        New-FakeGame $root
        $fakeGameRoot = $root
        $proxy = Join-Path $root 'proxy.dll'
        $copy = Join-Path $root 'copy'
        $fakeHash = (Get-FileHash -LiteralPath (Join-Path $root 'WARFB\wing32.dll') -Algorithm SHA256).Hash
    }

    It 'prepares a copy without starting the game' {
        & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash | Out-Null
        Test-Path (Join-Path $copy 'WHSHR.EXE') | Should -BeTrue
        Get-Content (Join-Path $copy 'wing32.dll') -Raw | Should -Be 'proxy wing'
        Get-Content (Join-Path $copy 'wing32_orig.dll') -Raw | Should -Be 'original wing'
    }

    It 'with -NoStart, touches no registry and leaves an earlier run''s journal for the next start' {
        $home_ = Join-Path $root 'home'
        $journal = Join-Path $home_ '.horned-rat\registry-journal.json'
        New-Item -ItemType Directory -Path (Split-Path $journal) -Force | Out-Null
        # A dead launcher's journal; restoring it would fail loudly on the made-up key.
        $text = '{"version":1,"launcher":"test-launcher","pid":2147483647,"processStart":"2026-12-19T15:00:00Z",' +
            '"runDir":"C:\\copy","key":"Software\\HornedRatTest\\NoStart","values":{},"createdKeys":[]}'
        [System.IO.File]::WriteAllText($journal, $text)
        $saved = $env:USERPROFILE
        try {
            $env:USERPROFILE = $home_
            & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash `
                -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
        } finally {
            $env:USERPROFILE = $saved
        }
        [System.IO.File]::ReadAllText($journal) | Should -BeExactly $text
        "$journal.bad" | Should -Not -Exist
        @($warned) | Should -HaveCount 0
    }

    It 'accepts the WARFB folder itself' {
        & $RunGame -GogDir (Join-Path $fakeGameRoot 'WARFB') -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash | Out-Null
        Get-Content (Join-Path $copy 'wing32.dll') -Raw | Should -Be 'proxy wing'
    }

    It 'refuses a missing source DLL before touching anything' {
        { & $RunGame -GogDir $fakeGameRoot -SourceDll 'nope.dll' -CopyDir $copy -NoStart -OriginalWingHash $fakeHash } | Should -Throw -ExpectedMessage '*Proxy DLL not found*'
        Test-Path $copy | Should -BeFalse
    }

    It 'refuses a folder that is not the game' {
        { & $RunGame -GogDir $TestDrive -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash } | Should -Throw -ExpectedMessage '*WHSHR.EXE not found*'
        Test-Path $copy | Should -BeFalse
    }

    It 'refuses a patched GOG install before copying anything' {
        { & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash ('0' * 64) } | Should -Throw -ExpectedMessage '*not the original WinG*'
        Test-Path $copy | Should -BeFalse
    }

    It 'resolves a relative CopyDir against the session location' {
        Push-Location $root
        try {
            & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir 'rel-copy' -NoStart -OriginalWingHash $fakeHash | Out-Null
        } finally { Pop-Location }
        Test-Path (Join-Path $root 'rel-copy\WHSHR.EXE') | Should -BeTrue
    }

    It 'prints one build stamp line, with -NoStart' {
        $output = & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash
        @($output | Where-Object { $_ -match 'Build stamp:' }).Count | Should -Be 1
        ($output -join "`n") | Should -Match 'Build stamp: patch [0-9a-f]{12}, GAMEF\.DLL [0-9a-f]{12} \((GOG build|rebuilt)'
    }

    It 'names the patch hash in the stamp line' {
        $output = & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash
        $patch12 = (Get-FileHash -LiteralPath $proxy -Algorithm SHA256).Hash.ToLowerInvariant().Substring(0, 12)
        ($output -join "`n") | Should -Match "Build stamp: patch $patch12,"
    }

    It 'says the battle view is off for a GAMEF.DLL that is not GOG''s' {
        $output = & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash
        ($output -join "`n") | Should -Match 'Build stamp: .*\(rebuilt: the patch''s battle view is off for it\)$'
    }

    It 'says so when the copy has no GAMEF.DLL' {
        Remove-Item -LiteralPath (Join-Path $fakeGameRoot 'WARFB\GAMEF.DLL')
        $output = & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash
        ($output -join "`n") | Should -Match 'Build stamp: patch [0-9a-f]{12}, GAMEF\.DLL missing'
    }

    It 'refuses when the copy''s wing32.dll is not the build just made' {
        # run-game.ps1 imports GameCopy.psm1 with -Force, which would drop a mock made inside the
        # module (and a -ModuleName mock only catches calls from within it). So the test stands in
        # for Import-Module (a no-op: the module is already loaded) and, in the script's scope chain,
        # for Install-PatchIntoCopy, which leaves other bytes behind as a game holding the file would.
        Import-Module (Join-Path $PSScriptRoot '..\..\tools\GameCopy.psm1') -Force
        Mock Import-Module { }
        Mock Install-PatchIntoCopy {
            New-Item -ItemType Directory -Path $CopyDir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $CopyDir 'wing32.dll') -Value 'stale build' -NoNewline
        }
        { & $RunGame -GogDir $fakeGameRoot -SourceDll $proxy -CopyDir $copy -NoStart -OriginalWingHash $fakeHash } |
            Should -Throw -ExpectedMessage '*is not the build just made*'
    }
}
