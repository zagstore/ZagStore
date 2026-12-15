# Rebuild helpers\apple_auth_client.dll for Zag Loader 1.2.1 (6), optionally
# against a modified libplist. Windows x64, Visual Studio 2022 (C++ workload),
# CMake 3.25 or later and Git. Run from this folder in PowerShell:
#
#   .\build-apple_auth_client.ps1                       # unmodified libplist 2.8.0
#   .\build-apple_auth_client.ps1 -LibplistSource C:\src\libplist-modified
#
# The result is out\bin\apple_auth_client.dll. Replace the file of the same
# name in the Zag Loader helpers folder (the portable folder, or
# %LOCALAPPDATA%\Programs\Zag Loader\helpers for an installed copy).
param([string]$LibplistSource)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$work = Join-Path $here 'work'
New-Item -ItemType Directory -Force $work | Out-Null

# vcpkg at the baseline pinned by apple-auth's vcpkg.json.
$vcpkg = Join-Path $work 'vcpkg'
if (-not (Test-Path $vcpkg)) {
    git clone --quiet https://github.com/microsoft/vcpkg $vcpkg
    git -C $vcpkg checkout --quiet 0c2a9ace1964b818b15f7ae50ba1c42404918a7b
    & (Join-Path $vcpkg 'bootstrap-vcpkg.bat') -disableMetrics
}

# apple-auth at the exact revision used for the release.
$appleAuth = Join-Path $work 'apple-auth-98c862f7bebc8283a9b87f1578e703f0765dc81d'
if (-not (Test-Path $appleAuth)) {
    tar -xzf (Join-Path $here 'upstream\apple-auth-98c862f7bebc8283a9b87f1578e703f0765dc81d.tar.gz') -C $work
}

# The libplist port from this folder (identical to vcpkg's at the baseline).
# With -LibplistSource, the port builds your source tree instead of the
# upstream 2.8.0 archive; vcpkg's CMakeLists.txt and patch are still applied.
$overlay = Join-Path $work 'overlay'
Remove-Item -Recurse -Force $overlay -ErrorAction SilentlyContinue
Copy-Item -Recurse (Join-Path $here 'vcpkg-ports\libplist') (Join-Path $overlay 'libplist')
if ($LibplistSource) {
    $portfile = Join-Path $overlay 'libplist\portfile.cmake'
    $text = Get-Content -Raw $portfile
    $local = (Resolve-Path $LibplistSource).Path -replace '\\','/'
    $text = $text -replace '(?s)vcpkg_from_github\(.*?\n\)', @"
set(SOURCE_PATH "`${CURRENT_BUILDTREES_DIR}/src/local")
file(REMOVE_RECURSE "`${SOURCE_PATH}")
file(COPY "$local/" DESTINATION "`${SOURCE_PATH}")
"@
    Set-Content -NoNewline $portfile $text
}

$build = Join-Path $work 'build'
$out = Join-Path $here 'out'
$env:VCPKG_OVERLAY_PORTS = $overlay
cmake -S $appleAuth -B $build -G 'Visual Studio 17 2022' -A x64 `
    "-DCMAKE_TOOLCHAIN_FILE=$vcpkg\scripts\buildsystems\vcpkg.cmake" `
    -DVCPKG_TARGET_TRIPLET=x64-windows-static-md -DBUILD_SHARED_LIBS=ON `
    -DAPPLE_AUTH_WITH_CURL=OFF -DAPPLE_AUTH_BUILD_EXAMPLES=OFF
cmake --build $build --config Release --parallel
cmake --install $build --config Release --prefix $out
Get-FileHash (Join-Path $out 'bin\apple_auth_client.dll') -Algorithm SHA256
