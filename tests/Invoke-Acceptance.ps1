# SPDX-License-Identifier: MPL-2.0

<#
.SYNOPSIS
  Tests the whole kit on real WSL in a throwaway distro, and writes a receipt.

.DESCRIPTION
  Builds a new distro with New-DcSandbox.ps1, installs the pinned agent, talks to it, installs
  and attacks the doors, and then breaks the sandbox on purpose: the boundary test must fail
  with interop and drives back on, and pass again after the setup is re-applied. The distro is
  removed at the end. Your own distros are not used. Takes several minutes and downloads about
  the same as a normal set-up (Debian from Microsoft, Node, npm and apt packages, Go modules).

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
function Set-Up {
    $out = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repo 'windows\New-DcSandbox.ps1') -Name $name -Location (Join-Path $Location $name) 2>&1 | Out-String
    [pscustomobject]@{ Ok = $LASTEXITCODE -eq 0 -and $out -match 'RESULT: all boundary checks passed'; Text = $out }
}
$verify = 'sh', '/usr/local/lib/dc-sandbox/verify-sandbox.sh'
$startDc = 'bash', '/usr/local/lib/dc-sandbox/start-dc.sh', '--install-only'

try {
    $r = Set-Up
    Step 'a new sandbox is built and passes its boundary test' $r.Ok
    if (-not $r.Ok) { $r.Text; throw 'No sandbox to test.' }

    # Everything the tests need, with Unix line endings.
    $share = "\\wsl.localhost\$name\tmp\kit"
    New-Item -ItemType Directory -Path $share | Out-Null
    $version = [regex]::Match([IO.File]::ReadAllText((Join-Path $repo 'sandbox\start-dc.sh')), '(?m)^VERSION=(\S+)').Groups[1].Value
    foreach ($f in @(Get-ChildItem (Join-Path $repo 'gateway') -Filter *.sh) + @(Get-Item (Join-Path $repo "windows\locks\$version\package-lock.json"), (Join-Path $PSScriptRoot 'contract.mjs'))) {
        [IO.File]::WriteAllText((Join-Path $share $f.Name), ([IO.File]::ReadAllText($f.FullName) -replace "`r`n", "`n"), [Text.UTF8Encoding]::new($false))
    }

    $out = In-Distro dcagent $startDc
    Step 'the pinned agent installs from the frozen lockfile' ($LASTEXITCODE -eq 0) (Last $out)
    $out = In-Distro dcagent @('node', '/tmp/kit/contract.mjs', "/home/dcagent/dc/$version/node_modules/@wonderwhy-er/desktop-commander/dist/index.js", $version)
    Step 'the agent answers as an MCP server' ($LASTEXITCODE -eq 0) (Last $out)

    $lock = "/usr/local/lib/dc-sandbox/locks/$version/package-lock.json"
    $null = In-Distro dcagent @('sh', '-c', "echo x >> $lock")
    Step 'the agent cannot change the lockfile' ($LASTEXITCODE -ne 0)
    $null = In-Distro root @('sed', '-i', 's/sha512-Kx4/sha512-Xx4/', $lock)
    $out = In-Distro dcagent $startDc
    Step 'a lockfile that is not the pin is refused' ($LASTEXITCODE -ne 0 -and $out -match 'not the pin') (Last $out)

    $out = In-Distro root @('bash', '/tmp/kit/install.sh')
    Step 'the doors install, with nothing on' ($LASTEXITCODE -eq 0 -and $out -match 'Installed\. Nothing is on\.') (Last $out)
    $out = In-Distro dcagent @('/opt/doors/test-doors.sh')
    $ok = $LASTEXITCODE -eq 0 -and (Last $out) -match '^[1-9]\d* passed, 0 failed$'
    Step 'every attempt to get through the doors fails' $ok (Last $out)
    if (-not $ok) { ($out -split "`n") -match '^FAIL' }

    # Negative control: undo what the sandbox is for, and the boundary test has to notice.
    $null = In-Distro root @('sed', '-i', '/^systemd/!s/=false/=true/', '/etc/wsl.conf')
    & wsl.exe --terminate $name | Out-Null
    $out = In-Distro dcagent $verify
    $code = $LASTEXITCODE
    foreach ($want in 'FAIL  Windows drives are mounted', 'FAIL  /etc/wsl.conf does not set', 'FAIL  a Windows program ran from inside', 'FAIL  Windows executables are on PATH') {
        Step "opened on purpose, the test says: $want" ($code -ne 0 -and $out.Contains($want))
    }
    $out = In-Distro dcagent @('bash', '/usr/local/lib/dc-sandbox/start-dc.sh')
    Step 'and the agent does not start there' ($LASTEXITCODE -ne 0) (Last $out)

    $r = Set-Up
    Step 're-applying the setup seals it again' $r.Ok
    $out = In-Distro dcagent $startDc
    Step 'and puts the right lockfile back' ($LASTEXITCODE -eq 0) (Last $out)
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
    wsl     = (((& wsl.exe --version) -replace "`0", '')[0] -replace '^[^\d]*', '').Trim()
    node    = $tests.node
    debian  = $tests.debian
    steps   = $steps
}
New-Item -ItemType Directory -Force -Path (Split-Path $Receipt -Parent) | Out-Null
[IO.File]::WriteAllText($Receipt, (($body | ConvertTo-Json -Depth 5) -replace "`r`n", "`n") + "`n", [Text.UTF8Encoding]::new($false))
Write-Host "RESULT: $($body.result), $failed of $($steps.Count) steps failed. Receipt: $Receipt"
if ($failed) { exit 1 }
