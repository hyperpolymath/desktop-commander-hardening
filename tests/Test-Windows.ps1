# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Checks the PowerShell scripts without installing anything or touching your own setup.

.DESCRIPTION
  Run it under both Windows PowerShell 5.1 and PowerShell 7: they differ in how they treat
  native programs. The launcher is run from a temporary copy with a stand-in agent, so no
  network, account or real install is involved. Exit code 1 if anything fails.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Continue'
$script:bad = 0
function Assert-Equal([string]$What, $Got, $Want) {
    if ("$Got" -ceq "$Want") { "PASS $What" } else { $script:bad++; "FAIL ${What}: got [$Got], want [$Want]" }
}
$shell = (Get-Process -Id $PID).Path
$windows = Join-Path (Split-Path $PSScriptRoot -Parent) 'windows'
"-- PowerShell $($PSVersionTable.PSVersion)"

foreach ($f in @(Get-ChildItem $windows -Filter *.ps1) + @(Get-ChildItem $PSScriptRoot -Filter *.ps1)) {
    $errors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$null, [ref]$errors)
    Assert-Equal "$($f.Name) parses" $errors.Count 0
    Assert-Equal "$($f.Name) has help" ([bool](Get-Help $f.FullName).Synopsis.Trim().Contains(' ')) $true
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
