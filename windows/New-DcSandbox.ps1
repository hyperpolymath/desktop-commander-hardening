# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Create a dedicated, locked-down WSL distro for Desktop Commander and prove its boundary.

.DESCRIPTION
  1. Installs a fresh Debian WSL distro under its own name (default dc-sandbox).
  2. Sends sandbox/*.sh in and runs setup-sandbox.sh as root: unprivileged agent user,
     sudo removed, Windows interop and drive mounts disabled, and the folders that WSL
     shares between all distros closed to the agent.
  3. Restarts the distro and runs verify-sandbox.sh as the agent user.
  Downloads: the Debian WSL image from Microsoft's distribution list, Node.js from nodejs.org
  and a few apt packages. Nothing on your existing distros is changed.

  Run it again to re-apply the setup, for example after updating this kit. It stops the
  distro first. Root never runs a file from a folder the agent can write: it takes its own
  copy, and this script checks that copy against what it sent before anything is run.

  Undo completely with:  wsl --unregister dc-sandbox

  After this succeeds, see README.adoc "Switch over" for pairing the agent and retiring the
  Windows-side agent. The sandbox gives no protection while the Windows agent still runs.

.PARAMETER Doors
  Also install the doors (docs/DOORS.adoc) from gateway/, the same checked way. This builds
  the sign-in gateway, takes a few minutes more, and turns nothing on.

.EXAMPLE
  .\New-DcSandbox.ps1
  .\New-DcSandbox.ps1 -Doors
#>
[CmdletBinding()]
param(
    [string]$Name = 'dc-sandbox',
    [string]$Location = (Join-Path $env:LOCALAPPDATA "wsl\dc-sandbox"),
    [string]$AgentUser = 'dcagent',
    [switch]$Doors
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run from a normal (non-administrator) PowerShell window.'
}

function Read-Unix([string]$Path) {
    [Text.UTF8Encoding]::new($false).GetBytes(([IO.File]::ReadAllText($Path) -replace "`r`n", "`n"))
}

# Sends files into the distro and has root run one of them; returns its exit code.
# \\wsl.localhost writes as the distro's default user, which after the first setup is the agent, and a
# hijacked agent that starts again by itself could change the files between their arrival and their use.
# So root does not run them where they land. It copies them to a folder only root can reach, and this
# script compares that copy, file by file, with what it sent. Only then is anything in it run.
function Invoke-CheckedAsRoot([Collections.Specialized.OrderedDictionary]$Files, [string[]]$Command) {
    $stage = "dc-kit-$([guid]::NewGuid().ToString('N'))"
    $share = "\\wsl.localhost\$Name\tmp\$stage"
    $sha = [Security.Cryptography.SHA256]::Create()
    $sent = foreach ($path in $Files.Keys) {
        $to = Join-Path $share $path.Replace('/', '\')
        New-Item -ItemType Directory -Force -Path (Split-Path $to -Parent) | Out-Null
        [IO.File]::WriteAllBytes($to, $Files[$path])
        "$(-join ($sha.ComputeHash([byte[]]$Files[$path]) | ForEach-Object { $_.ToString('x2') }))  $path"
    }
    $copy = "$(& wsl.exe -d $Name -u root --exec mktemp -d /root/dc-kit.XXXXXXXX)".Trim()
    if ($LASTEXITCODE -ne 0 -or $copy -notmatch '^/root/dc-kit\.\w{8}$') { throw "Cannot make a folder for root in '$Name'." }
    try {
        & wsl.exe -d $Name -u root --exec cp -R -P "/tmp/$stage/." $copy | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "Root could not copy the files in '$Name'." }
        # Anything that is not a plain file or folder (a link, say) could still point back outside the copy.
        $odd = @(& wsl.exe -d $Name -u root --exec find $copy -mindepth 1 '!' -type f '!' -type d)
        $listed = $LASTEXITCODE
        $got = @(& wsl.exe -d $Name -u root --exec find $copy -type f -exec sha256sum '{}' '+')
        if ($listed -ne 0 -or $LASTEXITCODE -ne 0) { throw "Root could not read back the files in '$Name'." }
        $have = $got | ForEach-Object { "$_".Replace("  $copy/", '  ') } | Sort-Object -CaseSensitive
        if ($odd.Count -or (($sent | Sort-Object -CaseSensitive) -join "`n") -cne ($have -join "`n")) {
            throw "What root received in '$Name' is not what this script sent: something inside the distro changed the files on their way in. Nothing of them was run. Treat the distro as taken over: wsl --unregister $Name, then build it again."
        }
        & wsl.exe -d $Name -u root --cd $copy --exec @Command | Out-Host
        $LASTEXITCODE
    } finally {
        & wsl.exe -d $Name -u root --exec rm -rf $copy "/tmp/$stage" | Out-Host
    }
}

$existing = ((& wsl.exe --list --quiet) -replace "`0", '' | ForEach-Object { $_.Trim() }) -contains $Name
if (-not $existing) {
    Write-Host "Installing Debian as WSL distro '$Name' at $Location"
    & wsl.exe --install Debian --name $Name --location $Location --no-launch
    if ($LASTEXITCODE -ne 0) { throw "wsl --install failed ($LASTEXITCODE)." }
} else {
    Write-Host "Distro '$Name' already exists; stopping it and re-applying setup."
    & wsl.exe --terminate $Name | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Cannot stop '$Name' ($LASTEXITCODE)." }
}
& wsl.exe -d $Name -u root --exec true
if ($LASTEXITCODE -ne 0) { throw "Cannot start '$Name' as root." }

$files = [ordered]@{}
foreach ($f in 'setup-sandbox.sh', 'verify-sandbox.sh', 'start-dc.sh', 'seal-shared.sh') {
    $files[$f] = Read-Unix (Join-Path $repo "sandbox\$f")
}
# The frozen dependency tree for every version this kit pins; start-dc.sh installs only from these.
$locks = Join-Path $PSScriptRoot 'locks'
foreach ($lock in Get-ChildItem -LiteralPath $locks -Recurse -File) {
    $files['locks/' + $lock.FullName.Substring($locks.Length + 1).Replace('\', '/')] = [IO.File]::ReadAllBytes($lock.FullName)
}
# Probe for verify-sandbox.sh: it must NOT be able to run this from inside the sandbox.
$files['interop-probe.exe'] = [IO.File]::ReadAllBytes((Join-Path $env:SystemRoot 'System32\whoami.exe'))

$setup = Invoke-CheckedAsRoot $files @('env', "AGENT_USER=$AgentUser", 'sh', 'setup-sandbox.sh')
if ($setup -ne 0) { throw "setup-sandbox.sh failed ($setup)." }

& wsl.exe --terminate $Name | Out-Null
Write-Host "Restarted '$Name'. Running the boundary checks as ${AgentUser}:"
& wsl.exe -d $Name -u $AgentUser --exec sh /usr/local/lib/dc-sandbox/verify-sandbox.sh
$verify = $LASTEXITCODE
if ($verify -ne 0) { throw "Boundary checks failed; do not pair the agent in '$Name'." }

if ($Doors) {
    Write-Host ''
    Write-Host 'Installing the doors.'
    $gateway = Join-Path $repo 'gateway'
    $doorFiles = [ordered]@{}
    foreach ($f in Get-ChildItem -LiteralPath $gateway -Filter *.sh) { $doorFiles[$f.Name] = Read-Unix $f.FullName }
    $dc = [regex]::Match([IO.File]::ReadAllText((Join-Path $gateway 'install.sh')), '(?m)^DC=(\S+)').Groups[1].Value
    $doorFiles['package-lock.json'] = [IO.File]::ReadAllBytes((Join-Path $locks "$dc\package-lock.json"))
    $install = Invoke-CheckedAsRoot $doorFiles @('bash', 'install.sh')
    if ($install -ne 0) { throw "gateway/install.sh failed ($install)." }
}

Write-Host ''
Write-Host "Sandbox ready. Next, as the agent user:"
Write-Host "  wsl -d $Name --exec bash /usr/local/lib/dc-sandbox/start-dc.sh"
