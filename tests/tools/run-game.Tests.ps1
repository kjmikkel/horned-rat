BeforeAll {
    $script:RunGame = Join-Path $PSScriptRoot '..\..\tools\run-game.ps1'

    function New-FakeGame([string] $Root) {
        $warfb = Join-Path $Root 'WARFB'
        New-Item -ItemType Directory -Path $warfb -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $warfb 'WHSHR.EXE') -Value 'fake exe' -NoNewline
        Set-Content -LiteralPath (Join-Path $warfb 'wing32.dll') -Value 'original wing' -NoNewline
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
}
