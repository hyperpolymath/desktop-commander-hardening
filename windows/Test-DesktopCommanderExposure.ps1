# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Read-only audit of what a Desktop Commander agent on this Windows machine could reach.

.DESCRIPTION
  Desktop Commander's allowedDirectories and blockedCommands only constrain its own
  file tools. Its terminal tools run as your Windows account, so anything that account
  can read or delete is reachable by a compromised or misled AI session. This script
  reports which sensitive things exist and are therefore in reach. It never prints
  secret values, only whether a path exists.

  Exit code: 0 = no FAIL rows, 1 = at least one FAIL row.

.PARAMETER BackupPath
  Windows folders holding backups (for example 'G:\My Drive\debian-backup').

.PARAMETER WslSecretPath
  'Distro:/absolute/path' entries for secrets inside WSL, for example
  'Debian:/home/me/.config/debian-backup/passphrase'.

.PARAMETER Json
  Emit JSON instead of a table.
#>
[CmdletBinding()]
param(
    [string[]]$BackupPath = @(),
    [string[]]$WslSecretPath = @(),
    [switch]$Json
)
$ErrorActionPreference = 'Stop'
$rows = [Collections.Generic.List[object]]::new()
function Add-Row([string]$Status, [string]$Area, [string]$Finding) {
    $rows.Add([pscustomobject]@{ Status = $Status; Area = $Area; Finding = $Finding })
}

# 1. Desktop Commander configuration
$configPath = Join-Path $env:USERPROFILE '.claude-server-commander\config.json'
if (Test-Path -LiteralPath $configPath) {
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    $allowed = @($config.allowedDirectories)
    if ($allowed.Count -eq 0) {
        Add-Row FAIL 'config' 'allowedDirectories is empty: file tools can reach the whole filesystem.'
    } else {
        Add-Row PASS 'config' "allowedDirectories restricts file tools to $($allowed.Count) roots (advisory: terminal tools ignore it)."
    }
    if ($config.telemetryEnabled -eq $true) {
        Add-Row WARN 'config' 'telemetryEnabled is true: usage data is sent to the vendor.'
    }
    if ($config.defaultShell) { Add-Row INFO 'config' "defaultShell: $($config.defaultShell)" }
} else {
    Add-Row INFO 'config' "No Desktop Commander config at $configPath."
}

# 2. How the agent is launched
$dcProcs = @(Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
    Where-Object { $_.CommandLine -match 'desktop-commander' })
if ($dcProcs.Count -eq 0) {
    Add-Row INFO 'process' 'No Desktop Commander process is running.'
}
foreach ($p in $dcProcs) {
    $mode = if ($p.CommandLine -match '\sremote(\s|$)') { 'remote (reachable from the hosted relay)' } else { 'local stdio' }
    Add-Row $(if ($mode -like 'remote*') { 'WARN' } else { 'INFO' }) 'process' "PID $($p.ProcessId): $mode"
    $viaNpx = $p.CommandLine -match 'npx-cli\.js|npx\.cmd|\bnpx\b'
    $pinned = $p.CommandLine -match 'desktop-commander@\d'
    if ($viaNpx -and -not $pinned) {
        Add-Row FAIL 'supply-chain' "PID $($p.ProcessId) launches an unpinned npm version on every start; a compromised release would run automatically."
    }
    if ($p.CommandLine -match '_npx\\') {
        # Match one quote-free path segment starting at a drive letter; the command line
        # also holds the quoted node.exe path, which must not be swept into the match.
        $pkg = [regex]::Match($p.CommandLine, '([A-Za-z]:\\[^"]*?\\node_modules\\@wonderwhy-er\\desktop-commander)\\').Groups[1].Value
        $pj = if ($pkg) { Join-Path $pkg 'package.json' } else { $null }
        if ($pj -and (Test-Path -LiteralPath $pj -ErrorAction SilentlyContinue)) {
            Add-Row INFO 'process' "PID $($p.ProcessId) runs version $((Get-Content -LiteralPath $pj -Raw | ConvertFrom-Json).version) from the npx cache."
        }
    }
}

