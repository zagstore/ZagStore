param(
    [Parameter(Mandatory = $true)][string] $Components,
    [Parameter(Mandatory = $true)][string] $Output,
    # Package without the installed GUI smoke test (it needs an interactive
    # desktop session; run it separately). Every other check still runs.
    [switch] $SkipGuiSmoke
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$loader = Join-Path $repo 'tools/zag-loader'
$payload = Join-Path $env:RUNNER_TEMP 'zag-loader-payload'
$python = Join-Path $payload 'python'
$helpers = Join-Path $payload 'helpers'
$engine = Join-Path $payload 'tools/zag-loader'
$notices = Join-Path $payload 'licenses'
$null = New-Item -ItemType Directory -Path $payload, $python, $helpers, $engine, $notices, $Output -Force

$iconPath = Join-Path $PSScriptRoot 'app/ZagLoader.ico'
$icon = [IO.File]::ReadAllBytes($iconPath)
if ($icon.Length -lt 6 -or [BitConverter]::ToUInt16($icon, 0) -ne 0 -or
    [BitConverter]::ToUInt16($icon, 2) -ne 1) { throw 'Invalid Zag Loader ICO header' }
$iconCount = [BitConverter]::ToUInt16($icon, 4)
$iconSizes = [Collections.Generic.HashSet[int]]::new()
for ($index = 0; $index -lt $iconCount; $index++) {
    $entry = 6 + 16 * $index
    $width = [int]$icon[$entry]
    $height = [int]$icon[$entry + 1]
    if ($width -eq 0) { $width = 256 }
    if ($height -eq 0) { $height = 256 }
    $length = [BitConverter]::ToUInt32($icon, $entry + 8)
    $offset = [BitConverter]::ToUInt32($icon, $entry + 12)
    if ($width -ne $height -or [BitConverter]::ToUInt16($icon, $entry + 6) -ne 32 -or
        $offset -lt (6 + 16 * $iconCount) -or $length -lt 40 -or $offset + $length -gt $icon.Length) {
        throw 'Invalid Zag Loader ICO frame'
    }
    $iconSizes.Add($width) | Out-Null
}
foreach ($size in @(16, 24, 32, 48, 64, 128, 256)) {
    if (-not $iconSizes.Contains($size)) { throw "Zag Loader ICO is missing its $size pixel frame" }
}
$png = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot 'app/ZagLoader.png'))
if ($png.Length -lt 24 -or [Convert]::ToHexString($png[0..7]) -ne '89504E470D0A1A0A' -or
    [BitConverter]::ToUInt32([byte[]]@($png[19], $png[18], $png[17], $png[16]), 0) -ne 256 -or
    [BitConverter]::ToUInt32([byte[]]@($png[23], $png[22], $png[21], $png[20]), 0) -ne 256) {
    throw 'Invalid embedded Zag Loader PNG artwork'
}

function Get-VerifiedFile([string] $Uri, [string] $File, [string] $Digest) {
    Invoke-WebRequest $Uri -OutFile $File
    if ((Get-FileHash -Algorithm SHA256 $File).Hash -ne $Digest) {
        throw "Checksum mismatch for $(Split-Path $File -Leaf)"
    }
}

$pythonZip = Join-Path $env:RUNNER_TEMP 'zag-python.zip'
Get-VerifiedFile 'https://www.python.org/ftp/python/3.14.10/python-3.14.10-embed-amd64.zip' $pythonZip '90905e64a840557d8c1bc4f5b74db3d7ee85e3ffb217611cac1c7813acea4159'
Expand-Archive $pythonZip -DestinationPath $python
@('python314.zip', '.', '../tools/zag-loader') |
    Set-Content -LiteralPath (Join-Path $python 'python314._pth') -Encoding ascii

