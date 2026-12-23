# Zag Loader (Windows), controlled testing only. Puts back one Apple ID's ADI
# profile AND session from a Preserved-<time> folder YOU name. Both copies are
# checked against the folder's manifest first. Whatever is active now is moved
# to a new Replaced-<time> folder, never deleted.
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
        $available = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'Preserved-*' | Sort-Object Name)
        if ($available.Count -eq 0) { throw 'No Preserved folders exist.' }
        Write-Host 'Preserved folders:'; $available | ForEach-Object { Write-Host ('  ' + $_.Name) }
        $choice = (Read-Host 'Type the exact Preserved folder name to restore from').Trim()
        $folder = Join-Path $root $choice
        if ($choice -notmatch '^Preserved-\d{8}-\d{6}$' -or -not (Test-Path -LiteralPath $folder -PathType Container)) {
            throw 'That Preserved folder does not exist.'
        }
        $appleId = (Read-Host 'Apple ID exactly as entered in Zag Loader').Trim()
        if ($appleId -notmatch '^[!-~]+@[!-~]+$' -or $appleId -match '["\\]') { throw 'Unexpected Apple ID format.' }
        $names = @((Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' $appleId),
                   (Get-RecordName 'session' '"native-xcode-auth-v1"' $appleId))
        $manifestPath = Join-Path $folder 'manifest.sha256'
        if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw "$choice has no manifest." }
        $manifest = @{}
        foreach ($line in @(Get-Content -LiteralPath $manifestPath)) {
            if ($line -notmatch '^([0-9A-F]{64})  ((item|session)-[0-9a-f]{64}\.dpapi)$') { throw 'Invalid manifest.' }
            $manifest[$Matches[2]] = $Matches[1]
        }
        foreach ($name in $names) {
            $copy = Join-Path $folder $name
            if (-not $manifest.ContainsKey($name) -or -not (Test-Path -LiteralPath $copy -PathType Leaf)) { throw "$choice does not hold this Apple ID's profile and session." }
            if ((Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -ne $manifest[$name]) { throw "The preserved copy $name does not match its manifest." }
        }
        if ((Read-Host "Type RESTORE to put back the ADI profile and session from $choice").Trim() -cne 'RESTORE') { throw 'Not confirmed.' }
        $aside = Join-Path $root ('Replaced-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        if (Test-Path -LiteralPath $aside) { throw 'The Replaced folder already exists; wait a second and run again.' }
        New-Item -ItemType Directory -Path $aside | Out-Null
        foreach ($name in $names) {
            $active = Join-Path $credentials $name
            if (Test-Path -LiteralPath $active -PathType Leaf) {
                $before = (Get-FileHash -LiteralPath $active -Algorithm SHA256).Hash
                Move-Item -LiteralPath $active -Destination (Join-Path $aside $name)
                if ((Get-FileHash -LiteralPath (Join-Path $aside $name) -Algorithm SHA256).Hash -ne $before) {
                    throw "Verification of the moved $name failed; it is in $(Split-Path $aside -Leaf)."
                }
            }
            Copy-Item -LiteralPath (Join-Path $folder $name) -Destination $active
            if ((Get-FileHash -LiteralPath $active -Algorithm SHA256).Hash -ne $manifest[$name]) { throw "Restore verification failed for $name." }
        }
        Write-Host "RESTORED: ADI profile and session from $choice. Previous active files are in $(Split-Path $aside -Leaf)." -ForegroundColor Green
    } catch {
        Write-Host ('STOPPED: ' + $_.Exception.Message) -ForegroundColor Red
    }
}
