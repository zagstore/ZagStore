param(
    [Parameter(Mandatory = $true)][string] $Installer,
    # Optional: without it, the UI and account checks run but no screenshots
    # are taken (the capture step needs a fully interactive desktop).
    [string] $Captures = ''
)
# The installed GUI smoke test, separate from packaging (package.ps1
# -SkipGuiSmoke): install the packaged installer silently into a temporary
# folder, launch the installed app with --smoke-test and no global .NET, require
# its four UI captures, uninstall. Same steps as package.ps1 runs inline.
$ErrorActionPreference = 'Stop'
$testRoot = Join-Path $env:RUNNER_TEMP 'zag-gui-smoke-install'
$smoke = Start-Process $Installer -ArgumentList "/DIR=`"$testRoot`"", '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
if ($smoke.ExitCode -ne 0) { throw "Installer failed (exit $($smoke.ExitCode))" }
$uninstaller = Join-Path $testRoot 'unins000.exe'
# The smoke test must never read or change the user's saved settings.
$userSettings = Join-Path $env:LOCALAPPDATA 'Zag Loader\desktop.json'
function SettingsDigest { if (Test-Path -LiteralPath $userSettings) { (Get-FileHash -LiteralPath $userSettings -Algorithm SHA256).Hash } else { 'absent' } }
$settingsBefore = SettingsDigest
try {
    $smokeLog = Join-Path $env:RUNNER_TEMP 'zag-gui-smoke.log'
    if ($Captures) {
        $env:ZAG_SMOKE_SCREENSHOTS = $Captures
        $null = New-Item -ItemType Directory -Path $Captures -Force
    }
    $savedPath = $env:Path
    $savedDotnet = $env:DOTNET_ROOT
    try {
        $env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
        $env:DOTNET_ROOT = Join-Path $testRoot 'missing-global-dotnet'
        $gui = Start-Process (Join-Path $testRoot 'ZagLoader.exe') -ArgumentList '--smoke-test' -PassThru -Wait -RedirectStandardError $smokeLog
    } finally {
        $env:Path = $savedPath
        $env:DOTNET_ROOT = $savedDotnet
    }
    Get-Content -LiteralPath $smokeLog -ErrorAction SilentlyContinue | Select-String 'PASS:' | ForEach-Object { Write-Host $_.Line }
    if ($gui.ExitCode -ne 0) {
        Get-Content -LiteralPath $smokeLog | ForEach-Object { Write-Host $_ }
        throw "Installed GUI smoke test failed (exit $($gui.ExitCode))"
    }
} finally {
    Remove-Item Env:ZAG_SMOKE_SCREENSHOTS -ErrorAction SilentlyContinue
    $uninstall = Start-Process $uninstaller -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
    if ($uninstall.ExitCode -ne 0) { throw "Uninstall failed (exit $($uninstall.ExitCode))" }
}
if ($Captures -and @(Get-ChildItem $Captures -Filter '*.png').Count -ne 4) { throw 'Missing installed UI screenshots' }
if ((SettingsDigest) -ne $settingsBefore) { throw 'The GUI smoke test changed the saved user settings' }
Write-Host "PASS: GUI smoke test left the saved user settings unchanged ($settingsBefore)"
Write-Host 'PASS: installed GUI smoke test'
