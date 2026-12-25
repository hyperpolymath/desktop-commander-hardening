# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Checks the PowerShell scripts without installing anything or touching your own setup.

.DESCRIPTION
  Run it under both Windows PowerShell 5.1 and PowerShell 7: they differ in how they treat
  native programs. The launcher is run from a temporary copy with a stand-in agent and npm,
  so no network, account or real install is involved. Exit code 1 if anything fails.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Continue'
$script:bad = 0
function Assert-Equal([string]$What, $Got, $Want) {
    if ("$Got" -ceq "$Want") { "PASS $What" } else { $script:bad++; "FAIL ${What}: got [$Got], want [$Want]" }
}
# Not Get-Help: for a script with no help comment it makes a synopsis out of the syntax line.
function Test-Help([string]$Path) {
    $help = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null).GetHelpContent()
    $null -ne $help -and "$($help.Synopsis)".Trim() -and "$($help.Description)".Trim()
}
$shell = (Get-Process -Id $PID).Path
$windows = Join-Path (Split-Path $PSScriptRoot -Parent) 'windows'
"-- PowerShell $($PSVersionTable.PSVersion)"

foreach ($f in @(Get-ChildItem $windows -Filter *.ps1) + @(Get-ChildItem $PSScriptRoot -Filter *.ps1)) {
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
    Assert-Equal "$($f.Name) parses" $errors.Count 0
    Assert-Equal "$($f.Name) has help" (Test-Help $f.FullName) $true
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) "dc-kit-test-$([guid]::NewGuid().ToString('N'))"
try {
    # A stand-in agent, "installed" where the launcher expects version 9.9.9.
    $dir = Join-Path $tmp 'root\9.9.9'
    $pkg = Join-Path $dir 'node_modules\@wonderwhy-er\desktop-commander'
    New-Item -ItemType Directory -Force -Path (Join-Path $pkg 'dist'), (Join-Path $tmp 'kit') | Out-Null
    $utf8 = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText((Join-Path $pkg 'package.json'), '{"version":"9.9.9"}', $utf8)
    [IO.File]::WriteAllText((Join-Path $pkg 'dist\index.js'), "console.error('a warning');console.log('mode '+process.argv[2]);process.exitCode=7", $utf8)
    $lock = Join-Path $dir 'package-lock.json'
    $good = '{"packages":{"":{},"node_modules/@wonderwhy-er/desktop-commander":{"version":"9.9.9","integrity":"sha512-good"}}}'
    [IO.File]::WriteAllText($lock, $good, $utf8)
    $launcher = Join-Path $tmp 'kit\Start-DesktopCommander.ps1'
    Copy-Item (Join-Path $windows 'Start-DesktopCommander.ps1') $launcher
    $common = '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $launcher, '-Version', '9.9.9', '-Root', (Join-Path $tmp 'root'), '-Integrity'

    # Negative control: the shape of the scripts above, without the help comment.
    $bare = Join-Path $tmp 'bare.ps1'
    [IO.File]::WriteAllText($bare, "[CmdletBinding()]`nparam()", $utf8)
    Assert-Equal 'a script with no help comment fails the help check' (Test-Help $bare) $false

    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($admin) {
        $out = & $shell @common 'sha512-good' -NoPause 2>&1 | Out-String
        Assert-Equal 'an elevated shell is refused' ($out -match 'Refusing to run from an elevated') $true
        Assert-Equal 'and nothing was started' (Test-Path (Join-Path $tmp 'root\logs')) $false
        'SKIP the other launcher checks: they need a shell that is not elevated'
    } else {
        $out = & $shell @common 'sha512-good' -NoPause 2>&1 | Out-String
        Assert-Equal 'the agent''s exit code is passed on' $LASTEXITCODE 7
        $log = Get-ChildItem (Join-Path $tmp 'root\logs') -Filter *.log -ErrorAction SilentlyContinue | Get-Content | Out-String
        Assert-Equal 'a line on stderr does not stop the agent, and is logged' ($log -match 'a warning' -and $log -match 'mode remote') $true

        $out = & $shell @common 'sha512-good' -PrintLocalConfig 2>&1 | Out-String
        $json = if ($out -match '(?s)\{.*\}') { $Matches[0] | ConvertFrom-Json }
        $local = $json.mcpServers.'desktop-commander-local'
        Assert-Equal 'the local entry starts the pinned file, and never as remote' "$($local.args)" (Join-Path $pkg 'dist\index.js')

        & $shell @common 'sha512-other' -InstallOnly 2>&1 | Out-Null
        Assert-Equal 'an install that is not the pin is refused' ($LASTEXITCODE -ne 0) $true
        Assert-Equal 'and removed' (Test-Path (Join-Path $dir 'node_modules')) $false

        # A first install, with a stand-in npm first on PATH for the launcher alone. It notes what it is
        # asked in calls.txt, says the registry hash is sha512-good, and installs nothing. The pin tried
        # first differs from that hash only in case.
        $bin = Join-Path $tmp 'bin'
        $calls = Join-Path $bin 'calls.txt'
        New-Item -ItemType Directory -Path $bin | Out-Null
        $npm = '@echo off', '>>"%~dp0calls.txt" echo %*', 'if "%1"=="view" echo sha512-good'
        [IO.File]::WriteAllText((Join-Path $bin 'npm.cmd'), ($npm -join "`r`n"), $utf8)
        $first = '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $launcher, '-Version', '8.8.8', '-Root', (Join-Path $tmp 'root'), '-InstallOnly', '-Integrity'
        $oldPath = $env:PATH
        try {
            $env:PATH = "$bin;$oldPath"
            $out = & $shell @first 'sha512-GOOD' 2>&1 | Out-String
            # The error is wrapped to the window's width and may be coloured: compare its letters only.
            $said = $out -creplace '\x1b\[[\d;]*m|[^a-zA-Z]'
            Assert-Equal 'a first install is refused if the registry hash is not exactly the pin' ($LASTEXITCODE -ne 0 -and $said -cmatch 'Notinstalling') $true
            $asked = (Get-Content -LiteralPath $calls -ErrorAction SilentlyContinue) -replace ' .*'
            Assert-Equal 'npm is asked for the hash, and not to install' $asked 'view'
            Assert-Equal 'and nothing is written for that version' (Test-Path (Join-Path $tmp 'root\8.8.8\*')) $false

            Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
            & $shell @first 'sha512-good' 2>&1 | Out-Null
            $asked = (Get-Content -LiteralPath $calls -ErrorAction SilentlyContinue) -replace ' .*'
            Assert-Equal 'when the registry hash is the pin, npm is asked to install' ("$asked" -match '^view (ci|install)$') $true
        } finally { $env:PATH = $oldPath }
    }

    # The audit must finish and stay readable by a program, also when a secret or a distro is missing.
    $audit = Join-Path $windows 'Test-DesktopCommanderExposure.ps1'
    $out = & $shell -NoProfile -ExecutionPolicy Bypass -File $audit -Json -BackupPath $tmp -WslSecretPath 'no-such-distro:/no/such/file' 2>$null | Out-String
    $rows = try { $out | ConvertFrom-Json } catch { }
    Assert-Equal 'the audit finishes with a missing distro' (@($rows | ForEach-Object { $_ }).Area -contains 'summary') $true
    Assert-Equal 'the audit fails on a backup in reach' (@($rows | ForEach-Object { $_ } | Where-Object { $_.Area -eq 'backups' }).Status) 'FAIL'
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:bad) { "$script:bad failed"; exit 1 }
'all passed'