$app = Join-Path $PSScriptRoot 'app/ZagLoader.csproj'
& dotnet publish $app --configuration Release --runtime win-x64 --self-contained true -p:VisualReview=false -p:PublishSingleFile=false --output $payload
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
if (!(Test-Path (Join-Path $payload 'ZagLoader.exe')) -or
    (Get-ChildItem $payload -Filter '*VisualReview*' -Recurse) -or
    (Test-Path (Join-Path $payload 'Reference')) -or (Test-Path (Join-Path $payload 'Captures'))) {
    throw 'Expected the normal application without any visual-review payload'
}
'GitHub, Discord and Reddit brand silhouettes from Simple Icons. https://simpleicons.org/' |
    Set-Content (Join-Path $notices 'SocialIcons.txt') -Encoding ascii
$dotnet = Split-Path (Get-Command dotnet.exe).Source -Parent
foreach ($file in @('LICENSE.txt', 'ThirdPartyNotices.txt')) {
    Copy-Item (Join-Path $dotnet $file) (Join-Path $notices "dotnet-$file")
}

& (Join-Path $python 'python.exe') -I -B (Join-Path $PSScriptRoot 'device_catalog.py') (Join-Path $payload 'DeviceModels.json')
if ($LASTEXITCODE -ne 0) { throw 'Device artwork catalogue failed' }
$engineFiles = @('zag_loader.py', 'desktop.py', 'handoff.py', 'releases.py', 'ui_protocol.py',
    'native_preflight.py', 'ipa_preview.py', 'renewal.py', 'usb_discovery.py', 'windows_account.py',
    'windows_anisette.py', 'windows_credentials.py', 'windows_files.py', 'windows_release.py', 'windows_update.py',
    'tvos_gui.py', 'tvos_signing.py', 'tvos_extensions.py', 'adi_recovery.py', 'auth_history.py')
