param(
    [Parameter(Mandatory = $true)][string] $OutputDirectory,
    [string] $RustToolchain = '1.98.1',
    [string] $OpenSSL
)

$ErrorActionPreference = 'Stop'
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$project = (Resolve-Path (Join-Path $PSScriptRoot '../native-tvos')).Path
$target = 'x86_64-pc-windows-msvc'
$manifest = Join-Path $project 'Cargo.toml'
if (-not $OpenSSL) {
    $OpenSSL = (Get-Command openssl.exe -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1).Source
    if (-not $OpenSSL) { $OpenSSL = Join-Path $env:ProgramFiles 'Git/mingw64/bin/openssl.exe' }
}
$env:ZAG_TEST_OPENSSL_EXE = (Resolve-Path -LiteralPath $OpenSSL).Path


# This opt-in development candidate uses precisely the same authenticated
# target, verified IPA, confirmation and install readback path as macOS.
cargo "+$RustToolchain" test --locked --manifest-path $manifest --target $target --features native-install-dev
if ($LASTEXITCODE -ne 0) { throw 'Apple TV validation failed' }
cargo "+$RustToolchain" build --locked --manifest-path $manifest --target $target --features native-install-dev --release
if ($LASTEXITCODE -ne 0) { throw 'Apple TV helper build failed' }

$targetRoot = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $project 'target' }
$helper = Join-Path $targetRoot "$target/release/zag-tvos.exe"
$capabilities = & $helper capabilities | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or -not $capabilities.ok -or -not $capabilities.windows_dpapi
    -or -not $capabilities.native_install_dev) {
    throw 'Unexpected Apple TV helper capabilities'
}
$image = [IO.File]::ReadAllBytes((Resolve-Path $helper).Path)
$header = [BitConverter]::ToInt32($image, 0x3c)
if ([BitConverter]::ToUInt32($image, $header) -ne 0x4550 -or [BitConverter]::ToUInt16($image, $header + 4) -ne 0x8664) {
    throw 'Expected an x64 Apple TV helper executable'
}
[IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null
Copy-Item -LiteralPath $helper -Destination $OutputDirectory
Get-FileHash -Algorithm SHA256 (Join-Path $OutputDirectory 'zag-tvos.exe')
