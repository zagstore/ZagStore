#Requires -Version 7.2
<#
.SYNOPSIS
Read-only, sanitised Zag Loader diagnostics for physical Windows testing.

.DESCRIPTION
Collects environment, installation, Apple device service, device capability
and pairing state. It never signs in, never creates or changes a pairing or
certificate, and never reads credentials, tokens, private keys or pairing
records. Device identifiers are replaced by a short SHA-256 reference so the
report can be shared. Review the report before sharing it.

Optional: -Probe <path to zag-modern-pairing-probe.exe> additionally asks a
connected iPhone or iPad whether its remote pairing service answers the
handshake. The probe never pairs and writes nothing.
#>
param(
    [string] $Install = (Join-Path $env:LOCALAPPDATA 'Programs\Zag Loader'),
    [string] $Probe,
    [string] $Output = (Join-Path ([Environment]::GetFolderPath('Desktop')) ("ZagLoader-Diagnostics-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt'))
)

$ErrorActionPreference = 'Continue'
$lines = [Collections.Generic.List[string]]::new()
function Add([string] $text) { $lines.Add($text) }
function Reference([string] $udid) {
    $bytes = [Text.Encoding]::ASCII.GetBytes($udid.ToUpperInvariant())
    $hash = [Security.Cryptography.SHA256]::Create().ComputeHash($bytes)
    'device-' + ([Convert]::ToHexString($hash).Substring(0, 10).ToLowerInvariant())
}
function Run-Json([string] $file, [string[]] $arguments, [int] $seconds = 40) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    $info = [Diagnostics.ProcessStartInfo]::new($file)
    foreach ($argument in $arguments) { $info.ArgumentList.Add($argument) }
    $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true; $info.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($info)
    $out = $process.StandardOutput.ReadToEndAsync(); $null = $process.StandardError.ReadToEndAsync()
    if (-not $process.WaitForExit($seconds * 1000)) { $process.Kill($true); return @{ timeout = $true } }
    try { return ($out.Result | ConvertFrom-Json -AsHashtable) } catch { return @{ exit = $process.ExitCode; unparsable = $true } }
}
function Pick($table, [string[]] $keys) {
    if ($null -eq $table) { return 'unavailable' }
    ($keys | Where-Object { $table.ContainsKey($_) } | ForEach-Object { "$_=$($table[$_])" }) -join ', '
}

Add "Zag Loader diagnostics (read-only, sanitised)"
Add ("Collected: " + (Get-Date).ToUniversalTime().ToString('u'))
Add ""
Add "== Windows"
$os = Get-CimInstance Win32_OperatingSystem
Add "$($os.Caption) $($os.Version) build $($os.BuildNumber) $($os.OSArchitecture)"
Add ("UI culture: " + (Get-UICulture).Name + "; format culture: " + (Get-Culture).Name)
$dpi = (Get-ItemProperty 'HKCU:\Control Panel\Desktop\WindowMetrics' -Name AppliedDPI -ErrorAction SilentlyContinue).AppliedDPI
Add ("Primary display scaling: " + $(if ($dpi) { [math]::Round($dpi / 96 * 100).ToString() + '%' } else { 'unknown' }))
Add-Type -AssemblyName System.Windows.Forms
foreach ($screen in [Windows.Forms.Screen]::AllScreens) {
    Add ("Monitor: " + $screen.Bounds.Width + "x" + $screen.Bounds.Height + $(if ($screen.Primary) { ' (primary)' } else { '' }))
}
$theme = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction SilentlyContinue)
Add ("Apps use light theme: " + $theme.AppsUseLightTheme)
$fonts = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' -ErrorAction SilentlyContinue
foreach ($family in 'Segoe UI Variable', 'Segoe UI', 'Nirmala UI', 'Vrinda', 'Segoe UI Emoji') {
    $present = $fonts.PSObject.Properties.Name | Where-Object { $_ -like "$family*" } | Select-Object -First 1
    Add ("Font $family" + ": " + $(if ($present) { 'present' } else { 'missing' }))
}
Add ""
Add "== Zag Loader installation"
Add ("Location: " + $(if (Test-Path $Install) { 'present' } else { 'missing' }))
$exe = Join-Path $Install 'ZagLoader.exe'
if (Test-Path $exe) {
    $version = (Get-Item $exe).VersionInfo
    Add ("ZagLoader.exe " + $version.ProductVersion + " file " + $version.FileVersion)
}
$files = @('ZagLoader.exe', 'helpers\zag-usb.exe', 'helpers\zag-modern-pairing-create.exe', 'helpers\zag-tvos.exe',
    'helpers\zag-desktop-signer.exe', 'helpers\zag_desktop.exe', 'helpers\zsign.exe', 'helpers\openssl.exe',
    'tools\zag-loader\zag_loader.py', 'tools\zag-loader\handoff.py', 'tools\zag-loader\desktop.py')
