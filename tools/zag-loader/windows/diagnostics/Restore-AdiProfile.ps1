# Zag Loader (Windows): put back the ADI profile saved by Isolate-AdiProfile.ps1
# (the most recent backup). A profile created by the test is kept in the backup
# folder as fresh-<name>, never deleted.
$ErrorActionPreference = 'Stop'
if (Get-Process ZagLoader -ErrorAction SilentlyContinue) { throw 'Quit Zag Loader first. Nothing changed.' }
$backup = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Zag Loader') -Directory -Filter 'ADI-backup-*' | Sort-Object Name | Select-Object -Last 1
if (-not $backup) { throw 'No ADI backup found. Nothing changed.' }
$saved = @(Get-ChildItem -LiteralPath $backup.FullName -File -Filter 'item-*.dpapi')
if ($saved.Count -ne 1) { throw 'Unexpected backup contents. Nothing changed.' }
$target = Join-Path $env:LOCALAPPDATA ('Zag Loader\Credentials\' + $saved[0].Name)
if (Test-Path -LiteralPath $target) {
    Move-Item -LiteralPath $target -Destination (Join-Path $backup.FullName ('fresh-' + $saved[0].Name))
}
Copy-Item -LiteralPath $saved[0].FullName -Destination $target
if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $saved[0].FullName).Hash) { throw 'Restore verification failed.' }
Write-Host "Restored: $($saved[0].Name) from $($backup.FullName)"
