param(
    [Parameter(Mandatory = $true)][string] $OutputDirectory,
    [switch] $OfflineTest
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$zsign = Join-Path $repo 'Zsign'
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
[IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null
$tempRoot = [IO.Path]::GetTempPath()
$stage = Join-Path $tempRoot ('zag-strict-signer-' + [Guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($stage) | Out-Null

function Replace-Once([string] $Source, [string] $Old, [string] $New) {
    if ([regex]::Matches($Source, [regex]::Escape($Old)).Count -ne 1) {
        throw "Pinned Zsign source no longer matches the Windows adapter: $Old"
    }
    return $Source.Replace($Old, $New)
}

try {
    # Build against the existing submodule's Windows static libraries and
    # project, in a disposable source tree. Keep the pinned checkout clean.
    Copy-Item (Join-Path $zsign 'src') $stage -Recurse
    Copy-Item (Join-Path $zsign 'build') $stage -Recurse
    $common = Join-Path $stage 'src/common/fs.cpp'
    $text = [IO.File]::ReadAllText($common)
    # Canonical slash-based paths are required for extension lookup, signing
    # order, and resource keys in the shared strict Zsign implementation.
    $text = Replace-Once $text 'string strPath = strFolder + "\\" + strName;' 'string strPath = strFolder + "/" + strName;'
    $text = Replace-Once $text 'while (::FindNextFileA(hFind, &fd)) {' 'do {'
    $text = [regex]::Replace($text, '(?m)^\t}\r?\n\t::FindClose\(hFind\);', {param($match)
        return "`t} while (::FindNextFileA(hFind, &fd));`n`t::FindClose(hFind);"
    })
    if (-not $text.Contains('} while (::FindNextFileA(hFind, &fd));')) {
        throw 'Pinned Zsign directory enumeration no longer matches the Windows adapter'
    }
    [IO.File]::WriteAllText($common, $text)
    $projectDirectory = Join-Path $stage 'build/windows/vs2022/zsign'
    Copy-Item (Join-Path $PSScriptRoot 'DesktopStrictSigner.cpp') $projectDirectory
    Copy-Item (Join-Path $PSScriptRoot 'SealHandoff.inc') $projectDirectory
    Copy-Item (Join-Path $PSScriptRoot 'DesktopStrictSigner.manifest') $projectDirectory

    $project = Join-Path $projectDirectory 'zsign.vcxproj'
    $xml = [IO.File]::ReadAllText($project)
    $compilerInputs = @'
    <ClCompile Include="DesktopStrictSigner.cpp" />
    <ClCompile Include="..\..\..\..\src\zag_components.cpp" />
    <Manifest Include="DesktopStrictSigner.manifest" />
'@
    $xml = Replace-Once $xml '    <ClCompile Include="..\..\..\..\src\zsign.cpp" />' $compilerInputs
    $xml = [regex]::Replace($xml, '(?s)\s*<PostBuildEvent>.*?</PostBuildEvent>', '')
    $xml = Replace-Once $xml '    <ClCompile Include="DesktopStrictSigner.cpp" />' @'
    <ClCompile Include="DesktopStrictSigner.cpp">
      <LanguageStandard>stdcpp17</LanguageStandard>
    </ClCompile>
'@
    [IO.File]::WriteAllText($project, $xml)

    $vswhere = Join-Path "${env:ProgramFiles(x86)}" 'Microsoft Visual Studio/Installer/vswhere.exe'
    $vs = & $vswhere -latest -version '[17.0,18.0)' -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if ($LASTEXITCODE -ne 0 -or -not $vs) { throw 'Visual Studio 2022 C++ tools are required' }
    $msbuild = Join-Path $vs 'MSBuild/Current/Bin/amd64/MSBuild.exe'
    $env:_CL_ = '/DOPENSSL_SUPPRESS_DEPRECATED /DNOMINMAX'
    $name = 'zag-desktop-signer'
    if ($OfflineTest) {
        $name += '-fixture'
        $env:_CL_ += ' /DZAG_SIGNER_OFFLINE_TEST'
    }
    & $msbuild $project /m /p:Configuration=Release /p:Platform=x64 "/p:TargetName=$name" "/p:OutDir=$OutputDirectory" /verbosity:minimal
    if ($LASTEXITCODE -ne 0) { throw 'Windows strict Zsign build failed' }
    $binary = Join-Path $OutputDirectory "$name.exe"
    if (-not (Test-Path $binary -PathType Leaf)) { throw 'Windows strict Zsign output is missing' }

    $tool = (Get-Content (Join-Path $vs 'VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt')).Trim()
    $dumpbin = Join-Path $vs "VC/Tools/MSVC/$tool/bin/Hostx64/x64/dumpbin.exe"
    $headers = & $dumpbin /headers $binary
    if ($LASTEXITCODE -ne 0 -or -not ($headers -match '8664 machine \(x64\)')) {
        throw 'Expected x64 Windows strict Zsign executable'
    }
    & $dumpbin /dependents $binary
    if ($LASTEXITCODE -ne 0) { throw 'Windows strict Zsign import audit failed' }
    Get-FileHash -Algorithm SHA256 $binary
}
finally {
    Remove-Item -LiteralPath $stage -Recurse -Force
}
