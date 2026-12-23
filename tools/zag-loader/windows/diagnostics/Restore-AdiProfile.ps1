# Zag Loader (Windows), controlled testing only. Makes one Apple ID's ADI
# profile from a backup folder YOU name (ADI-backup-<time>) the active one.
# Refuses unless the current active profile was first preserved with
# Preserve-AccountState.ps1. The current profile is moved to a new
# Replaced-<time> folder, never deleted. The session is not touched.
& {
    $ErrorActionPreference = 'Stop'
    try {
        if (Get-Process ZagLoader -ErrorAction SilentlyContinue) { throw 'Quit Zag Loader first.' }
        function Get-RecordName([string] $prefix, [string] $scope, [string] $id) {
            $bytes = [Text.Encoding]::UTF8.GetBytes('[' + $scope + ',"' + $id.ToLowerInvariant() + '"]')
            $prefix + '-' + (-join ([Security.Cryptography.SHA256]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })) + '.dpapi'
        }
        if ((Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' 'Test.User@Example.com') -ne
            'item-d3a4747218ce47dbe36ffa634dada9281546dd1932a6f7890479387db54bc035.dpapi') { throw 'Self-check failed.' }
        $root = Join-Path $env:LOCALAPPDATA 'Zag Loader'
        $credentials = Join-Path $root 'Credentials'
        $available = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'ADI-backup-*' | Sort-Object Name)
        if ($available.Count -eq 0) { throw 'No ADI-backup folders exist.' }
        Write-Host 'ADI backup folders:'; $available | ForEach-Object { Write-Host ('  ' + $_.Name) }
        $choice = (Read-Host 'Type the exact backup folder name to restore from').Trim()
        if ($choice -notmatch '^ADI-backup-\d{8}-\d{6}$' -or -not (Test-Path -LiteralPath (Join-Path $root $choice) -PathType Container)) {
            throw 'That backup folder does not exist.'
        }
        $appleId = (Read-Host 'Apple ID exactly as entered in Zag Loader').Trim()
        if ($appleId -notmatch '^[!-~]+@[!-~]+$' -or $appleId -match '["\\]') { throw 'Unexpected Apple ID format.' }
        $name = Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' $appleId
        $backup = Join-Path (Join-Path $root $choice) $name
        if (-not (Test-Path -LiteralPath $backup -PathType Leaf)) { throw "$choice has no ADI profile for this Apple ID." }
        $backupHash = (Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash
        $active = Join-Path $credentials $name
        if (Test-Path -LiteralPath $active -PathType Leaf) {
            $activeHash = (Get-FileHash -LiteralPath $active -Algorithm SHA256).Hash
            if ($activeHash -eq $backupHash) { throw 'This backup is already the active profile.' }
            $preserved = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'Preserved-*' | Where-Object {
                $copy = Join-Path $_.FullName $name
                (Test-Path -LiteralPath $copy -PathType Leaf) -and (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -eq $activeHash })
            if ($preserved.Count -eq 0) { throw 'The current active profile has not been preserved. Run Preserve-AccountState.ps1 first.' }
            Write-Host "Current profile is preserved in $($preserved[0].Name)."
        }
        if ((Read-Host "Type RESTORE to make the profile from $choice active").Trim() -cne 'RESTORE') { throw 'Not confirmed.' }
        if (Test-Path -LiteralPath $active -PathType Leaf) {
            $aside = Join-Path $root ('Replaced-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
            if (Test-Path -LiteralPath $aside) { throw 'The Replaced folder already exists; wait a second and run again.' }
            New-Item -ItemType Directory -Path $aside | Out-Null
            Move-Item -LiteralPath $active -Destination (Join-Path $aside $name)
            if ((Get-FileHash -LiteralPath (Join-Path $aside $name) -Algorithm SHA256).Hash -ne $activeHash) {
                throw "Verification of the moved profile failed; it is in $(Split-Path $aside -Leaf)."
            }
            Write-Host "Previous active profile moved to $(Split-Path $aside -Leaf)."
        }
        Copy-Item -LiteralPath $backup -Destination $active
        if ((Get-FileHash -LiteralPath $active -Algorithm SHA256).Hash -ne $backupHash) { throw 'Restore verification failed.' }
        Write-Host "RESTORED: ADI profile from $choice is now active. The session was not changed." -ForegroundColor Green
    } catch {
        Write-Host ('STOPPED: ' + $_.Exception.Message) -ForegroundColor Red
    }
}