foreach ($relative in $files) {
    $path = Join-Path $Install $relative
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Add ("$relative  " + (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant())
    } else { Add "$relative  missing" }
}
$data = Join-Path $env:LOCALAPPDATA 'Zag Loader'
Add ("Application data folder: " + $(if (Test-Path $data) { 'present, ' + @(Get-ChildItem $data -Recurse -File -ErrorAction SilentlyContinue).Count + ' files' } else { 'missing' }))
Add "(Account names, sessions, certificates and keys are deliberately not read.)"
Add ""
Add "== Apple device support"
$service = Get-Service -Name 'Apple Mobile Device Service' -ErrorAction SilentlyContinue
Add ("Apple Mobile Device Service: " + $(if ($service) { $service.Status } else { 'not installed' }))
$apple = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -match 'Apple Mobile Device Support|iTunes|Apple Devices|Bonjour' }
foreach ($item in $apple) { Add ("Installed: " + $item.DisplayName + " " + $item.DisplayVersion) }
$store = Get-AppxPackage -Name 'AppleInc.AppleDevices' -ErrorAction SilentlyContinue
if ($store) { Add ("Apple Devices (Store): " + $store.Version) }
Add ""
Add "== Connected devices"
$usb = Join-Path $Install 'helpers\zag-usb.exe'
$discovery = Run-Json $usb @('discover-grouped') 15
if ($null -eq $discovery -or -not $discovery.ContainsKey('devices')) {
    Add "Device discovery unavailable (helper missing, failed, timed out or returned invalid data)."
} else {
    if ($discovery.devices.Count -eq 0) { Add "No devices advertised by the system device service." }
    foreach ($device in $discovery.devices) {
        $udid = [string]$device.udid
        if ($udid -notmatch '\A(?:[0-9A-Fa-f]{40}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16})\z') { Add "Skipped an invalid identifier"; continue }
        $transports = Pick $device @('usb','network','preferred_connection')
        Add ((Reference $udid) + ": " + $transports)
        if (!$device.usb) { continue }
        $status = Run-Json $usb @('--target', $udid, 'usb', 'status') 45
        Add ("  status: " + (Pick $status @('trust_verified', 'developer_mode', 'connection')))
        if ($status -and $status.ContainsKey('device') -and $status.device -is [Collections.IDictionary]) {
            Add ("  device: " + (Pick $status.device @('DeviceClass', 'ProductType', 'ProductVersion', 'BuildVersion')))
        }
        $pairing = Run-Json $usb @('--target', $udid, 'usb', 'pairing-check', 'CHECK-PAIRING') 40
        Add ("  computer trust: " + (Pick $pairing @('status')))
        if ($Probe) {
            $capability = Run-Json $Probe @($udid) 40
            Add ("  modern pairing service: " + (Pick $capability @('ok', 'stage', 'model', 'os_version', 'remote_pairing_service', 'remote_pairing_handshake', 'pairing_created')))
        }
    }
}
Add ""
Add "== Network discovery (wireless devices)"
Add "Wireless iPhones, iPads and Apple TVs are listed by Apple Mobile Device Service, not by Zag Loader."
$networkListed = 'unavailable'
if ($discovery -and $discovery.ContainsKey('devices')) { $networkListed = @($discovery.devices | Where-Object { $_.network -eq $true }).Count }
Add ("Devices listed over the network by the Apple device service: " + $networkListed)
$bonjour = Get-Service -Name 'Bonjour Service' -ErrorAction SilentlyContinue
Add ("Bonjour Service: " + $(if ($bonjour) { $bonjour.Status } else { 'not detected' }))
$profiles = @{}
foreach ($p in (Get-NetConnectionProfile -ErrorAction SilentlyContinue)) { $profiles[[int]$p.InterfaceIndex] = [string]$p.NetworkCategory }
$defaultRoute = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
$eligible = @()
foreach ($adapter in (Get-NetAdapter -ErrorAction SilentlyContinue | Sort-Object ifIndex)) {
    $ipv4 = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '169.254.*' })
    $ipv6 = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -like 'fe80*' })
    $subnet = 'none'
    if ($ipv4.Count -gt 0) {
        $octets = $ipv4[0].IPAddress.Split('.')
        $subnet = "$($octets[0]).$($octets[1]).$($octets[2]).x/$($ipv4[0].PrefixLength)"
    }
    $category = if ($profiles.ContainsKey([int]$adapter.ifIndex)) { $profiles[[int]$adapter.ifIndex] } else { 'no profile' }
    $isDefault = $defaultRoute -and $defaultRoute.InterfaceIndex -eq $adapter.ifIndex
    Add ("Adapter #$($adapter.ifIndex) '$($adapter.InterfaceDescription)': $($adapter.Status), media $($adapter.PhysicalMediaType), " +
         "virtual $($adapter.Virtual), IPv4 $subnet, IPv6 link-local $($ipv6.Count -gt 0), profile $category" + $(if ($isDefault) { ', default route' } else { '' }))
    if ($adapter.Status -eq 'Up' -and $ipv4.Count -gt 0) { $eligible += [pscustomobject]@{ Index = $adapter.ifIndex; Address = $ipv4[0].IPAddress; Category = $category } }
}
foreach ($fw in (Get-NetFirewallProfile -ErrorAction SilentlyContinue)) {
    Add ("Firewall profile $($fw.Name): enabled $($fw.Enabled), default inbound $($fw.DefaultInboundAction)")
}
$mdnsRules = @(Get-NetFirewallPortFilter -ErrorAction SilentlyContinue | Where-Object { $_.Protocol -in 'UDP',17 -and $_.LocalPort -contains '5353' } |
    Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object { $_.Direction -eq 'Inbound' })
