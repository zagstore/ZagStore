# Zag Loader (Windows), controlled testing only: put back the ADI profile and
# session copied by Preserve-AccountState.ps1 (most recent folder). Whatever
# is active now is moved into that folder as replaced-<name>, never deleted.
$ErrorActionPreference = 'Stop'
if (Get-Process ZagLoader -ErrorAction SilentlyContinue) { throw 'Quit Zag Loader first. Nothing changed.' }
$folder = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Zag Loader') -Directory -Filter 'Preserved-*' | Sort-Object Name | Select-Object -Last 1
if (-not $folder) { throw 'No preserved state found. Nothing changed.' }
$saved = @(Get-ChildItem -LiteralPath $folder.FullName -File | Where-Object { $_.Name -match '^(item|session)-[0-9a-f]{64}\.dpapi$' })
if ($saved.Count -ne 2 -or @($saved | Where-Object Name -like 'item-*').Count -ne 1) { throw 'Unexpected preserved contents. Nothing changed.' }
$credentials = Join-Path $env:LOCALAPPDATA 'Zag Loader\Credentials'
foreach ($file in $saved) {
    $target = Join-Path $credentials $file.Name
    if (Test-Path -LiteralPath $target) {
        Move-Item -LiteralPath $target -Destination (Join-Path $folder.FullName ('replaced-' + (Get-Date -Format 'HHmmss') + '-' + $file.Name))
    }
    Copy-Item -LiteralPath $file.FullName -Destination $target
    if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) { throw "Restore verification failed for $($file.Name)." }
}
Write-Host "Restored ADI profile and session from $($folder.FullName)"
