$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
function Digest($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
$release = Get-Content -LiteralPath (Join-Path $root 'ReleaseInputs.json') -Raw | ConvertFrom-Json
$zip = Join-Path $HOME ('Downloads\' + $release.transfer)
if (!(Test-Path -LiteralPath $zip -PathType Leaf) -or (Digest $zip) -ne $release.transferSHA256) { throw 'Exact approved Windows transfer missing or checksum mismatch' }
$iss = Join-Path $root 'ZagLoader.iss'
if ((Digest $iss) -ne $release.issSHA256) { throw 'Installer definition mismatch' }
if (Get-Process -Name ZagLoader -ErrorAction SilentlyContinue) { throw 'Close Zag Loader normally before preparing the release.' }
$compiler = @(
    "${env:ProgramFiles(x86)}\Inno Setup 7\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 7\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 7\ISCC.exe",
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "$env:ProgramFiles\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
) | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if (!$compiler) { throw 'Inno Setup compiler not found.' }
$work = Join-Path $HOME ('Downloads\ZagLoader-1.2.1-Release-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $work | Out-Null
$transferDir = Join-Path $work 'Transfer'
Expand-Archive -LiteralPath $zip -DestinationPath $transferDir
$bundle = Join-Path $transferDir 'ZagLoader-1.2.1-build6-Windows-Test'
$prepare = Join-Path $bundle 'Prepare-TestCandidate.ps1'
$script = [IO.File]::ReadAllText($prepare)
$launch = "Start-Process -FilePath (Join-Path `$candidate 'ZagLoader.exe') -WorkingDirectory `$candidate"
if (!$script.Contains($launch)) { throw 'Unexpected preparation script; refusing to package' }
# Assemble the proven candidate and run every original verification, but do not launch.
$script = $script.Replace($launch, "[IO.File]::WriteAllText((Join-Path `$bundle 'PreparedPath.txt'), `$candidate)")
$local = Join-Path $bundle 'Prepare-ReleaseCandidate.ps1'
[IO.File]::WriteAllText($local,$script)
& $local
$candidate = [IO.File]::ReadAllText((Join-Path $bundle 'PreparedPath.txt')).Trim()
if (!(Test-Path -LiteralPath $candidate -PathType Container)) { throw 'Prepared candidate missing' }
$payload = Join-Path $work 'Payload'
$out = Join-Path $work 'Packages'
New-Item -ItemType Directory -Path $payload,$out | Out-Null
$overlay = @{}
$manifest = Get-Content -LiteralPath (Join-Path $bundle 'SHA256.json') -Raw | ConvertFrom-Json
foreach ($entry in $manifest) {
    $rel = $entry.path
    if ($rel.StartsWith('App/')) { $target = $rel.Substring(4) }
    elseif ($rel.StartsWith('Engine/')) { $target = 'tools/zag-loader/' + $rel.Substring(7) }
    elseif ($rel.StartsWith('Assets/')) { $target = 'tools/zag-loader/' + $rel.Substring(7) }
    elseif ($rel.StartsWith('Root/')) { $target = $rel.Substring(5) }
    else { throw 'Unexpected transfer area' }
    # Include only files actually copied and verified by preparation. Some engine
    # source files in the transfer are intentionally not installed runtime files.
    $p = Join-Path $candidate $target
    if ((Test-Path -LiteralPath $p -PathType Leaf) -and (Digest $p) -eq $entry.sha256) { $overlay[$target] = $entry.sha256 }
    elseif (!$rel.StartsWith('Engine/')) { throw "Missing verified overlay: $target" }
}
$approved = @{}
foreach ($entry in $release.baseFiles) {
    $rel = $entry.path
    if ($overlay.ContainsKey($rel)) { continue }
    if ($rel -in @('helpers/zag-usb.exe','helpers/zag-tvos.exe')) { continue }
    $p = Join-Path $candidate $rel
    if (!(Test-Path -LiteralPath $p -PathType Leaf) -or (Digest $p) -ne $entry.sha256) { throw "Base runtime differs from the approved distribution: $rel" }
    $approved[$rel] = $entry.sha256
}
foreach ($rel in $overlay.Keys) { $approved[$rel] = $overlay[$rel] }
# The preceding preparation script has verified both helper hashes against the
# tested Cargo release outputs and checked their native source and capabilities.
foreach ($rel in @('helpers/zag-usb.exe','helpers/zag-tvos.exe')) { $approved[$rel] = Digest (Join-Path $candidate $rel) }
foreach ($rel in ($approved.Keys | Sort-Object)) {
    $src = Join-Path $candidate $rel; $dst = Join-Path $payload $rel
    New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
    Copy-Item -LiteralPath $src -Destination $dst
    if ((Digest $dst) -ne $approved[$rel]) { throw "Payload checksum mismatch: $rel" }
}
foreach ($rel in @('ZagLoader.exe','ZagLoader.dll','python/python.exe','helpers/zag-usb.exe','helpers/zag-tvos.exe','tools/zag-loader/windows_translation_client.py','tools/zag-loader/translation-feed.py','tools/zag-loader/validate-language-catalogs.py','tools/zag-loader/direct_wifi_discovery.py')) {
    if (!(Test-Path -LiteralPath (Join-Path $payload $rel) -PathType Leaf)) { throw "Incomplete release payload: $rel" }
}
$dll = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes((Join-Path $payload 'ZagLoader.dll')))
foreach ($marker in $release.markers) { if (!$dll.Contains($marker)) { throw "Missing approved revision: $marker" } }
$exe = Join-Path $payload 'ZagLoader.exe'
if ((Get-Item -LiteralPath $exe).VersionInfo.FileVersion -ne '1.2.1.6') { throw 'Wrong executable version' }
& (Join-Path $payload 'python\python.exe') -I -B (Join-Path $payload 'tools\zag-loader\windows_translation_client.py') --self-test
if ($LASTEXITCODE -ne 0) { throw 'Translation self-test failed in the release payload' }
Write-Host 'PASS: release payload restricted to verified distribution files and tested helpers' -ForegroundColor Green
Add-Type -AssemblyName System.IO.Compression.FileSystem
$portable = Join-Path $out 'ZagLoader-1.2.1-build.6-windows-x64.zip'
# Write entries explicitly: Windows PowerShell 5.1 CreateFromDirectory stores '\' separators (APPNOTE 4.4.17 requires '/').
$payloadRoot = (Resolve-Path -LiteralPath $payload).ProviderPath.TrimEnd('\') + '\'
$writer = [IO.Compression.ZipFile]::Open($portable, [IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($file in Get-ChildItem -LiteralPath $payload -Recurse -File | Sort-Object FullName) {
        $name = $file.FullName.Substring($payloadRoot.Length).Replace('\','/')
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($writer, $file.FullName, $name, [IO.Compression.CompressionLevel]::Optimal)
    }
} finally { $writer.Dispose() }
$archive = [IO.Compression.ZipFile]::OpenRead($portable)
try {
    $seen = @{}
    foreach ($entry in $archive.Entries) {
        if (!$entry.Name) { continue }
        if ($entry.FullName.Contains('\')) { throw "Non-standard ZIP path separator: $($entry.FullName)" }
        $rel = $entry.FullName
        if (!$approved.ContainsKey($rel) -or $seen.ContainsKey($rel)) { throw "Unexpected archive entry: $rel" }
        $stream = $entry.Open(); $hasher = [Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($hasher.ComputeHash($stream)).Replace('-','').ToLowerInvariant() }
        finally { $stream.Dispose(); $hasher.Dispose() }
        if ($hash -ne $approved[$rel]) { throw "ZIP content mismatch: $rel" }
        $seen[$rel] = $true
    }
    if ($seen.Count -ne $approved.Count) { throw 'ZIP inventory incomplete' }
} finally { $archive.Dispose() }
& $compiler "/DPayload=$payload" "/DOutput=$out" $iss
if ($LASTEXITCODE -ne 0) { throw 'Inno Setup failed' }
$installer = Join-Path $out 'ZagLoader-1.2.1-build.6-windows-x64-unsigned.exe'
if (!(Test-Path -LiteralPath $installer -PathType Leaf)) { throw 'Installer missing' }
[IO.File]::WriteAllText((Join-Path $out 'SHA256SUMS.txt'), ((@($portable,$installer) | ForEach-Object { "$(Digest $_)  $(Split-Path -Leaf $_)" }) -join "`n") + "`n", [Text.Encoding]::ASCII)  # LF so shasum -c works on macOS/Linux
Write-Host 'PASS: portable ZIP and installer compiled from the same verified payload' -ForegroundColor Green
Get-Content -LiteralPath (Join-Path $out 'SHA256SUMS.txt')
Write-Host "Release candidates (installer not Authenticode-signed): $out"
Write-Host 'No installation or publication performed. Test installer before release.'
explorer.exe $out
