param([Parameter(Mandatory = $true)][string] $OutputDirectory)

$ErrorActionPreference = 'Stop'
$version = '3.5.9'
$work = Join-Path $env:RUNNER_TEMP 'zag-openssl'
$null = New-Item -ItemType Directory -Path $work, $OutputDirectory -Force
$archive = Join-Path $work 'source.tar.gz'
Invoke-WebRequest "https://github.com/openssl/openssl/releases/download/openssl-$version/openssl-$version.tar.gz" -OutFile $archive
if ((Get-FileHash -Algorithm SHA256 $archive).Hash -ne '603f5602e2eef00d77fbd429d34dcd5822bb301757a1bc9cdb24c670f1eb859a') {
    throw 'OpenSSL source checksum mismatch'
}
& tar -xf $archive -C $work
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$vswhere = Join-Path "${env:ProgramFiles(x86)}" 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -version '[17.0,18.0)' -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'Visual Studio 2022 C++ tools are required' }
$vcvars = Join-Path $vs 'VC/Auxiliary/Build/vcvars64.bat'
$source = Join-Path $work "openssl-$version"
$build = Join-Path $work 'build.cmd'
@"
@echo off
call "$vcvars" || exit /b 1
cd /d "$source" || exit /b 1
perl Configure VC-WIN64A no-shared no-asm no-tests no-module || exit /b 1
nmake || exit /b 1
"@ | Set-Content -LiteralPath $build -Encoding ascii
& $build
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Copy-Item (Join-Path $source 'apps/openssl.exe') $OutputDirectory
Copy-Item (Join-Path $source 'LICENSE.txt') (Join-Path $OutputDirectory 'OpenSSL-LICENSE.txt')
$binary = Join-Path $OutputDirectory 'openssl.exe'
if ((& $binary version) -notlike "OpenSSL $version*") { throw 'Unexpected OpenSSL build' }
