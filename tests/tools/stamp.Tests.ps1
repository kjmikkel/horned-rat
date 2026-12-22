BeforeDiscovery {
    $script:HaveGit = [bool] (Get-Command git -ErrorAction SilentlyContinue)
    $script:HaveCmake = [bool] (Get-Command cmake -ErrorAction SilentlyContinue)
    $script:HaveNinja = [bool] (Get-Command ninja -ErrorAction SilentlyContinue)
}

BeforeAll {
    $script:Repo = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).ProviderPath
    $script:StampScript = Join-Path $Repo 'cmake\stamp.cmake'

    # git in a test repository, with an identity of its own and nothing from the user's config
    # that could sign or hook a commit.
    function Invoke-TestGit([string] $Dir) {
        $output = & git -C $Dir -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false `
            -c core.hooksPath=NUL @args 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $args failed: $output" }
        $output
    }

    function New-TestRepo([string] $Path) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
        Invoke-TestGit $Path init -q | Out-Null
        Set-Content -LiteralPath (Join-Path $Path 'a.txt') -Value 'one' -NoNewline
        Invoke-TestGit $Path add a.txt | Out-Null
        Invoke-TestGit $Path commit -q -m one | Out-Null
    }

    function Get-ShortHead([string] $Dir) { (Invoke-TestGit $Dir rev-parse --short=12 HEAD).Trim() }

    # Runs cmake/stamp.cmake and returns the commit the header names.
    function Invoke-Stamp([string] $Source, [string] $Header) {
        $output = & cmake "-DHR_SOURCE_DIR=$Source" "-DHR_STAMP_FILE=$Header" -P $StampScript 2>&1
        if ($LASTEXITCODE -ne 0) { throw "stamp.cmake failed: $output" }
        Get-HeaderCommit $Header
    }

    function Get-HeaderCommit([string] $Header) {
        if ((Get-Content -Raw -LiteralPath $Header) -match '#define HR_COMMIT "([^"]*)"') { $Matches[1] }
    }
}

Describe 'cmake/stamp.cmake' -Skip:(-not ($HaveGit -and $HaveCmake)) {
    BeforeEach {
        $source = Join-Path $TestDrive ([guid]::NewGuid())
        $header = Join-Path $TestDrive "$([guid]::NewGuid())\hr_stamp.h"
        New-TestRepo $source
    }

    It 'stamps a clean tree with the short hash of HEAD' {
        Invoke-Stamp $source $header | Should -BeExactly (Get-ShortHead $source)
    }

    It 'appends -dirty for a changed tracked file' {
        Set-Content -LiteralPath (Join-Path $source 'a.txt') -Value 'two' -NoNewline
        Invoke-Stamp $source $header | Should -BeExactly "$(Get-ShortHead $source)-dirty"
    }

    It 'appends -dirty for an untracked file too' {
        Set-Content -LiteralPath (Join-Path $source 'new.cpp') -Value 'int x;' -NoNewline
        Invoke-Stamp $source $header | Should -BeExactly "$(Get-ShortHead $source)-dirty"
    }

    It 'stamps unknown outside a repository' {
        $plain = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $plain | Out-Null
        # GIT_CEILING_DIRECTORIES stops git from finding a repository above the test folder.
        $saved = $env:GIT_CEILING_DIRECTORIES
        try {
            $env:GIT_CEILING_DIRECTORIES = $TestDrive
            Invoke-Stamp $plain $header | Should -BeExactly 'unknown'
        } finally {
            $env:GIT_CEILING_DIRECTORIES = $saved
        }
    }

    It 'says the tree''s state is unknown when git status fails but HEAD was read' {
        # A broken index: rev-parse still reads HEAD, status cannot say what changed.
        [System.IO.File]::WriteAllBytes((Join-Path $source '.git\index'), [byte[]] (1..16))
        { Invoke-TestGit $source status --porcelain } | Should -Throw
        Invoke-Stamp $source $header | Should -BeExactly "$(Get-ShortHead $source)-status-unknown"
    }

    It 'leaves an unchanged header alone, so nothing recompiles' {
        Invoke-Stamp $source $header | Out-Null
        $old = [datetime]::new(2000, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
        (Get-Item -LiteralPath $header).LastWriteTimeUtc = $old
        Invoke-Stamp $source $header | Out-Null
        (Get-Item -LiteralPath $header).LastWriteTimeUtc | Should -Be $old
    }
}

Describe 'the hr_stamp target' -Skip:(-not ($HaveGit -and $HaveCmake -and $HaveNinja)) {
    It 'restamps on every build, without a reconfigure' {
        # A project of its own with the same target the patch uses, on a repository the test commits to.
        $source = Join-Path $TestDrive 'source'
        $project = Join-Path $TestDrive 'project'
        $build = Join-Path $TestDrive 'build'
        New-TestRepo $source
        New-Item -ItemType Directory -Path $project | Out-Null
        $module = (Join-Path $Repo 'cmake\HrStamp.cmake').Replace('\', '/')
        Set-Content -LiteralPath (Join-Path $project 'CMakeLists.txt') -Value @"
cmake_minimum_required(VERSION 3.25)
project(stamp_test NONE)
include("$module")
hr_add_stamp_target("$($source.Replace('\', '/'))" "`${CMAKE_BINARY_DIR}/generated dir")
"@
        $output = & cmake -S $project -B $build -G Ninja 2>&1
        if ($LASTEXITCODE -ne 0) { throw "configure failed: $output" }
        $header = Join-Path $build 'generated dir\hr_stamp.h'

        $output = & cmake --build $build 2>&1
        if ($LASTEXITCODE -ne 0) { throw "build failed: $output" }
        Get-HeaderCommit $header | Should -BeExactly (Get-ShortHead $source)

        Set-Content -LiteralPath (Join-Path $source 'a.txt') -Value 'two' -NoNewline
        Invoke-TestGit $source commit -q -am two | Out-Null
        $output = & cmake --build $build 2>&1
        if ($LASTEXITCODE -ne 0) { throw "build failed: $output" }
        Get-HeaderCommit $header | Should -BeExactly (Get-ShortHead $source)
        "$output" | Should -Not -BeLike '*Re-running CMake*'
    }
}
