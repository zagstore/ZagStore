# Run in a clean, disposable Windows x64 user profile with a full source checkout.
# The installer smoke test registers and uninstalls the same AppId as the real application.
# Requires PowerShell 7, gh (Actions read), Git, .NET SDK 10.0.405 and VS 2022 C++ tools.
# Use -Archives for offline component ZIPs named per the lock file. Runtime downloads
# remain checksum-pinned in package.ps1.
[CmdletBinding()]
param([Parameter(Mandatory)][string] $Output, [string] $Archives, [string] $Repository)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot/../../..").Path
$baseline = 'c1383cb616980fea75cf5dcece33a9f91617b494'
if (Test-Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{44AAFEDA-AF30-4C04-A89C-4A5F1475C012}_is1') {
    throw 'Use a clean Windows test profile without a registered Zag Loader installation.'
}
if ((dotnet --version) -ne '10.0.405') { throw 'Expected .NET SDK 10.0.405' }
git -C $root diff --quiet $baseline -- AppleAuthCore IDeviceKitten Zsign tools/zag-loader/native-usb tools/zag-loader/native-tvos tools/zag-loader/windows/build-*.ps1 tools/zag-loader/windows/SealHandoff.inc tools/zag-loader/windows/DesktopStrictSigner.cpp tools/zag-loader/windows/DesktopStrictSigner.manifest tools/zag-loader/windows/pairing_files.rs
if ($LASTEXITCODE -ne 0) { throw 'Native sources changed or baseline unavailable. Run full validation.' }
$work = Join-Path ([IO.Path]::GetTempPath()) ("ZagValidation-" + [guid]::NewGuid())
$components = Join-Path $work components
$oldTemp = $env:RUNNER_TEMP
$env:RUNNER_TEMP = $work
try {
    $null = New-Item -ItemType Directory -Path $components
    if (!$Archives -and !$Repository) { throw 'Pass -Archives with the component ZIPs, or -Repository owner/name of the CI run that built them.' }
    $repo = "repos/$Repository/actions"
    $items = Import-Csv "$PSScriptRoot/components-48992790549.tsv" -Delimiter "`t" -Header Name,Id,Digest
    if (!$Archives) {
        $run = gh api "$repo/runs/48992790549" | ConvertFrom-Json
        if ($run.head_sha -ne $baseline -or $run.conclusion -ne 'success' -or
            $run.path -ne '.github/workflows/zloader-windows-validation.yml' -or
            $run.head_branch -ne 'feature/zag-loader-windows') { throw 'Unexpected source run' }
    }
    foreach ($item in $items) {
        $name = $item.Name
        if ($Archives) { $file = Join-Path $Archives "$name.zip" }
        else {
            $file = Join-Path $work "$name.zip"
            $meta = gh api "$repo/artifacts/$($item.Id)" | ConvertFrom-Json
            if ($meta.workflow_run.id -ne 48992790549 -or $meta.name -ne $name -or
                $meta.digest -ne "sha256:$($item.Digest)") { throw "Invalid provenance for $name" }
            $download = Start-Process gh -ArgumentList 'api',"$repo/artifacts/$($item.Id)/zip" -RedirectStandardOutput $file -Wait -PassThru -NoNewWindow
            if ($download.ExitCode) { throw "Cannot download $name" }
        }
        if ((Get-FileHash $file).Hash -ne $item.Digest) { throw "Invalid component hash for $name" }
        Expand-Archive $file -DestinationPath (Join-Path $components $name)
    }
    & "$PSScriptRoot/package.ps1" -Components $components -Output $Output
    if ($LASTEXITCODE -ne 0 -or !(Test-Path (Join-Path $Output 'SHA256SUMS.txt'))) { throw 'Packaging failed' }
    Write-Host "Installed screenshots in $work/zag-ui-captures"
} finally { $env:RUNNER_TEMP = $oldTemp }