foreach ($rule in $mdnsRules) { Add ("mDNS inbound rule '$($rule.DisplayName)': enabled $($rule.Enabled), action $($rule.Action), profiles $($rule.Profile)") }
if ($mdnsRules.Count -eq 0) { Add "No explicit inbound UDP 5353 rule observed, or rules unavailable." }
$appRules = @(Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue | Where-Object { $_.Program -match 'AppleMobileDeviceService|mDNSResponder|AppleDevices|ZagLoader|zag-usb' })
foreach ($filter in $appRules) {
    $rule = $filter | Get-NetFirewallRule -ErrorAction SilentlyContinue
    foreach ($r in $rule) { Add ("App rule '$($r.DisplayName)' for $(Split-Path -Leaf $filter.Program): $($r.Direction) $($r.Action), enabled $($r.Enabled), profiles $($r.Profile)") }
}
if ($appRules.Count -eq 0) { Add "No matching application rules observed, or rules unavailable." }
$lockdown = Join-Path $env:ProgramData 'Apple\Lockdown'
try {
    $records = @(Get-ChildItem -LiteralPath $lockdown -Filter '*.plist' -File -ErrorAction Stop | Where-Object { $_.BaseName -ne 'SystemConfiguration' })
    Add ("Pairing records held by the Apple device service: " + $records.Count + " (contents not read)")
    if ($discovery -and $discovery.ContainsKey('devices')) {
        foreach ($device in $discovery.devices) {
            $has = @($records | Where-Object { $_.BaseName -ieq [string]$device.udid }).Count -gt 0
            Add ("  " + (Reference ([string]$device.udid)) + ": record present $has")
        }
    }
} catch { Add "Pairing record folder not readable without administrator rights (not required)." }

