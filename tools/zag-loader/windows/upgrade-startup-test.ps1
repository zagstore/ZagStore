param(
    [Parameter(Mandatory = $true)][string] $Previous,   # installer of the earlier candidate (R3)
    [Parameter(Mandatory = $true)][string] $Installer   # installer under test (R4)
)
# Installed upgrade and restart test (CI only; uses the runner's own profile).
# 1. Install the previous candidate, then seed its saved settings with 12
#    synthetic remembered Apple IDs (exactly as the app serialises them).
# 2. Install the new candidate over it: the settings file must be unchanged.
# 3. Launch twice with --startup-test 12: every Apple ID must be shown at once,
#    and session status restored, while device discovery, the Apple TV list
#    and the update check are held pending; the list must scroll.
# 4. The remembered Apple IDs and the active one are unchanged afterwards.
# 5. An unreadable settings file is reported and kept, never overwritten.
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:RUNNER_TEMP 'zag-upgrade-install'
$data = Join-Path $env:LOCALAPPDATA 'Zag Loader'
$prefs = Join-Path $data 'desktop.json'
if (Test-Path -LiteralPath $prefs) { throw 'The runner already has Zag Loader settings; refusing to replace them.' }
function Install([string] $setup) {
    $run = Start-Process $setup -ArgumentList "/DIR=`"$root`"", '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
    if ($run.ExitCode -ne 0) { throw "Installer failed (exit $($run.ExitCode)): $setup" }
}
function Launch([string[]] $arguments, [string] $name) {
    $log = Join-Path $env:RUNNER_TEMP "zag-startup-$name.log"
    $run = Start-Process (Join-Path $root 'ZagLoader.exe') -ArgumentList (@('--startup-test') + $arguments) -PassThru -Wait -RedirectStandardError $log
    Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Select-String 'PASS:|Startup test:' | ForEach-Object { Write-Host "  $name $($_.Line)" }
    if ($run.ExitCode -ne 0) { Get-Content -LiteralPath $log | Write-Error; throw "Startup test '$name' failed (exit $($run.ExitCode))" }
}
function Digest([string] $path) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash }
$accounts = @(1..12 | ForEach-Object { "zag-upgrade-$_@example.invalid" })
try {
    Install $Previous
    $null = New-Item -ItemType Directory -Path $data -Force
    $seed = [ordered]@{ Language = 'en'; Theme = 'System'; Channel = 'beta'; Containers = $false
                        Accounts = $accounts; Active = $accounts[3]; PendingSetup = @{} } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($prefs, $seed, (New-Object Text.UTF8Encoding $false))
    $seeded = Digest $prefs
    Install $Installer
    if ((Digest $prefs) -ne $seeded) { throw 'Installing over the previous candidate changed the saved settings.' }
    Write-Host 'PASS: upgrade installation left the saved settings byte-identical'
    Launch @('12') 'first-launch'
    Launch @('12') 'restart'
    $after = Get-Content -LiteralPath $prefs -Raw | ConvertFrom-Json
    if ((@($after.Accounts) -join "`n") -cne ($accounts -join "`n")) { throw 'Remembered Apple IDs changed across launches.' }
    if ($after.Active -cne $accounts[3]) { throw 'The active Apple ID changed across launches.' }
    if (@(Get-ChildItem -LiteralPath $data -Filter '*.tmp').Count -ne 0) { throw 'A settings save left a temporary file.' }
    Write-Host 'PASS: 12 remembered Apple IDs and the active one kept across upgrade and two launches'

    $broken = '{"Accounts":["zag-upgrade-1@example.invalid","trunc'
    [IO.File]::WriteAllText($prefs, $broken)
    $brokenDigest = Digest $prefs
    Launch @('0', 'unreadable') 'unreadable-settings'
    $kept = @(Get-ChildItem -LiteralPath $data -Filter 'desktop.unreadable-*.json')
    if ($kept.Count -ne 1 -or (Digest $kept[0].FullName) -ne $brokenDigest) { throw 'The unreadable settings file was not kept intact.' }
    $null = Get-Content -LiteralPath $prefs -Raw | ConvertFrom-Json
    Write-Host 'PASS: unreadable settings reported and kept intact; new settings saved beside them'
    # Leave valid settings behind: the GUI smoke test then proves it never changes them.
    [IO.File]::WriteAllText($prefs, $seed, (New-Object Text.UTF8Encoding $false))
} finally {
    $uninstaller = Join-Path $root 'unins000.exe'
    if (Test-Path -LiteralPath $uninstaller) {
        $run = Start-Process $uninstaller -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
        if ($run.ExitCode -ne 0) { throw "Uninstall failed (exit $($run.ExitCode))" }
    }
}
if (-not (Test-Path -LiteralPath $prefs)) { throw 'Uninstalling removed the saved settings.' }
Write-Host 'PASS: installed upgrade and restart test (saved settings survive uninstall)'
