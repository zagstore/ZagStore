# Zag Loader (Windows), controlled testing only: COPY one Apple ID's current
# ADI profile and saved session to a new folder and verify the copies.
# Nothing is moved, changed or deleted. Restore later with
# Restore-PreservedState.ps1. The files stay DPAPI-encrypted for this Windows
# user; their contents are never read.
$ErrorActionPreference = 'Stop'
if (Get-Process ZagLoader -ErrorAction SilentlyContinue) { throw 'Quit Zag Loader first. Nothing changed.' }
function Get-RecordName([string] $prefix, [string] $scope, [string] $appleId) {
    # Same as the engine: sha256 of [<scope parts>, <lowercased Apple ID>]
    $digest = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes('[' + $scope + ',"' + $appleId.ToLowerInvariant() + '"]'))
    $prefix + '-' + (-join ($digest | ForEach-Object { $_.ToString('x2') })) + '.dpapi'
}
if ((Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' 'Test.User@Example.com') -ne 'item-d3a4747218ce47dbe36ffa634dada9281546dd1932a6f7890479387db54bc035.dpapi') {
    throw 'Self-check failed. Nothing changed.'
}
$appleId = (Read-Host 'Apple ID exactly as entered in Zag Loader').Trim()
if ($appleId -notmatch '^[!-~]+@[!-~]+$' -or $appleId -match '["\\]') { throw 'Unexpected Apple ID format. Nothing changed.' }
$credentials = Join-Path $env:LOCALAPPDATA 'Zag Loader\Credentials'
$names = @((Get-RecordName 'item' '"anisette","clean-room-windows-parity-v1"' $appleId),
           (Get-RecordName 'session' '"native-xcode-auth-v1"' $appleId))
foreach ($name in $names) {
    if (-not (Test-Path -LiteralPath (Join-Path $credentials $name) -PathType Leaf)) { throw "Missing $name (ADI profile or session). Nothing changed." }
}
$folder = Join-Path $env:LOCALAPPDATA ('Zag Loader\Preserved-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Path $folder | Out-Null
foreach ($name in $names) {
    Copy-Item -LiteralPath (Join-Path $credentials $name) -Destination (Join-Path $folder $name)
    if ((Get-FileHash -LiteralPath (Join-Path $credentials $name)).Hash -ne (Get-FileHash -LiteralPath (Join-Path $folder $name)).Hash) {
        throw "Copy verification failed for $name. Originals untouched."
    }
}
Write-Host "Preserved (copies verified, originals untouched): $folder"
