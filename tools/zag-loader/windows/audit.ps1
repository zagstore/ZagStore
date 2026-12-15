param(
    [Parameter(Mandatory = $true)][string] $Payload,
    [Parameter(Mandatory = $true)][string] $Output
)

$ErrorActionPreference = 'Stop'
$vswhere = Join-Path "${env:ProgramFiles(x86)}" 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -version '[17.0,18.0)' -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'Missing Visual Studio compiler tools' }
$version = (Get-Content (Join-Path $vs 'VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt')).Trim()
$dumpbin = Join-Path $vs "VC/Tools/MSVC/$version/bin/Hostx64/x64/dumpbin.exe"
$root = (Resolve-Path $Payload).Path
$report = [Collections.Generic.List[string]]::new()
foreach ($file in (Get-ChildItem $root -Recurse -File | Where-Object Extension -In '.exe', '.dll', '.pyd')) {
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    if ($bytes.Length -lt 64 -or [BitConverter]::ToUInt16($bytes, 0) -ne 0x5a4d) {
        throw "Invalid PE file: $($file.Name)"
    }
    $header = [BitConverter]::ToInt32($bytes, 0x3c)
    if ($header -lt 64 -or $header -gt ($bytes.Length - 24) -or
        [BitConverter]::ToUInt32($bytes, $header) -ne 0x4550) {
        throw "Invalid PE header: $($file.Name)"
    }
    $machine = [BitConverter]::ToUInt16($bytes, $header + 4)
    if ($machine -ne 0x8664) {
        # Managed AnyCPU assemblies use an i386 PE header. Application
        # hosts and private runtimes must still be native x64.
        if ($machine -ne 0x14c -or $file.Extension -ne '.dll') {
            throw "Unexpected architecture: $($file.Name)"
        }
        $stream = [IO.File]::OpenRead($file.FullName)
        try {
            $reader = [System.Reflection.PortableExecutable.PEReader]::new($stream)
            $clr = $reader.PEHeaders.CorHeader
            if (-not $clr -or (([int]$clr.Flags -band 3) -ne 1)) {
                throw "Unexpected non-x64 runtime dependency: $($file.Name)"
            }
        } finally { $stream.Dispose() }
    }
    $relative = [IO.Path]::GetRelativePath($root, $file.FullName)
    $report.Add("$relative (PE machine 0x$($machine.ToString('x4')))")
    $lines = & $dumpbin /dependents $file.FullName
    if ($LASTEXITCODE -ne 0) { throw "Cannot audit imports for $relative" }
    foreach ($line in $lines) {
        if ($line -notmatch '^\s+([\w.-]+\.dll)\s*$') { continue }
        $dll = $Matches[1]
        if (Test-Path -LiteralPath (Join-Path $file.DirectoryName $dll) -PathType Leaf) {
            $report.Add("  $dll (bundled)")
        } elseif ($dll -match '^(api-ms-win-|ext-ms-win-)' -or
            ($dll -notmatch '^(vcruntime|msvcp|concrt)' -and
             (Test-Path -LiteralPath (Join-Path "$env:SystemRoot/System32" $dll) -PathType Leaf))) {
            $report.Add("  $dll (Windows)")
        } else {
            throw "$relative requires missing dependency $dll"
        }
    }
}
$report | Set-Content -LiteralPath $Output -Encoding utf8
