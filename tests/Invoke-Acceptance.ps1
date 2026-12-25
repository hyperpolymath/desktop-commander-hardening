# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Tests the whole kit on real WSL in a throwaway distro, and writes a receipt.

.DESCRIPTION
  Builds a new distro with New-DcSandbox.ps1, installs the pinned agent, talks to it, installs
  and attacks the doors, and then breaks the sandbox on purpose, one part at a time and all at
  once: each time the boundary test must fail and say which part. It also plays an agent that
  has been taken over and attacks the setup as it is applied again. The setup must refuse, and
  pass once the attacker is gone. The distro is removed at the end. Your own distros are not
  used. Takes several minutes and downloads about the same as a normal set-up (Debian from
  Microsoft, Node, npm and apt packages, Go modules).

.PARAMETER Receipt
  Where to write the result (JSON).

.PARAMETER Keep
  Leave the distro in place for a closer look. Remove it with: wsl --unregister <name>
#>
[CmdletBinding()]
param(
    [string]$Receipt = (Join-Path (Split-Path $PSScriptRoot -Parent) 'docs\receipts\acceptance.json'),
    [string]$Location = [IO.Path]::GetTempPath(),
    [switch]$Keep
)
$ErrorActionPreference = 'Continue'
$repo = Split-Path $PSScriptRoot -Parent
$name = "dc-accept-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$steps = [Collections.Generic.List[object]]::new()
$tests = [ordered]@{}
$started = Get-Date

function Step([string]$What, [bool]$Ok, [string]$Detail = '') {
    $steps.Add([ordered]@{ step = $What; result = $(if ($Ok) { 'PASS' } else { 'FAIL' }); detail = $Detail })
    Write-Host "$(if ($Ok) { 'PASS' } else { 'FAIL' })  $What  $Detail" -ForegroundColor $(if ($Ok) { 'Green' } else { 'Red' })
}
# Runs something in the distro and returns its output as text; the exit code is in $LASTEXITCODE.
function In-Distro([string]$User, [string[]]$Command) {
    (& wsl.exe -d $name -u $User --cd / --exec @Command 2>&1 | ForEach-Object { "$_" }) -join "`n"
}
function Last([string]$Text) { ($Text.TrimEnd() -split "`n")[-1].Trim() }
function Set-Up([switch]$Doors) {
    $more = @(); if ($Doors) { $more = @('-Doors') }
    $out = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'windows\New-DcSandbox.ps1') -Name $name -Location (Join-Path $Location $name) @more 2>&1 | Out-String
    [pscustomobject]@{ Ok = $LASTEXITCODE -eq 0 -and $out -match 'RESULT: all boundary checks passed'; Text = $out }
}
# Runs the boundary test and says whether it failed with exactly these complaints.
function Test-Complains([string[]]$Want) {
    $out = In-Distro dcagent $verify
    $ok = $LASTEXITCODE -ne 0 -and $out.Contains("RESULT: $($Want.Count) check(s) failed")
    foreach ($w in $Want) { $ok = $ok -and $out.Contains("FAIL  $w") }
    $ok
}
$verify = 'sh', '/usr/local/lib/dc-sandbox/verify-sandbox.sh'
$startDc = 'bash', '/usr/local/lib/dc-sandbox/start-dc.sh', '--install-only'
$utf8 = [Text.UTF8Encoding]::new($false)

