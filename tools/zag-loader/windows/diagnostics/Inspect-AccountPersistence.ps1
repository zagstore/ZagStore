# Zag Loader (Windows): READ-ONLY account persistence diagnostic.
# Creates, changes, moves and deletes nothing. Never decrypts records and never
# prints an Apple ID, a token or record contents: only yes/no, counts, sizes,
# timestamps and SHA-256 comparisons. The Apple ID you type is used only in
# memory to compute record names and to answer "is it in the list?".
& {
    $ErrorActionPreference = 'Stop'
    try {
        if (Get-Process ZagLoader -ErrorAction SilentlyContinue) { throw 'Quit Zag Loader first, so the files are not changing while they are inspected.' }
        function Get-RecordName([string] $prefix, [string] $scope, [string] $id) {
            $bytes = [Text.Encoding]::UTF8.GetBytes('[' + $scope + ',"' + $id.ToLowerInvariant() + '"]')
            $prefix + '-' + (-join ([Security.Cryptography.SHA256]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })) + '.dpapi'
        }
        if ((Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' 'Test.User@Example.com') -ne
            'item-d3a4747218ce47dbe36ffa634dada9281546dd1932a6f7890479387db54bc035.dpapi') { throw 'Self-check failed.' }
        function Stamp($path) { if (Test-Path -LiteralPath $path) { (Get-Item -LiteralPath $path -Force).LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss') } else { 'absent' } }
        function Hash($path) { if (Test-Path -LiteralPath $path -PathType Leaf) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } else { $null } }
        $appleId = (Read-Host 'Apple ID exactly as entered in Zag Loader (not printed)').Trim()
        if ($appleId -notmatch '^[!-~]+@[!-~]+$' -or $appleId -match '["\\]') { throw 'Unexpected Apple ID format.' }
        $root = Join-Path $env:LOCALAPPDATA 'Zag Loader'
        $credentials = Join-Path $root 'Credentials'
        $prefs = Join-Path $root 'desktop.json'
        $exe = Join-Path $env:LOCALAPPDATA 'Programs\Zag Loader\ZagLoader.exe'
        $item = Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' $appleId
        $session = Get-RecordName 'session' '"native-xcode-auth-v1"' $appleId
        $index = Get-RecordName 'item' '"anisette-archive-index-v1","clean-room-windows-parity-v1"' $appleId
        $out = New-Object System.Collections.Generic.List[string]
        function Say([string] $line) { $out.Add($line); Write-Host $line }

        Say '== A. Paths (identical constants in R2 and R3: %LOCALAPPDATA%\Zag Loader) =='
        Say ("Data folder exists: {0}" -f (Test-Path -LiteralPath $root))
        Say ("Credentials folder exists: {0}" -f (Test-Path -LiteralPath $credentials))
        Say ("Rehearsal folder 'Zag Loader Update Rehearsal' exists: {0}" -f (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Zag Loader Update Rehearsal')))
        Say ("Roaming %APPDATA%\Zag Loader exists: {0}" -f (Test-Path -LiteralPath (Join-Path $env:APPDATA 'Zag Loader')))
        if (Test-Path -LiteralPath $exe) {
            $v = (Get-Item -LiteralPath $exe).VersionInfo
            Say ("Installed ZagLoader.exe: version {0}, written {1}, sha256 {2}" -f $v.ProductVersion, (Stamp $exe), (Hash $exe))
        } else { Say 'Installed ZagLoader.exe: absent at %LOCALAPPDATA%\Programs\Zag Loader' }
        Say ("Uninstaller data written: {0}" -f (Stamp (Join-Path $env:LOCALAPPDATA 'Programs\Zag Loader\unins000.dat')))

        Say ''
        Say '== B. Account list (desktop.json: the ONLY source of the sidebar) =='
        if (-not (Test-Path -LiteralPath $prefs -PathType Leaf)) {
            Say 'desktop.json: ABSENT'
        } else {
            $info = Get-Item -LiteralPath $prefs -Force
            Say ("desktop.json: {0} bytes, created {1}, last written {2}, attributes {3}" -f $info.Length,
                 $info.CreationTime.ToString('yyyy-MM-dd HH:mm:ss'), $info.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'), $info.Attributes)
            Say ("Over the 64 KB load limit (would load as empty): {0}" -f ($info.Length -gt 65536))
            $bytes = [IO.File]::ReadAllBytes($prefs)
            Say ("Starts with a UTF-8 BOM: {0}" -f ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF))
            try { $json = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json } catch { $json = $null; Say ('desktop.json parses as JSON: NO (' + $_.Exception.GetType().Name + ') - the app would silently load empty preferences') }
            if ($null -ne $json) {
                Say 'desktop.json parses as JSON: yes'
                Say ('Top-level fields: ' + (($json.PSObject.Properties | ForEach-Object { $_.Name }) -join ', '))
                $list = @($json.Accounts | Where-Object { $_ -ne $null })
                Say ("Accounts entries: {0}" -f $list.Count)
                $valid = @($list | Where-Object { $_ -is [string] -and $_.Length -gt 2 -and $_.Length -le 320 -and $_.IndexOf('@') -gt 0 -and
                                                  $_.IndexOf('@') -eq $_.LastIndexOf('@') -and -not $_.EndsWith('@') -and $_ -match '^[!-~]+$' })
                Say ("Entries the app accepts as valid: {0}" -f $valid.Count)
                Say ("This Apple ID is in Accounts: {0}" -f ($list -contains $appleId))
                Say ("Active is set: {0}; Active is this Apple ID: {1}" -f (-not [string]::IsNullOrEmpty($json.Active)), ($json.Active -eq $appleId))
                Say ("Language={0} Theme={1} Channel={2} (defaults are en / System / beta)" -f $json.Language, $json.Theme, $json.Channel)
                Say ("UpdatedFrom set: {0}; SkippedUpdate set: {1}; AnalyticsConsent set: {2}" -f (-not [string]::IsNullOrEmpty($json.UpdatedFrom)),
                     (-not [string]::IsNullOrEmpty($json.SkippedUpdate)), (-not [string]::IsNullOrEmpty($json.AnalyticsConsent)))
                $n = 0
                foreach ($entry in $valid) {
                    $n++
                    Say ("  Account #{0}: this Apple ID={1}, saved session file present={2}, ADI profile present={3}" -f $n, ($entry -eq $appleId),
                         (Test-Path -LiteralPath (Join-Path $credentials (Get-RecordName 'session' '"native-xcode-auth-v1"' $entry))),
                         (Test-Path -LiteralPath (Join-Path $credentials (Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' $entry))))
                }
            }
        }
        $temps = @(Get-ChildItem -LiteralPath $root -File -Filter '*.tmp' -ErrorAction SilentlyContinue)
        Say ("Leftover preference temp files (*.tmp, from interrupted saves): {0}{1}" -f $temps.Count,
             $(if ($temps.Count) { ' - newest ' + ($temps | Sort-Object LastWriteTime | Select-Object -Last 1).LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss') } else { '' }))

        Say ''
        Say '== C. Encrypted records for this Apple ID (contents never read) =='
        $activeItem = Join-Path $credentials $item
        $activeSession = Join-Path $credentials $session
        Say ("Active ADI profile: present={0}, written {1}" -f (Test-Path -LiteralPath $activeItem), (Stamp $activeItem))
        Say ("Active session:     present={0}, written {1}" -f (Test-Path -LiteralPath $activeSession), (Stamp $activeSession))
        Say ("R3 recovery archive index present (recovery has run): {0}" -f (Test-Path -LiteralPath (Join-Path $credentials $index)))
        $folders = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'Preserved-*' -ErrorAction SilentlyContinue | Sort-Object Name)
        if ($folders.Count -eq 0) { Say 'Preserved folders: none' }
        foreach ($folder in $folders) {
            $manifest = @{}
            $mpath = Join-Path $folder.FullName 'manifest.sha256'
            if (Test-Path -LiteralPath $mpath) {
                foreach ($line in @(Get-Content -LiteralPath $mpath)) { if ($line -match '^([0-9A-F]{64})  (\S+)$') { $manifest[$Matches[2]] = $Matches[1] } }
            }
            foreach ($pair in @(@('ADI profile', $item, $activeItem), @('session', $session, $activeSession))) {
                $copy = Join-Path $folder.FullName $pair[1]
                if (-not (Test-Path -LiteralPath $copy)) { Say ("{0}: {1} copy not in this folder" -f $folder.Name, $pair[0]); continue }
                $copyHash = Hash $copy
                $activeHash = Hash $pair[2]
                Say ("{0}: {1} copy matches its manifest={2}; active record identical to the copy={3}" -f $folder.Name, $pair[0],
                     ($manifest[$pair[1]] -eq $copyHash), $(if ($null -eq $activeHash) { 'no active record' } else { $activeHash -eq $copyHash }))
            }
        }
        $backups = @(Get-ChildItem -LiteralPath $root -Directory -Filter 'ADI-backup-*' -ErrorAction SilentlyContinue)
        Say ("ADI-backup folders holding this Apple ID's original profile: {0}" -f @($backups | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName $item) }).Count)
        $all = @(Get-ChildItem -LiteralPath $credentials -File -ErrorAction SilentlyContinue)
        Say ("Credentials folder totals: {0} item records, {1} session records" -f @($all | Where-Object Name -like 'item-*').Count, @($all | Where-Object Name -like 'session-*').Count)

        Say ''
        Say '== D. Timeline (local time) =='
        $events = @(
            @('Preservation folder(s) created', $(if ($folders.Count) { ($folders | ForEach-Object { $_.CreationTime.ToString('yyyy-MM-dd HH:mm:ss') }) -join ', ' } else { 'none' })),
            @('ZagLoader.exe written (installer)', (Stamp $exe)),
            @('desktop.json last written', (Stamp $prefs)),
            @('Active session last written', (Stamp $activeSession)),
            @('Active ADI profile last written', (Stamp $activeItem)),
            @('Updates\update.log last written', (Stamp (Join-Path $root 'Updates\update.log'))),
            @('Updates\install.log last written', (Stamp (Join-Path $root 'Updates\install.log'))))
        foreach ($e in $events) { Say ("{0,-36} {1}" -f $e[0], $e[1]) }

        Write-Host ''
        Write-Host 'DONE. Nothing was changed. The report above contains no Apple ID, token or record contents; paste it back as is.' -ForegroundColor Green
    } catch {
        Write-Host ('STOPPED: ' + $_.Exception.Message + ' Nothing was changed.') -ForegroundColor Red
    }
}
