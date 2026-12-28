# SPDX-License-Identifier: MPL-2.0
# Keeps the pinned Desktop Commander remote agent running. To stop it, close its window.
# Only Start-DesktopCommander.ps1 may start it, so no unchecked version ever runs.
# The version it may start. To change it: read the release notes, get the new hash with
#   npm view @wonderwhy-er/desktop-commander@<version> dist.integrity
# and add the lock under locks\<version>.
$version = '0.3.9'
$integrity = 'sha512-RUqiCRTXCxCfdnku7PxanAdVNkc5qrl+zL0hdIZmoP2jCZNBBomLI3e4mzEWZeQkeFFR+uauFbPSJFJ8FNqSaw=='

$log = Join-Path $PSScriptRoot 'watchdog.log'
function Log($m) { Add-Content -Path $log -Value "$(Get-Date -Format s) $m" }

# Only one watchdog at a time.
$mutex = New-Object System.Threading.Mutex($false, 'Local\DesktopCommanderWatchdog')
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) { exit }

$Host.UI.RawUI.WindowTitle = 'Desktop Commander watchdog (locked version)'
Log 'watchdog started'
while ($true) {
    $running = Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
        Where-Object { $_.CommandLine -match 'desktop-commander\\dist\\index\.js"?\s+remote' }
    if ($running) { Start-Sleep -Seconds 30; continue }
    Log "starting locked version $version"
    try {
        & (Join-Path $PSScriptRoot 'Start-DesktopCommander.ps1') -Version $version -Integrity $integrity -NoPause
        Log "stopped, exit code $LASTEXITCODE"
    } catch { Log "did not start: $_" }
    Start-Sleep -Seconds 15
}