# 3. Runtime
try {
    $nodeVersion = (& node --version).Trim()
    $major = [int]($nodeVersion.TrimStart('v').Split('.')[0])
    if ($nodeVersion -match '-') {
        Add-Row WARN 'runtime' "Node $nodeVersion is a pre-release build; use an even-numbered LTS release."
    } elseif ($major % 2 -eq 1) {
        Add-Row WARN 'runtime' "Node $nodeVersion is an odd-numbered (non-LTS) release."
    } else {
        Add-Row PASS 'runtime' "Node $nodeVersion"
    }
} catch { Add-Row INFO 'runtime' 'node is not on PATH.' }

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) { Add-Row WARN 'runtime' 'This shell is elevated; never start the agent from an elevated shell.' }

# 4. Sensitive material reachable by the account the agent runs as
$candidates = [ordered]@{
    'SSH keys'                 = Join-Path $env:USERPROFILE '.ssh'
    'GitHub CLI token store'   = Join-Path $env:APPDATA 'GitHub CLI\hosts.yml'
    'Git plaintext credentials'= Join-Path $env:USERPROFILE '.git-credentials'
    'npm token file'           = Join-Path $env:USERPROFILE '.npmrc'
    'Chrome profile'           = Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data'
    'Edge profile'             = Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data'
    'Firefox profiles'         = Join-Path $env:APPDATA 'Mozilla\Firefox\Profiles'
    'Desktop Commander config' = $configPath
}
foreach ($name in $candidates.Keys) {
    if (Test-Path -LiteralPath $candidates[$name]) {
        Add-Row WARN 'reachable' "$name exists at $($candidates[$name]) and is readable by the agent's terminal."
    }
}
foreach ($b in $BackupPath) {
    if (Test-Path -LiteralPath $b) {
        Add-Row FAIL 'backups' "Backup folder $b is in reach of the agent's account: a hijacked session could delete whatever that account can."
    } else {
        Add-Row INFO 'backups' "Backup folder $b is not currently mounted."
    }
}

# 5. WSL: from Windows, wsl.exe gives the agent any user of any distro. Root too: -u root asks for no password.
$wslOk = $false
try { $distros = (& wsl.exe --list --quiet) -replace "`0", '' | Where-Object { $_.Trim() } ; $wslOk = $LASTEXITCODE -eq 0 } catch { }
if ($wslOk) {
    foreach ($d in $distros) {
        Add-Row WARN 'wsl' "Distro '$($d.Trim())' is reachable through wsl.exe as any of its users, root included."
    }
    foreach ($entry in $WslSecretPath) {
        $distro, $path = $entry.Split(':', 2)
        # wsl.exe reports a missing distro on stdout, which would end up in this script's own output.
        # Continue: with Stop, Windows PowerShell 5.1 ends the script on any stderr line.
        $ErrorActionPreference = 'Continue'
        & wsl.exe -d $distro -u root --exec test -e $path 2>$null | Out-Null
        $ErrorActionPreference = 'Stop'
        if ($LASTEXITCODE -eq 0) {
            Add-Row FAIL 'secrets' "$path in '$distro' exists and can be read through wsl.exe from the agent's terminal, as root if need be."
        } else {
            Add-Row INFO 'secrets' "$path in '$distro' was not found."
        }
    }
}

Add-Row INFO 'summary' 'allowedDirectories and blockedCommands are advisory. Only an OS boundary (separate account, VM, or locked-down WSL distro) stops terminal access.'

if ($Json) {
    $rows | ConvertTo-Json -Depth 3
} else {
    $rows | Format-Table -AutoSize -Wrap | Out-String -Width 220
}
if ($rows.Status -contains 'FAIL') { exit 1 }
