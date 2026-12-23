# Zag Loader (Windows), controlled testing only. COPIES one Apple ID's ADI
# profile and saved session to a new Preserved-<time> folder and verifies the
# copies. Nothing is moved, changed or deleted. File contents are never read.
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
        $appleId = (Read-Host 'Apple ID exactly as entered in Zag Loader').Trim()
        if ($appleId -notmatch '^[!-~]+@[!-~]+$' -or $appleId -match '["\\]') { throw 'Unexpected Apple ID format.' }
        $root = Join-Path $env:LOCALAPPDATA 'Zag Loader'
        $credentials = Join-Path $root 'Credentials'
        $names = @((Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' $appleId),
                   (Get-RecordName 'session' '"native-xcode-auth-v1"' $appleId))
        foreach ($name in $names) {
            if (-not (Test-Path -LiteralPath (Join-Path $credentials $name) -PathType Leaf)) {
                throw "This Apple ID has no saved $(if ($name -like 'item-*') {'ADI profile'} else {'session'}) on this PC."
            }
        }
        $folder = Join-Path $root ('Preserved-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
        if (Test-Path -LiteralPath $folder) { throw 'The preservation folder already exists; wait a second and run again.' }
        New-Item -ItemType Directory -Path $folder | Out-Null
        $manifest = @()
        foreach ($name in $names) {
            $source = Join-Path $credentials $name
            $copy = Join-Path $folder $name
            Copy-Item -LiteralPath $source -Destination $copy
            $hash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
            if ((Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -ne $hash) { throw "Copy verification failed for $name." }
            $manifest += "$hash  $name"
        }
        Set-Content -LiteralPath (Join-Path $folder 'manifest.sha256') -Value $manifest -Encoding ASCII
        Write-Host "PRESERVED (copies verified; originals untouched): $(Split-Path $folder -Leaf)" -ForegroundColor Green
    } catch {
        Write-Host ('STOPPED: ' + $_.Exception.Message + ' Originals were not changed.') -ForegroundColor Red
    }
}
