#requires -Version 5.1
# Stop the detached sentry started by demo.ps1.
$ErrorActionPreference = "SilentlyContinue"
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
Set-Location $root
$pidFile = ".run\sentry.pid"
if (Test-Path $pidFile) {
    $sentryPid = (Get-Content $pidFile | Select-Object -First 1)
    if ($sentryPid) {
        Stop-Process -Id ([int]$sentryPid) -Force -ErrorAction SilentlyContinue
        Write-Host "stopped sentry (PID $sentryPid)"
    }
    Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
}
else {
    Write-Host "no sentry pid file (.run\sentry.pid)"
}
