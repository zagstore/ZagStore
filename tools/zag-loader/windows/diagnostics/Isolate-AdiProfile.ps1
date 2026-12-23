# Zag Loader (Windows): set aside ONE Apple ID's local ADI profile so that the
# next sign-in with that Apple ID provisions a fresh one. Nothing is deleted:
# the file is copied to a backup folder, the copy is verified, and only then is
# the original removed. Other Apple IDs, sessions, credentials and pairings
# are not touched. The Apple ID is used only on this PC to find the file name.
$ErrorActionPreference = 'Stop'
if (Get-Process ZagLoader -ErrorAction SilentlyContinue) { throw 'Quit Zag Loader first. Nothing changed.' }
function Get-AdiFileName([string] $appleId) {
    # Same as the engine: sha256 of ["anisette","clean-room-windows-parity-v1",<lowercased Apple ID>]
    $json = '["anisette","clean-room-windows-parity-v1","' + $appleId.ToLowerInvariant() + '"]'
    $digest = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($json))
    'item-' + (-join ($digest | ForEach-Object { $_.ToString('x2') })) + '.dpapi'
}
if ((Get-AdiFileName 'Test.User@Example.com') -ne 'item-d3a4747218ce47dbe36ffa634dada9281546dd1932a6f7890479387db54bc035.dpapi') {
    throw 'Self-check failed. Nothing changed.'
}
$appleId = (Read-Host 'Apple ID exactly as entered in Zag Loader').Trim()
if ($appleId -notmatch '^[!-~]+@[!-~]+$' -or $appleId -match '["\\]') { throw 'Unexpected Apple ID format. Nothing changed.' }
$name = Get-AdiFileName $appleId
$adi = Join-Path $env:LOCALAPPDATA "Zag Loader\Credentials\$name"
if (-not (Test-Path -LiteralPath $adi -PathType Leaf)) { throw 'No Windows ADI profile exists for this Apple ID. Nothing changed.' }
$backup = Join-Path $env:LOCALAPPDATA ('Zag Loader\ADI-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Path $backup | Out-Null
Copy-Item -LiteralPath $adi -Destination (Join-Path $backup $name)
if ((Get-FileHash -LiteralPath $adi).Hash -ne (Get-FileHash -LiteralPath (Join-Path $backup $name)).Hash) {
    throw 'Backup verification failed. The original profile was kept.'
}
Remove-Item -LiteralPath $adi
Write-Host "Set aside: $name"
Write-Host "Backup:    $backup"
