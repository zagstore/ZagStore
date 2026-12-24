param(
    [Parameter(Mandatory = $true)][string] $Previous,   # installer of the earlier candidate
    [Parameter(Mandatory = $true)][string] $Installer   # installer under test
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
# Saved credentials: 3 synthetic sessions and 5 synthetic ADI device records
# are written through the previous candidate's store format before the
# upgrade; afterwards every record file is byte-identical, still decrypts to
# what was written, and the 3 sessions are shown signed in.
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
$credentials = Join-Path $data 'Credentials'
if (Test-Path -LiteralPath $credentials) { throw 'The runner already has Zag Loader credentials; refusing to replace them.' }
$seedState = Join-Path $env:RUNNER_TEMP 'zag-upgrade-credentials.state'
function Credentials([string] $mode) {
    $env:PYTHONPATH = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    try { python -B (Join-Path $PSScriptRoot 'seed-upgrade-credentials.py') $mode ($accounts -join ',') $seedState }
    finally { Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue }
    if ($LASTEXITCODE -ne 0) { throw "Saved credential check failed ($mode)" }
}
# Only the seeded records are compared: the app also keeps its Zag Store
# release history (anti-rollback records and a lock file) in this folder.
$seededNames = @()
function CredentialDigests { ($seededNames | ForEach-Object { $path = Join-Path $credentials $_; $_ + ' ' + $(if (Test-Path -LiteralPath $path) { Digest $path } else { 'missing' }) }) -join "`n" }
function OtherCredentialFiles {
    $other = @(Get-ChildItem -LiteralPath $credentials -File | Where-Object { $seededNames -notcontains $_.Name })
    if (@($other | Where-Object { $_.Name -like 'session-*' }).Count -ne 0) { throw 'A saved Apple ID session appeared that was not seeded.' }
    Write-Host ("  other app records in the credential store (not sessions): " + $other.Count + " (" + (($other | ForEach-Object { $_.Name.Split('-')[0] + '-' + $_.Extension }) | Sort-Object -Unique) -join ', ' + ")")
}
$accounts = @(1..12 | ForEach-Object { "zag-upgrade-$_@example.invalid" })
try {
    Install $Previous
    $null = New-Item -ItemType Directory -Path $data -Force
    $seed = [ordered]@{ Language = 'en'; Theme = 'System'; Channel = 'beta'; Containers = $false
                        Accounts = $accounts; Active = $accounts[3]; PendingSetup = @{} } | ConvertTo-Json -Compress
    [IO.File]::WriteAllText($prefs, $seed, (New-Object Text.UTF8Encoding $false))
    $seeded = Digest $prefs
    Credentials 'seed'
    $seededNames = @(Get-ChildItem -LiteralPath $credentials -File | Sort-Object Name | ForEach-Object Name)
    if ($seededNames.Count -ne 8) { throw 'Expected 8 seeded credential records' }
    $seededCredentials = CredentialDigests
    Install $Installer
    if ((Digest $prefs) -ne $seeded) { throw 'Installing over the previous candidate changed the saved settings.' }
    Write-Host 'PASS: upgrade installation left the saved settings byte-identical'
    $env:ZAG_STARTUP_SIGNED_IN = '3'
    try {
        Launch @('12') 'first-launch'
        Launch @('12') 'restart'
    } finally { Remove-Item Env:ZAG_STARTUP_SIGNED_IN -ErrorAction SilentlyContinue }
    if ((CredentialDigests) -cne $seededCredentials) { throw 'The upgrade or a launch changed a saved session or ADI device record.' }
    Credentials 'verify'
    OtherCredentialFiles
    Write-Host 'PASS: 3 saved sessions and 5 ADI device records byte-identical and readable after the upgrade and two launches; sessions shown signed in'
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
if ((CredentialDigests) -cne $seededCredentials) { throw 'Uninstalling changed the saved credentials.' }
Write-Host 'PASS: installed upgrade and restart test (saved settings survive uninstall)'
