# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Create a dedicated, locked-down WSL distro for Desktop Commander and prove its boundary.

.DESCRIPTION
  1. Installs a fresh Debian WSL distro under its own name (default dc-sandbox).
  2. Copies sandbox/*.sh in and runs setup-sandbox.sh as root: unprivileged agent user,
     sudo removed, Windows interop and drive mounts disabled.
  3. Restarts the distro and runs verify-sandbox.sh as the agent user.
  Downloads: the Debian WSL image from Microsoft's distribution list, plus apt packages
  (nodejs, npm, git, ca-certificates). Nothing on your existing distros is changed.

  Undo completely with:  wsl --unregister dc-sandbox

  After this succeeds, see README.md "Switch over" for pairing the agent and retiring the
  Windows-side agent. The sandbox gives no protection while the Windows agent still runs.
#>
[CmdletBinding()]
param(
    [string]$Name = 'dc-sandbox',
    [string]$Location = (Join-Path $env:LOCALAPPDATA "wsl\dc-sandbox"),
    [string]$AgentUser = 'dcagent'
)
$ErrorActionPreference = 'Stop'
$sandboxSrc = Join-Path (Split-Path $PSScriptRoot -Parent) 'sandbox'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run from a normal (non-administrator) PowerShell window.'
}

$existing = ((& wsl.exe --list --quiet) -replace "`0", '' | ForEach-Object { $_.Trim() }) -contains $Name
if (-not $existing) {
    Write-Host "Installing Debian as WSL distro '$Name' at $Location"
    & wsl.exe --install Debian --name $Name --location $Location --no-launch
    if ($LASTEXITCODE -ne 0) { throw "wsl --install failed ($LASTEXITCODE)." }
} else {
    # Root is about to run scripts staged in a folder the agent user can write. Stop everything in
    # the distro first, so a hijacked agent that is still running cannot swap them.
    Write-Host "Distro '$Name' already exists; stopping it and re-applying setup."
    & wsl.exe --terminate $Name | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Cannot stop '$Name' ($LASTEXITCODE)." }
}

# Copy scripts in with Unix line endings. \\wsl.localhost writes as the distro's default
# user, which is the unprivileged agent once setup has run, so stage in /tmp; root then
# installs root-owned copies. The agent is not running: the distro is new, or was stopped above.
$stage = "dc-sandbox-setup-$([guid]::NewGuid().ToString('N'))"
& wsl.exe -d $Name -u root --exec true
if ($LASTEXITCODE -ne 0) { throw "Cannot start '$Name' as root." }
$target = "\\wsl.localhost\$Name\tmp\$stage"
New-Item -ItemType Directory -Path $target | Out-Null
foreach ($f in 'setup-sandbox.sh', 'verify-sandbox.sh', 'start-dc.sh') {
    $text = [IO.File]::ReadAllText((Join-Path $sandboxSrc $f)) -replace "`r`n", "`n"
    [IO.File]::WriteAllText((Join-Path $target $f), $text, [Text.UTF8Encoding]::new($false))
}
# The frozen dependency tree for every version this kit pins; start-dc.sh installs only from these.
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'locks') -Destination $target -Recurse
# Probe for verify-sandbox.sh: it must NOT be able to run this from inside the sandbox.
Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\whoami.exe') -Destination (Join-Path $target 'interop-probe.exe') -Force

& wsl.exe -d $Name -u root --exec env "AGENT_USER=$AgentUser" sh "/tmp/$stage/setup-sandbox.sh"
$setup = $LASTEXITCODE
& wsl.exe -d $Name -u root --exec rm -rf "/tmp/$stage"
if ($setup -ne 0) { throw "setup-sandbox.sh failed ($setup)." }

& wsl.exe --terminate $Name | Out-Null
Write-Host "Restarted '$Name'. Running the boundary checks as ${AgentUser}:"
& wsl.exe -d $Name -u $AgentUser --exec sh /usr/local/lib/dc-sandbox/verify-sandbox.sh
$verify = $LASTEXITCODE
if ($verify -ne 0) { throw "Boundary checks failed; do not pair the agent in '$Name'." }

Write-Host ''
Write-Host "Sandbox ready. Next, as the agent user:"
Write-Host "  wsl -d $Name --exec bash /usr/local/lib/dc-sandbox/start-dc.sh"
