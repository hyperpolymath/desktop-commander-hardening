# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Start Desktop Commander's remote agent from a pinned, integrity-checked install,
  with every line of output saved to a log that survives the window closing.

.DESCRIPTION
  Replaces `npx @wonderwhy-er/desktop-commander@latest remote`, which downloads and
  runs whatever version (and whatever dependency versions) npm serves at that moment.

  First run for a version:
    1. Checks that the registry's integrity hash for that version matches -Integrity.
    2. Installs it into its own folder under %LOCALAPPDATA%\DesktopCommanderPinned\<version>.
    3. Saves the resulting package-lock.json next to this script (locks\<version>), so a
       reinstall uses `npm ci` and gets the identical dependency tree.
  Every run:
    4. Refuses to start from an elevated shell.
    5. Runs `node dist/index.js remote`, teeing output to
       %LOCALAPPDATA%\DesktopCommanderPinned\logs\<timestamp>.log, then pauses on exit.

  To move to a new version: read its changelog, run
    npm view @wonderwhy-er/desktop-commander@<new> dist.integrity
  and pass the new -Version and -Integrity (or update the defaults below).

.EXAMPLE
  .\Start-DesktopCommander.ps1 -InstallOnly
  .\Start-DesktopCommander.ps1
#>
[CmdletBinding()]
param(
    [string]$Version = '0.3.6',
    [string]$Integrity = 'sha512-Kx4szf2A3PZXLyJ1AUPb56qk6XX5VFZCBWygAWxIUXMW2eN6B6eQNNNHqJNO16Hm3+wyFB5z4Nby2tvBepag8g==',
    [string]$Root = (Join-Path $env:LOCALAPPDATA 'DesktopCommanderPinned'),
    [switch]$InstallOnly,
    [switch]$NoPause,
    # Print the MCP client entry for a LOCAL (stdio) agent and exit. A local agent is
    # started by the AI client on this machine and is never reachable from the hosted
    # relay; use it for occasional admin work, with the remote agent kept in a sandbox.
    [switch]$PrintLocalConfig
)
$ErrorActionPreference = 'Stop'
$package = '@wonderwhy-er/desktop-commander'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Refusing to run from an elevated (administrator) shell. Open a normal PowerShell window.'
}

$nodeVersion = (& node --version).Trim()
if ($nodeVersion -match '-' -or [int]($nodeVersion.TrimStart('v').Split('.')[0]) % 2 -eq 1) {
    Write-Warning "Node $nodeVersion is not an LTS release. Earlier start-up crashes may come from this; install an even-numbered LTS Node."
}

$dir = Join-Path $Root $Version
$entry = Join-Path $dir "node_modules\$package\dist\index.js"
$installedJson = Join-Path $dir "node_modules\$package\package.json"
$lockStore = Join-Path $PSScriptRoot "locks\$Version"

function Test-Installed {
    (Test-Path -LiteralPath $installedJson) -and
    ((Get-Content -LiteralPath $installedJson -Raw | ConvertFrom-Json).version -eq $Version)
}

if (-not (Test-Installed)) {
    Write-Host "Installing $package@$Version into $dir"
    $registryIntegrity = (& npm view "$package@$Version" dist.integrity).Trim()
    if ($LASTEXITCODE -ne 0 -or $registryIntegrity -cne $Integrity) {
        throw "Registry integrity for $Version is '$registryIntegrity', expected '$Integrity'. Not installing."
    }
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    @{ private = $true; name = 'desktop-commander-pinned'; version = '0.0.0';
       dependencies = @{ $package = $Version } } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir 'package.json') -Encoding utf8
    Push-Location $dir
    try {
        if (Test-Path -LiteralPath (Join-Path $lockStore 'package-lock.json')) {
            Copy-Item -LiteralPath (Join-Path $lockStore 'package-lock.json') -Destination $dir -Force
            & npm ci --ignore-scripts --no-audit --no-fund
        } else {
            # --ignore-scripts: skips install-time telemetry and Puppeteer's browser download;
            # ripgrep arrives as a normal platform package and needs no script.
            & npm install --save-exact --ignore-scripts --no-audit --no-fund
        }
        if ($LASTEXITCODE -ne 0) { throw "npm exited with $LASTEXITCODE." }
    } finally { Pop-Location }
}

# Check the lock entry on every start, not just after installing, so a half-finished
# or tampered install is never run. Node reads the lock: it has an empty-string key that
# Windows PowerShell's ConvertFrom-Json cannot parse.
$lockFile = Join-Path $dir 'package-lock.json'
$locked = if (Test-Path -LiteralPath $lockFile) {
    # Only single quotes inside the JavaScript: Windows PowerShell 5.1 strips embedded
    # double quotes from native-command arguments, which broke this check there.
    & node -e 'const l=require(process.argv[1]);const p=(l.packages||{})[''node_modules/''+process.argv[2]]||{};console.log(p.version+'' ''+p.integrity)' $lockFile $package
}
if ("$locked".Trim() -cne "$Version $Integrity") {
    if (Test-Path -LiteralPath (Join-Path $dir 'node_modules')) {
        Remove-Item -LiteralPath (Join-Path $dir 'node_modules') -Recurse -Force
    }
    throw "Lock entry '$locked' does not match the pin '$Version $Integrity'. Install removed; run again to reinstall."
}
if (-not (Test-Path -LiteralPath (Join-Path $lockStore 'package-lock.json'))) {
    New-Item -ItemType Directory -Force -Path $lockStore | Out-Null
    Copy-Item -LiteralPath $lockFile -Destination $lockStore
    Write-Host "Saved dependency lock to $lockStore. Commit it so reinstalls are identical."
}
if (-not (Test-Installed)) { throw "Install of $Version is incomplete." }
Write-Host "$package $Version is installed and pinned."
if ($PrintLocalConfig) {
    # The client runs node directly: stdio must not pass through a PowerShell pipeline,
    # which re-encodes output and would corrupt the JSON-RPC stream. The pin was checked
    # just now; re-run this script with -InstallOnly after any change to re-check it.
    $nodeExe = (Get-Command node).Source
    $entryJson = @{ mcpServers = @{ 'desktop-commander-local' = @{
        command = $nodeExe; args = @($entry) } } } | ConvertTo-Json -Depth 5
    Write-Host 'Add this to your MCP client config (for example claude_desktop_config.json):'
    $entryJson
    return
}
if ($InstallOnly) { return }

$logDir = Join-Path $Root 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$log = Join-Path $logDir ("{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))
"=== $(Get-Date -Format o) $package $Version, node $nodeVersion" | Set-Content -LiteralPath $log -Encoding utf8
Write-Host "Logging to $log. Leave this window open; closing it ends remote access."

# Not Tee-Object: in Windows PowerShell 5.1 it appends UTF-16 to this UTF-8 file.
filter Write-Log { "$_"; [IO.File]::AppendAllText($log, "$_`r`n") }

$exit = 0
try {
    # Windows PowerShell 5.1 turns a native program's first stderr line into a terminating error
    # when the preference is Stop, which would kill the agent and lose its exit code.
    $ErrorActionPreference = 'Continue'
    & node $entry remote 2>&1 | Write-Log
    $exit = $LASTEXITCODE
} catch {
    "$_" | Write-Log
    $exit = -1
}
"=== exited with code $exit at $(Get-Date -Format o)" | Write-Log
if (-not $NoPause) {
    Write-Host ''
    Write-Host "Desktop Commander stopped (exit code $exit). The full output is in $log"
    Read-Host 'Press Enter to close'
}
exit $exit