# One read-only mDNS question per adapter, sent from that adapter's address.
# Decode only bounded DNS names, including compression pointers. Never log names.
function Read-DnsName([byte[]]$packet, [ref]$cursor) {
    $i = $cursor.Value
    $resume = -1
    $labels = @()
    for ($step = 0; $step -lt 128 -and $i -lt $packet.Length; $step++) {
        $n = [int]$packet[$i]; $i++
        if ($n -eq 0) {
            $cursor.Value = if ($resume -lt 0) { $i } else { $resume }
            return ($labels -join '.')
        }
        if ($n -ge 192 -and $i -lt $packet.Length) {
            if ($resume -lt 0) { $resume = $i + 1 }
            $i = ($n -band 63) * 256 + $packet[$i]
        } elseif ($n -le 63 -and $i + $n -le $packet.Length) {
            $labels += [Text.Encoding]::ASCII.GetString($packet,$i,$n)
            $i += $n
        } else { break }
    }
    throw 'Invalid DNS name'
}
function Get-PtrAnswers([byte[]]$packet) {
    if ($packet.Length -lt 12 -or ($packet[2] -band 248) -ne 128 -or ($packet[3] -band 15)) { return }
    $questions = 256 * $packet[4] + $packet[5]
    $answers = 256 * $packet[6] + $packet[7]
    $i = 12
    for ($j=0; $j -lt $questions; $j++) {
        $null = Read-DnsName $packet ([ref]$i)
        $i += 4
    }
    for ($j=0; $j -lt $answers; $j++) {
        $owner = Read-DnsName $packet ([ref]$i)
        if ($i + 10 -gt $packet.Length) { return }
        $length = 256 * $packet[$i+8] + $packet[$i+9]
        $end = $i + 10 + $length
        if ($end -gt $packet.Length) { return }
        if ($packet[$i] -eq 0 -and $packet[$i+1] -eq 12 -and ($packet[$i+2] -band 127) -eq 0 -and
            $packet[$i+3] -eq 1 -and ($packet[($i+4)..($i+7)] -ne 0).Count -gt 0) {
            $i += 10
            $targetName = Read-DnsName $packet ([ref]$i)
            if ($i -eq $end -and $targetName.EndsWith(".$owner",[StringComparison]::OrdinalIgnoreCase)) { $owner }
        }
        $i = $end
    }
}
function Encode-Name([string] $name) {
    $bytes = [Collections.Generic.List[byte]]::new()
    foreach ($label in $name.TrimEnd('.').Split('.')) {
        $data = [Text.Encoding]::ASCII.GetBytes($label); $bytes.Add([byte]$data.Length); $bytes.AddRange($data)
    }
    $bytes.Add(0); $bytes.ToArray()
}
$services = @('_apple-mobdev2._tcp.local', '_remotepairing._tcp.local', '_airplay._tcp.local')
foreach ($interface in $eligible) {
    $counts = @{}
    foreach ($service in $services) { $counts[$service] = [Collections.Generic.HashSet[string]]::new() }
    $client = $null
    try {
        $client = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([Net.IPAddress]::Parse($interface.Address), 0))
        $client.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::IP, [Net.Sockets.SocketOptionName]::MulticastInterface,
            [Net.IPAddress]::Parse($interface.Address).GetAddressBytes())
        $client.Client.ReceiveTimeout = 500
        $target = [Net.IPEndPoint]::new([Net.IPAddress]::Parse('224.0.0.251'), 5353)
        foreach ($service in $services) {
            [byte[]] $question = @([byte[]](0,0, 0,0, 0,1, 0,0, 0,0, 0,0)) + @(Encode-Name $service) + @([byte[]](0,12, 0x80,1))
            $null = $client.Send($question, $question.Length, $target)
        }
        $deadline = (Get-Date).AddSeconds(3)
        while ((Get-Date) -lt $deadline) {
            try {
                $from = [Net.IPEndPoint]::new([Net.IPAddress]::Any, 0)
                $packet = $client.Receive([ref]$from)
                if ($from.Port -ne 5353) { continue }
                try {
                    foreach ($service in (Get-PtrAnswers $packet)) {
                        if ($counts.ContainsKey($service)) { $null = $counts[$service].Add($from.Address.ToString()) }
                    }
                } catch { continue }
            } catch [Net.Sockets.SocketException] {
                if ($_.Exception.SocketErrorCode -ne [Net.Sockets.SocketError]::TimedOut) { throw }
            }
        }
        $summary = ($services | ForEach-Object { "$($_.Split('.')[0])=$($counts[$_].Count)" }) -join ', '
        Add ("mDNS answers on adapter #$($interface.Index) (profile $($interface.Category)): $summary")
    } catch {
        Add ("mDNS question on adapter #$($interface.Index) could not be sent: " + $_.Exception.GetType().Name)
    } finally { if ($client) { $client.Dispose() } }
}
if ($eligible.Count -eq 0) { Add "No connected adapter with an IPv4 address." }
Add ""
Add "== Signing identity on the device"
Add "Not readable from a computer: Zag Store keeps it in the device Keychain. A Zag Store build with"
Add "identity-rejection-v1 reports the exact reason to Zag Loader during Signing Setup."
Add ""
Add "== Interpretation hints"
Add "computer trust already_trusted: USB trust is valid for this PC."
Add "modern pairing service available + handshake responded: Loader-assisted modern pairing is possible over USB."
Add "helpers\zag-modern-pairing-create.exe missing: this build cannot offer assisted pairing to iOS 17.4 or later."
Add "Wireless discovery:"
Add "  Counts are distinct IPv4 responders to PTR questions during a three-second sample."
Add "  AirPlay may come from a different device. It cannot establish reachability of the target."
Add "  Compare apple-mobdev2 answers with the system network list and USB trust records."
Add "  Zero answers are inconclusive. Repeat with the target awake, first unplugged, then on USB."
Add "  Check the device's wireless sync setting in Apple Devices. Keep firewall settings unchanged."
$lines | Set-Content -LiteralPath $Output -Encoding utf8 -ErrorAction Stop
Write-Host "Diagnostics written to $Output"
