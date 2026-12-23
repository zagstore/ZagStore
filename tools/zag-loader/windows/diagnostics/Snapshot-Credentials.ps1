# Zag Loader (Windows), controlled testing only. Lists the SHA-256 of every
# encrypted credential record (all Apple IDs) in a new Snapshot-<time> folder.
# Records are only hashed: none is read, decrypted, changed or moved.
& {
    $ErrorActionPreference = 'Stop'
    try {
        if (Get-Process ZagLoader -ErrorAction SilentlyContinue) { throw 'Quit Zag Loader first.' }
        $root = Join-Path $env:LOCALAPPDATA 'Zag Loader'
        $credentials = Join-Path $root 'Credentials'
        $records = @(Get-ChildItem -LiteralPath $credentials -File | Where-Object { $_.Name -match '^(item|session)-[0-9a-f]{64}\.dpapi$' } | Sort-Object Name)
        if ($records.Count -eq 0) { throw 'No credential records found.' }
        $folder = Join-Path $root ('Snapshot-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        if (Test-Path -LiteralPath $folder) { throw 'The snapshot folder already exists; wait a second and run again.' }
        New-Item -ItemType Directory -Path $folder | Out-Null
        $lines = @($records | ForEach-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash + '  ' + $_.Name })
        Set-Content -LiteralPath (Join-Path $folder 'credentials.sha256') -Value $lines -Encoding ASCII
        Write-Host ("SNAPSHOT: {0} records ({1} item, {2} session) listed in {3}. No record was changed." -f $records.Count,
            @($records | Where-Object Name -like 'item-*').Count, @($records | Where-Object Name -like 'session-*').Count, (Split-Path $folder -Leaf)) -ForegroundColor Green
    } catch {
        Write-Host ('STOPPED: ' + $_.Exception.Message + ' No record was changed.') -ForegroundColor Red
    }
}
