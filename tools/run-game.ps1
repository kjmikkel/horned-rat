<#
.SYNOPSIS
Runs the patch from its own copy of the game (build/game/), so the GOG install stays pristine.

.EXAMPLE
./tools/run-game.ps1 -GogDir 'D:\Program Files (x86)\GOG Galaxy\Games\Warhammer - Shadow of the Horned Rat'
#>
[CmdletBinding()]
param(
    # The GOG game folder, or its WARFB subfolder.
    [Parameter(Mandatory)] [string] $GogDir,

    [string] $SourceDll = (Join-Path $PSScriptRoot '..\build\x86-release\bin\wing32.dll'),

    # Command-line arguments for WHSHR.EXE.
    [string[]] $GameArgs = @(),

    [string] $CopyDir = (Join-Path $PSScriptRoot '..\build\game'),

    # Stop after mirroring the game and installing the patch. Touches no registry: a journal left by
    # a killed run stays for the next run that starts the game, which restores from it.
    [switch] $NoStart,

    # SHA-256 of the original WinG wing32.dll. Overridable for tests only.
    [string] $OriginalWingHash
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'GameCopy.psm1') -Force

if (Test-Path -LiteralPath (Join-Path $GogDir 'WHSHR.EXE')) {
    $warfb = $GogDir
} elseif (Test-Path -LiteralPath (Join-Path $GogDir 'WARFB\WHSHR.EXE')) {
    $warfb = Join-Path $GogDir 'WARFB'
} else {
    throw "WHSHR.EXE not found in '$GogDir' or its WARFB subfolder."
}
if (-not (Test-Path -LiteralPath $SourceDll)) {
    throw "Proxy DLL not found: '$SourceDll'. Build it first."
}
$SourceDll = (Resolve-Path -LiteralPath $SourceDll).ProviderPath
$CopyDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CopyDir)

$wingArgs = @{ GogDir = $warfb }
if ($OriginalWingHash) { $wingArgs['OriginalWingHash'] = $OriginalWingHash }
if (-not (Test-OriginalWing @wingArgs)) {
    throw "GOG's wing32.dll is not the original WinG; restore it with tools/install.ps1 -Uninstall first (nothing was copied)."
}

$copied = @(Sync-GameCopy -GogDir $warfb -CopyDir $CopyDir)
Write-Output "Game copy: $($copied.Count) file(s) copied into '$CopyDir'."

$install = @{ GogDir = $warfb; CopyDir = $CopyDir; SourceDll = $SourceDll }
if ($OriginalWingHash) { $install['OriginalWingHash'] = $OriginalWingHash }
Install-PatchIntoCopy @install
$stamp = Get-BuildStamp -CopyDir $CopyDir -SourceDll $SourceDll
if ($stamp.InstalledSha256 -ne $stamp.PatchSha256) {
    throw "the copy's wing32.dll is not the build just made (sha256 $($stamp.InstalledSha256.Substring(0, 12)) against $($stamp.PatchSha256.Substring(0, 12))): is the game still running and holding it?"
}
$gamefText = switch ($stamp.GamefKind) {
    'GOG'     { "GAMEF.DLL $($stamp.GamefSha256.Substring(0, 12)) (GOG build)" }
    'rebuilt' { "GAMEF.DLL $($stamp.GamefSha256.Substring(0, 12)) (rebuilt: the patch's battle view is off for it)" }
    default   { 'GAMEF.DLL missing' }
}
Write-Output "Build stamp: patch $($stamp.PatchSha256.Substring(0, 12)), $gamefText"

if ($NoStart) { return }

try {
    Invoke-WithGameRegistry -CopyDir $CopyDir -GogDir $warfb -ScriptBlock {
        $start = @{
            FilePath         = Join-Path $CopyDir 'WHSHR.EXE'
            WorkingDirectory = $CopyDir
            PassThru         = $true
        }
        if ($GameArgs.Count -gt 0) { $start['ArgumentList'] = $GameArgs }
        $process = Start-Process @start
        try {
            # Not -Wait: WHSHR.EXE never sees Ctrl+C, so wait in a way Ctrl+C can interrupt.
            while (-not $process.WaitForExit(250)) { }
            Write-Output "Game exited with code $($process.ExitCode)."
        } finally {
            if (-not $process.HasExited) {
                Write-Output 'run-game: stopping the game'
                Stop-Process -Id $process.Id -Force
                $process.WaitForExit()
            }
        }
    }
} finally {
    $fonts = Remove-GameFonts -CopyDir $CopyDir
    Write-Output "Released $fonts font registration(s)."
}