foreach ($file in $engineFiles) { Copy-Item (Join-Path $loader $file) $engine }
$appleRoot = Join-Path $repo 'AppleAuthCore/zag-isideload/src/assets/apple_root.cer'
$rootDigest = 'b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024'
if ((Get-FileHash $appleRoot).Hash -ne $rootDigest) { throw 'Unexpected Apple trust anchor' }
foreach ($resource in @('icons', 'Localizations')) { Copy-Item (Join-Path $loader $resource) $engine -Recurse }
foreach ($relative in @('scripts/zag-personal-ota.py', 'AppleAuthCore/zag-isideload/src/assets/apple_root.cer')) {
    $destination = Join-Path $payload $relative
    $null = New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force
    Copy-Item (Join-Path $repo $relative) $destination
}
& (Join-Path $python 'python.exe') -I -B -c "import windows_anisette as w,ssl; c=w.apple_tls_context(); assert c.check_hostname and c.verify_mode==ssl.CERT_REQUIRED"
if ($LASTEXITCODE -ne 0) { throw 'Packaged ADI trust failed' }
foreach ($name in @('zag-usb.exe', 'zag-modern-pairing-create.exe', 'zag-tvos.exe', 'zag_desktop.exe', 'zag-desktop-signer.exe', 'zsign.exe', 'openssl.exe',
        'apple_auth_client.dll', 'apple_auth.dll')) {
    $item = @(Get-ChildItem $Components -Recurse -File -Filter $name)
    if ($item.Count -ne 1) { throw "Expected exactly one packaged component for $name" }
    Copy-Item $item[0].FullName $helpers
}
$fixture = @(Get-ChildItem $Components -Recurse -File -Filter 'zag-desktop-signer-fixture.exe')
if ($fixture.Count -ne 1) { throw 'Expected the offline Windows signer fixture' }
& (Join-Path $python 'python.exe') -I -B (Join-Path $PSScriptRoot 'test-strict-signer.py') `
    (Join-Path $helpers 'zag-desktop-signer.exe') $fixture[0].FullName (Join-Path $helpers 'openssl.exe')
if ($LASTEXITCODE -ne 0) { throw 'Packaged OpenSSL certificate and PKCS#12 interoperability failed' }

$licenseFiles = @{
    'ZagStore-LICENSE.txt' = 'LICENSE'
    'Zsign-LICENSE.txt' = 'Zsign/LICENSE'
    'Zsign-LICENSE-LC.txt' = 'Zsign/LICENSE_LC'
    'IDeviceKit-LICENSE.txt' = 'IDeviceKitten/LICENSE.txt'
    'isideload-LICENSE-MIT.txt' = 'AppleAuthCore/zag-isideload/LICENSE-isideload-MIT'
    'isideload-LICENSE-MPL.txt' = 'AppleAuthCore/zag-isideload/LICENSE-MPL-2.0'
    'isideload-LICENCE-INVENTORY.tsv' = 'AppleAuthCore/zag-isideload/LICENCE-INVENTORY.tsv'
}
foreach ($name in $licenseFiles.Keys) {
    Copy-Item (Join-Path $repo $licenseFiles[$name]) (Join-Path $notices $name)
}
Get-ChildItem $Components -Recurse -File -Filter 'OpenSSL-LICENSE.txt' |
    Copy-Item -Destination $notices
$adiNotices = Join-Path $Components 'clean-room-adi/share/apple_auth'
Copy-Item $adiNotices (Join-Path $notices 'apple-auth') -Recurse
# libplist notice as shipped in 1.2.2; Rust crate notices regenerated for 1.2.3 from the
# Cargo.lock files of this revision (third-party/rust-notices.py).
Copy-Item (Join-Path $PSScriptRoot 'release-1.2.2/licenses/libplist-LGPL-NOTICE.txt') $notices
foreach ($name in @('README.txt', 'InnoSetup-LICENSE.txt', 'Rust-crates-NOTICES.txt', 'Rust-crates.tsv')) {
    Copy-Item (Join-Path $PSScriptRoot "licenses/$name") $notices
}

# App-local C++ runtime for the clean-room helper and the Windows Desktop Runtime.
$vswhere = Join-Path "${env:ProgramFiles(x86)}" 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -version '[17.0,18.0)' -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'Missing redistributable Visual C++ runtime' }
$redistVersion = (Get-Content (Join-Path $vs 'VC/Auxiliary/Build/Microsoft.VCRedistVersion.default.txt')).Trim()
$crt = Join-Path $vs "VC/Redist/MSVC/$redistVersion/x64/Microsoft.VC143.CRT/*.dll"
Copy-Item $crt $helpers
Copy-Item $crt $payload

# Check that Python can import the packaged engine with neither PYTHONPATH nor a checkout.
Push-Location $env:RUNNER_TEMP
try {
    & (Join-Path $python 'python.exe') -I -B (Join-Path $engine 'zag_loader.py') --help
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    & (Join-Path $helpers 'openssl.exe') version
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally { Pop-Location }
$env:ZAG_TEST_OPENSSL = Join-Path $helpers 'openssl.exe'
Push-Location $loader
try {
    & (Join-Path $python 'python.exe') -I -B -c "import sys,unittest; sys.path.insert(0, r'$loader'); suite=unittest.defaultTestLoader.loadTestsFromNames(['test_windows_release','test_windows_update']); sys.exit(not unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful())"
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally { Pop-Location }

& (Join-Path $PSScriptRoot 'audit.ps1') -Payload $payload -Output (Join-Path $Output 'runtime-dependencies.txt')
$inno = Join-Path $env:RUNNER_TEMP 'inno'
$innoSetup = Join-Path $env:RUNNER_TEMP 'innosetup-6.7.3.exe'
Get-VerifiedFile 'https://github.com/jrsoftware/issrc/releases/download/is-6_7_3/innosetup-6.7.3.exe' $innoSetup '9c73c3bae7ed48d44112a0f48e66742c00090bdb5bef71d9d3c056c66e97b732'
$setup = Start-Process $innoSetup -ArgumentList "/DIR=`"$inno`"", '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
if ($setup.ExitCode -ne 0) { throw "Inno Setup installation failed (exit $($setup.ExitCode))" }
& (Join-Path $inno 'ISCC.exe') "/DPayload=$payload" "/DOutput=$Output" (Join-Path $PSScriptRoot 'ZagLoader.iss')
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$installer = Join-Path $Output 'ZagLoader-1.2.3-build.8-windows-x64-unsigned.exe'
if ((Get-AuthenticodeSignature $installer).Status -ne 'NotSigned') { throw 'Unexpected installer signature status' }
$testRoot = Join-Path $env:RUNNER_TEMP 'zag-installed-smoke'
$smoke = Start-Process $installer -ArgumentList "/DIR=`"$testRoot`"", '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
if ($smoke.ExitCode -ne 0) { throw "Installer smoke test failed (exit $($smoke.ExitCode))" }
$uninstaller = Join-Path $testRoot 'unins000.exe'
try {
    if ((Get-FileHash (Join-Path $testRoot 'AppleAuthCore/zag-isideload/src/assets/apple_root.cer')).Hash -ne $rootDigest) { throw 'Installed ADI root mismatch' }
    foreach ($file in (Get-ChildItem $payload -File -Recurse)) {
        $installed = Join-Path $testRoot ([IO.Path]::GetRelativePath($payload, $file.FullName))
        if ((Get-FileHash -LiteralPath $installed).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            throw "Installed payload mismatch $($file.Name)"
        }
    }
    $installedApp = Join-Path $testRoot 'ZagLoader.exe'
    if ((Get-FileHash $installedApp).Hash -ne (Get-FileHash (Join-Path $payload 'ZagLoader.exe')).Hash) {
        throw 'Installed application digest mismatch'
    }
    if (!$SkipGuiSmoke) {
        $smokeLog = Join-Path $env:RUNNER_TEMP 'zag-gui-smoke.log'
        $env:ZAG_SMOKE_SCREENSHOTS = Join-Path $env:RUNNER_TEMP 'zag-ui-captures'
        $savedPath = $env:Path
        $savedDotnet = $env:DOTNET_ROOT
        try {
            $env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
            $env:DOTNET_ROOT = Join-Path $testRoot 'missing-global-dotnet'
            $gui = Start-Process $installedApp -ArgumentList '--smoke-test' -PassThru -Wait -RedirectStandardError $smokeLog
        } finally {
            $env:Path = $savedPath
            $env:DOTNET_ROOT = $savedDotnet
        }
        if ($gui.ExitCode -ne 0) {
            Get-Content -LiteralPath $smokeLog | Write-Error
            throw "Installed GUI smoke test failed (exit $($gui.ExitCode))"
        }
    }
} finally {
    Remove-Item Env:ZAG_SMOKE_SCREENSHOTS -ErrorAction SilentlyContinue
    $uninstall = Start-Process $uninstaller -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru -Wait
    if ($uninstall.ExitCode -ne 0) { throw "Uninstall smoke test failed (exit $($uninstall.ExitCode))" }
}
if (!$SkipGuiSmoke -and @(Get-ChildItem (Join-Path $env:RUNNER_TEMP 'zag-ui-captures') -Filter '*.png').Count -ne 4) { throw 'Missing installed UI screenshots' }
$zip = Join-Path $Output 'ZagLoader-1.2.3-build.8-windows-x64.zip'
Compress-Archive -LiteralPath (Get-ChildItem $payload | ForEach-Object FullName) -DestinationPath $zip
# Compare every portable entry with the audited payload and installed files.
$archive = [IO.Compression.ZipFile]::OpenRead($zip)
try {
    $files = @(Get-ChildItem $payload -File -Recurse)
    $entries = @{}
    foreach ($entry in $archive.Entries) {
        if (!$entry.Name) { continue }
        $name = $entry.FullName.Replace('\','/')
        if ($entries.ContainsKey($name)) { throw "Duplicate portable file $name" }
        $entries[$name] = $entry
    }
    if ($entries.Count -ne $files.Count) { throw 'Portable file count differs from payload' }
    foreach ($file in $files) {
        $relative = [IO.Path]::GetRelativePath($payload, $file.FullName).Replace('\','/')
        $stream = $entries[$relative].Open()
        try {
            if ((Get-FileHash -InputStream $stream).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
                throw "Portable file mismatch $relative"
            }
        } finally { $stream.Dispose() }
    }
} finally { $archive.Dispose() }
Get-FileHash -Algorithm SHA256 $installer, $zip | ForEach-Object {
    "$($_.Hash.ToLowerInvariant())  $(Split-Path $_.Path -Leaf)"
} | Set-Content (Join-Path $Output 'SHA256SUMS.txt') -Encoding ascii
Get-Content (Join-Path $Output 'SHA256SUMS.txt')
