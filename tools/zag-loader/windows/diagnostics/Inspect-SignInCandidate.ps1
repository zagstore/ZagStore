& {
# Zag Loader 1.2.3 (8): read-only sign-in candidate check for testers.
# Reports whether the installed files are exactly the R4 candidate (commit
# 83552807) and, for one Apple ID typed here, whether a saved authentication
# (ADI) device, a saved session and a recovery archive exist on this PC.
#
# It never decrypts, reads, copies, changes or deletes any record, never signs
# in and never connects to the network. The Apple ID you type is used only to
# compute record names in memory: neither the address nor the record names are
# written to the report. Works in Windows PowerShell 5.1 and PowerShell 7.
$ErrorActionPreference = 'Stop'
$r4 = [ordered]@{
    'ZagLoader.exe'                        = '1033d9ca7165d3b7ae3466756ef586e54575202e4fbbd073e7f326a74f4bd640'
    'helpers\zag_desktop.exe'              = '363ae18ad27fc111d0d8fbaf61a65ff0a1a2e8d9a5b19e333ebc2e77ed3c91da'
    'helpers\apple_auth_client.dll'        = 'c6c39c1f74765e88eb930d1df14a5b8fa83e4be2b6ffbbba62549c2a2c10271d'
    'tools\zag-loader\desktop.py'          = '4d436a0d2d22e59cb3c3b438512f1ade8b32a70faf90fb57de2d1674f901016f'
    'tools\zag-loader\ui_protocol.py'      = '62e9078215dacb6f1a9acd5aa4c61168337f813f74a1dc45f593fe73c3bcb8e9'
    'tools\zag-loader\windows_anisette.py' = 'daf31bc83d9fcd9eca2c13b91da4af1030f87141edd34730037c5c18f3bb39e8'
    'tools\zag-loader\adi_recovery.py'     = '7c61791f51768f2d0e721e7666be6d1981136b541a828a3be3d940013a40511d'
}
$lines = New-Object System.Collections.Generic.List[string]
function Add([string] $text) { $lines.Add($text); Write-Host $text }
function Sha256Text([string] $text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
# Same names as the app: sha256 of the compact JSON array of the scope parts.
function Scope([string[]] $parts) { Sha256Text ('[' + (($parts | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']') }

Add 'Zag Loader sign-in candidate check (read-only, sanitised)'
Add ('Collected (UTC): ' + (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm'))
Add ('Windows: ' + [Environment]::OSVersion.VersionString + '; UI culture: ' + (Get-UICulture).Name)
Add ''
Add '== Installed files'
$candidates = @((Join-Path $env:LOCALAPPDATA 'Programs\Zag Loader'), (Join-Path $env:ProgramFiles 'Zag Loader'))
$custom = Read-Host 'Folder containing ZagLoader.exe (press Enter to search the usual install folders)'
if ($custom) { $candidates = @($custom.Trim('"')) }
$install = $candidates | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'ZagLoader.exe') -PathType Leaf } | Select-Object -First 1
if (-not $install) {
    Add 'ZagLoader.exe not found. Run again and enter the folder that contains it.'
} else {
    Add ('Location: ' + $(if ($install -like "$env:LOCALAPPDATA*") { 'per-user installation' } elseif ($install -like "$env:ProgramFiles*") { 'Program Files' } else { 'other folder (portable?)' }))
    $exact = $true
    foreach ($relative in $r4.Keys) {
        $path = Join-Path $install $relative
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
            $same = $hash -eq $r4[$relative]
            if (-not $same) { $exact = $false }
            Add ("{0}: {1} ({2})" -f $relative, $(if ($same) { 'matches R4' } else { 'DIFFERENT' }), $hash.Substring(0, 16))
        } else {
            $exact = $false
            Add ("{0}: missing" -f $relative)
        }
    }
    Add ('Verdict: ' + $(if ($exact) { 'exactly the R4 candidate (83552807)' } else { 'NOT the R4 candidate' }))
}
Add ''
Add '== Saved settings'
$data = Join-Path $env:LOCALAPPDATA 'Zag Loader'
$prefs = Join-Path $data 'desktop.json'
$accounts = @()
if (Test-Path -LiteralPath $prefs -PathType Leaf) {
    try {
        $settings = Get-Content -LiteralPath $prefs -Raw | ConvertFrom-Json
        $accounts = @($settings.Accounts | Where-Object { $_ -is [string] })
        Add ('desktop.json: readable; remembered Apple IDs: ' + $accounts.Count)
    } catch { Add 'desktop.json: present but unreadable' }
} else { Add 'desktop.json: missing (fresh installation or never saved)' }
Add ('Set-aside unreadable settings files: ' + @(Get-ChildItem -LiteralPath $data -Filter 'desktop.unreadable-*.json' -File -ErrorAction SilentlyContinue).Count)
Add ''
Add '== Authentication records (names only; nothing is decrypted)'
$store = Join-Path $data 'Credentials'
if (Test-Path -LiteralPath $store) {
    Add ('Saved records: ' + @(Get-ChildItem -LiteralPath $store -Filter 'item-*.dpapi' -File).Count +
         ' device/identity, ' + @(Get-ChildItem -LiteralPath $store -Filter 'session-*.dpapi' -File).Count + ' sessions')
} else { Add 'Credentials folder: missing (no Apple ID has been used on this PC)' }
Add ('Backup folders (ADI-backup-*, Preserved-*): ' + @(Get-ChildItem -LiteralPath $data -Directory -ErrorAction SilentlyContinue |
     Where-Object { $_.Name -like 'ADI-backup-*' -or $_.Name -like 'Preserved-*' }).Count)
$email = (Read-Host 'Apple ID that failed (used only on this PC, never written to the report; Enter to skip)').Trim()
if ($email) {
    if ($email -notmatch '\A[\x21-\x7e]+@[\x21-\x7e]+\z' -or $email -match '["\\]') {
        Add 'That Apple ID cannot be checked by this script (non-ASCII or unusual characters).'
    } else {
        $account = $email.ToLowerInvariant()
        $deviceRecord = Join-Path $store ('item-' + (Scope @('anisette', 'clean-room-windows-parity-v1', $account)) + '.dpapi')
        $session = Join-Path $store ('session-' + (Scope @('native-xcode-auth-v1', $account)) + '.dpapi')
        $index = Join-Path $store ('item-' + (Scope @('anisette-archive-index-v1', 'clean-room-windows-parity-v1', $account)) + '.dpapi')
        $listed = @($accounts | Where-Object { $_.ToLowerInvariant() -eq $account }).Count -gt 0
        Add ('This Apple ID is in the sidebar list: ' + $listed)
        Add ('This Apple ID has a saved authentication device (ADI profile): ' + (Test-Path -LiteralPath $deviceRecord))
        if (Test-Path -LiteralPath $deviceRecord) {
            Add ('  saved device last written (UTC): ' + (Get-Item -LiteralPath $deviceRecord).LastWriteTimeUtc.ToString('yyyy-MM-dd HH:mm'))
        }
        Add ('This Apple ID has a saved session: ' + (Test-Path -LiteralPath $session))
        Add ('This Apple ID has a recovery archive index (a new device was set up before): ' + (Test-Path -LiteralPath $index))
    }
    $email = $null
}
Add ''
Add 'Also paste the text from Copy Diagnostics after the failed sign-in. Review both before sharing.'
$out = Join-Path ([Environment]::GetFolderPath('Desktop')) ('ZagLoader-SignIn-Check-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
[IO.File]::WriteAllLines($out, $lines)
Write-Host ''
Write-Host "Saved: $out"
}
