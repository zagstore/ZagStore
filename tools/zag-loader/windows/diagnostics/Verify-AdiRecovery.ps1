# Zag Loader (Windows), controlled testing only. READ-ONLY. Compares every
# encrypted credential record with a Snapshot-<time> folder YOU name, and
# reports what changed for one Apple ID and whether anything else changed.
# Prints only yes/no and counts: no Apple ID, record name, token or contents.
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
        $available = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'Snapshot-*' | Sort-Object Name)
        if ($available.Count -eq 0) { throw 'No Snapshot folders exist.' }
        Write-Host 'Snapshot folders:'; $available | ForEach-Object { Write-Host ('  ' + $_.Name) }
        $choice = (Read-Host 'Type the exact Snapshot folder name to compare with').Trim()
        $list = Join-Path (Join-Path $root $choice) 'credentials.sha256'
        if ($choice -notmatch '^Snapshot-\d{8}-\d{6}$' -or -not (Test-Path -LiteralPath $list -PathType Leaf)) { throw 'That Snapshot folder does not exist.' }
        $appleId = (Read-Host 'Apple ID exactly as entered in Zag Loader (not printed)').Trim()
        if ($appleId -notmatch '^[!-~]+@[!-~]+$' -or $appleId -match '["\\]') { throw 'Unexpected Apple ID format.' }
        $item = Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' $appleId
        $session = Get-RecordName 'session' '"native-xcode-auth-v1"' $appleId
        $index = Get-RecordName 'item' '"anisette-archive-index-v1","clean-room-windows-parity-v1"' $appleId
        $own = @($item, $session, $index)
        $before = @{}
        foreach ($line in @(Get-Content -LiteralPath $list)) {
            if ($line -notmatch '^([0-9A-F]{64})  ((item|session)-[0-9a-f]{64}\.dpapi)$') { throw 'Invalid snapshot list.' }
            $before[$Matches[2]] = $Matches[1]
        }
        $now = @{}
        foreach ($file in @(Get-ChildItem -LiteralPath $credentials -File | Where-Object { $_.Name -match '^(item|session)-[0-9a-f]{64}\.dpapi$' })) {
            $now[$file.Name] = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
        $otherChanged = @($before.Keys | Where-Object { $own -notcontains $_ } | Where-Object { -not $now.ContainsKey($_) -or $now[$_] -ne $before[$_] })
        $otherAdded = @($now.Keys | Where-Object { -not $before.ContainsKey($_) -and $own -notcontains $_ })
        Write-Host ''
        Write-Host '== Isolation =='
        Write-Host ("Records not belonging to this Apple ID that changed or disappeared: {0}   (expected 0)" -f $otherChanged.Count)
        Write-Host ("New records other than this Apple ID's profile, session and archive index: {0}   (expected 1 after recovery: the encrypted archive)" -f $otherAdded.Count)
        Write-Host ''
        Write-Host '== This Apple ID =='
        foreach ($pair in @(@('ADI profile', $item), @('Session', $session), @('Recovery archive index', $index))) {
            Write-Host ("{0}: present now={1}, present in snapshot={2}, changed since snapshot={3}" -f $pair[0], $now.ContainsKey($pair[1]),
                $before.ContainsKey($pair[1]), ($now[$pair[1]] -ne $before[$pair[1]]))
        }
        $active = $now[$item]
        $original = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'ADI-backup-*' | ForEach-Object { Join-Path $_.FullName $item } |
            Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })
        $working = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'Preserved-*' | ForEach-Object { Join-Path $_.FullName $item } |
            Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })
        Write-Host ("Active profile is the original problematic profile: {0}" -f ($null -ne $active -and $original -contains $active))
        Write-Host ("Active profile is a preserved working profile: {0}" -f ($null -ne $active -and $working -contains $active))
        Write-Host ("Original problematic profile still in its ADI-backup folder: {0}" -f ($original.Count -gt 0))
        Write-Host ''
        Write-Host 'DONE. Nothing was changed.' -ForegroundColor Green
    } catch {
        Write-Host ('STOPPED: ' + $_.Exception.Message + ' Nothing was changed.') -ForegroundColor Red
    }
}