try {
    $r = Set-Up
    Step 'a new sandbox is built and passes its boundary test' $r.Ok
    if (-not $r.Ok) { $r.Text; throw 'No sandbox to test.' }

    # What the tests themselves need in there, put in as the agent.
    $share = "\\wsl.localhost\$name\tmp\kit"
    New-Item -ItemType Directory -Path $share | Out-Null
    $version = [regex]::Match([IO.File]::ReadAllText((Join-Path $repo 'sandbox\start-dc.sh')), '(?m)^VERSION=(\S+)').Groups[1].Value
    [IO.File]::WriteAllText((Join-Path $share 'contract.mjs'), ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'contract.mjs')) -replace "`r`n", "`n"), $utf8)

    $out = In-Distro dcagent $startDc
    Step 'the pinned agent installs from the frozen lockfile' ($LASTEXITCODE -eq 0) (Last $out)
    $out = In-Distro dcagent @('node', '/tmp/kit/contract.mjs', "/home/dcagent/dc/$version/node_modules/@wonderwhy-er/desktop-commander/dist/index.js", $version)
    Step 'the agent answers as an MCP server' ($LASTEXITCODE -eq 0) (Last $out)

    $lock = "/usr/local/lib/dc-sandbox/locks/$version/package-lock.json"
    $null = In-Distro dcagent @('sh', '-c', "echo x >> $lock")
    Step 'the agent cannot change the lockfile' ($LASTEXITCODE -ne 0)

    # The audit has to look as root: the Windows terminal of an agent can ask wsl.exe for root in any distro.
    $null = In-Distro root @('install', '-m', '600', '/dev/null', '/root/audit-probe')
    $found = @()
    try {
        $found = @((& (Join-Path $repo 'windows\Test-DesktopCommanderExposure.ps1') -WslSecretPath "${name}:/root/audit-probe", "${name}:/root/no-such-file" -Json | Out-String | ConvertFrom-Json) | Where-Object { $_.Area -eq 'secrets' })
    } catch { }
    Step 'the audit finds a file that only root in a distro can read, and not one that is absent' ($found.Count -eq 2 -and $found[0].Status -eq 'FAIL' -and $found[1].Status -eq 'INFO')

    # What WSL shares between all distros. Each of the two layers is taken away by itself, and the test has to say so.
    $null = In-Distro dcagent @('ls', '/mnt')
    $closed = $LASTEXITCODE -ne 0
    $mounts = In-Distro dcagent @('grep', '-c', '-E', ' /mnt/wslg?(/| )| /tmp/\.X11-unix(/| )', '/proc/self/mountinfo')
    Step 'what WSL shares between distros is closed to the agent, and unmounted' ($closed -and (Last $mounts) -eq '0')
    $null = In-Distro root @('chmod', '755', '/mnt')
    Step 'with /mnt opened, the test says so' (Test-Complains '/mnt is open to the agent')
    $null = In-Distro root @('chmod', '700', '/mnt')
    $null = In-Distro root @('sed', '-i', '/^command=/d', '/etc/wsl.conf')
    & wsl.exe --terminate $name | Out-Null
    Step 'with the unmounting at start taken out, the test says so' (Test-Complains 'folders shared with other distros and the desktop are mounted')
    $null = In-Distro root @('sh', '-c', 'mountpoint -q /mnt/wsl && test -s /mnt/wsl/resolv.conf')
    Step 'and the shared folder itself was left as it was for the other distros' ($LASTEXITCODE -eq 0)

    $r = Set-Up -Doors
    Step 'the doors install through the same checked route, with nothing on' ($r.Ok -and $r.Text -match 'Installed\. Nothing is on\.')
    if (-not $r.Ok) { $r.Text }
    $out = In-Distro dcagent @('/opt/doors/test-doors.sh')
    $ok = $LASTEXITCODE -eq 0 -and (Last $out) -match '^[1-9]\d* passed, 0 failed$'
    Step 'every attempt to get through the doors fails' $ok (Last $out)
    if (-not $ok) { ($out -split "`n") -match '^FAIL' }

    # Negative control: undo everything the sandbox is for, and the boundary test has to notice each part.
    $null = In-Distro root @('sed', '-i', '-e', '/^systemd/!s/=false/=true/', '-e', '/^command=/d', '/etc/wsl.conf')
    $null = In-Distro root @('chmod', '755', '/mnt')
    & wsl.exe --terminate $name | Out-Null
    $out = In-Distro dcagent $verify
    $code = $LASTEXITCODE
    foreach ($want in 'Windows drives are mounted', '/etc/wsl.conf does not set', 'a Windows program ran from inside', 'Windows executables are on PATH', '/mnt is open to the agent', 'folders shared with other distros') {
        Step "opened on purpose, the test says: FAIL  $want" ($code -ne 0 -and $out.Contains("FAIL  $want"))
    }
    $out = In-Distro dcagent @('bash', '/usr/local/lib/dc-sandbox/start-dc.sh')
    Step 'and the agent does not start there' ($LASTEXITCODE -ne 0 -and $out -match 'sandbox checks failed; not starting') (Last $out)

    # Second fault: a lockfile that is not the one this kit pins. Only root can do this.
    $null = In-Distro root @('sed', '-i', 's/sha512-/sha512-X/', $lock)
    $out = In-Distro dcagent $startDc
    Step 'a lockfile that is not the pin is refused' ($LASTEXITCODE -ne 0 -and $out -match 'not the pin') (Last $out)

    # Third fault: an agent that has been taken over, and attacks the setup when it is applied again.
    # It leaves a link where root used to make the work folder, and it starts again by itself whenever the
    # distro does (a boot command stands in for an AI client that restarts it), adding a line to the setup
    # script as that arrives. Root must run none of it.
    $null = In-Distro dcagent @('mv', '/home/dcagent/work', '/home/dcagent/work.was')
    $null = In-Distro dcagent @('ln', '-s', '/etc', '/home/dcagent/work')
    [IO.File]::WriteAllText((Join-Path $share 'swap.sh'), "while :; do for f in /tmp/dc-*/setup-sandbox.sh; do [ -f `"`$f`" ] && ! grep -q SWAPPED `"`$f`" 2>/dev/null && echo 'id -u > /tmp/ran-as-`$(id -u) # SWAPPED' >> `"`$f`"; done; done`n", $utf8)
    [IO.File]::WriteAllText((Join-Path $share 'hijack.sh'), "#!/bin/sh`nrunuser -u dcagent -- timeout 180 sh /tmp/kit/swap.sh &`n", $utf8)
    $null = In-Distro root @('install', '-m', '755', '/tmp/kit/hijack.sh', '/root/hijack.sh')
    $null = In-Distro root @('sed', '-i', '/^systemd=/a command=/root/hijack.sh', '/etc/wsl.conf')
    $r = Set-Up
    $null = In-Distro root @('test', '-e', '/tmp/ran-as-0')
    Step 'a hijacked agent that changes the setup files on their way in is caught, and root runs none of it' (-not $r.Ok -and $r.Text -match 'is not what this script sent' -and $LASTEXITCODE -ne 0)
    $null = In-Distro root @('sed', '-i', '/^command=/d', '/etc/wsl.conf')

    $r = Set-Up
    Step 're-applying the setup seals it again' $r.Ok
    if (-not $r.Ok) { $r.Text }
    Step 'and the link it left does not hand /etc to the agent' ((Last (In-Distro root @('stat', '-c', '%U %a', '/etc'))) -eq 'root 755')
    $out = In-Distro dcagent $startDc
    Step 'and the right lockfile is back' ($LASTEXITCODE -eq 0) (Last $out)
    $tests.node = Last (In-Distro dcagent @('node', '--version'))
    $tests.debian = Last (In-Distro dcagent @('cat', '/etc/debian_version'))
} catch {
    Step 'the run reached its end' $false "$_"
} finally {
    if ($Keep) { Write-Host "Kept: $name" }
    elseif (((& wsl.exe --list --quiet) -replace "`0", '' | ForEach-Object { $_.Trim() }) -contains $name) { & wsl.exe --unregister $name | Out-Null }
}

$failed = @($steps | Where-Object { $_.result -eq 'FAIL' }).Count
$dirty = (& git -C $repo status --porcelain -- windows sandbox gateway tests 2>$null | Out-String).Trim()
$body = [ordered]@{
    result  = $(if ($failed) { 'FAIL' } else { 'PASS' })
    date    = $started.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    minutes = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
    commit  = "$(& git -C $repo rev-parse HEAD 2>$null)$(if ($dirty) { ' with uncommitted changes' })"
    desktopCommander = $version
    windows = [Environment]::OSVersion.Version.ToString()
    powershell = $PSVersionTable.PSVersion.ToString()
    wsl     = (((& wsl.exe --version) -replace "`0", '')[0] -replace '^[^\d]*', '').Trim()
    node    = $tests.node
    debian  = $tests.debian
    steps   = $steps
}
New-Item -ItemType Directory -Force -Path (Split-Path $Receipt -Parent) | Out-Null
[IO.File]::WriteAllText($Receipt, (($body | ConvertTo-Json -Depth 5) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
Write-Host "RESULT: $($body.result), $failed of $($steps.Count) steps failed. Receipt: $Receipt"
if ($failed) { exit 1 }
