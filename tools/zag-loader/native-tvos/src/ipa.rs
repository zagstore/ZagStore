//! Independent validation of a signed tvOS IPA against the live Apple TV.
//!
//! The signer validates its own output; this module checks the same IPA again
//! at install time, from the bytes that will be uploaded, against the UDID and
//! tvOS version the authenticated device reported. It refuses iOS-only and
//! simulator builds, unsigned code, unsupported nested bundles, profiles for other
//! platforms or devices, and expired profiles. The profile's CMS signature is
//! verified by the signer (OpenSSL, pinned Apple root) and again by the device.

use std::io::Read;

use serde_json::{json, Value};

use crate::Failure;

const MAX_ENTRIES: usize = 20_000;
const MAX_METADATA: u64 = 1024 * 1024;
const MAX_BINARY: u64 = 256 * 1024 * 1024;
const PLATFORM_TVOS: u32 = 3;
const CPU_ARM64: u32 = 0x0100_000C;

fn bad(message: impl Into<String>) -> Failure {
    Failure::new("invalid_ipa", message)
}

struct Entry {
    name: String,
    method: u16,
    flags: u16,
    crc: u32,
    compressed: u64,
    size: u64,
    offset: u64,
}

/// A bounded, read-only zip reader (stored and deflate entries, no zip64).
pub struct Zip<'a> {
    data: &'a [u8],
    entries: Vec<Entry>,
}

fn u16_at(data: &[u8], at: usize) -> Result<u16, Failure> {
    data.get(at..at + 2).map(|b| u16::from_le_bytes([b[0], b[1]])).ok_or_else(|| bad("truncated archive"))
}

fn u32_at(data: &[u8], at: usize) -> Result<u32, Failure> {
    data.get(at..at + 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]])).ok_or_else(|| bad("truncated archive"))
}

impl<'a> Zip<'a> {
    pub fn open(data: &'a [u8]) -> Result<Self, Failure> {
        if data.len() < 22 { return Err(bad("not a zip archive")); }
        let floor = data.len().saturating_sub(22 + 65_535);
        let end = (floor..=data.len().saturating_sub(22))
            .rev()
            .find(|&i| data[i..i + 4] == [0x50, 0x4B, 0x05, 0x06])
            .ok_or_else(|| bad("not a zip archive"))?;
        let count = u16_at(data, end + 10)? as usize;
        let directory = u32_at(data, end + 16)? as usize;
        if count == 0xFFFF || directory == 0xFFFF_FFFF || count > MAX_ENTRIES {
            return Err(bad("zip64 or oversized archives are not supported"));
        }
        let mut entries = Vec::with_capacity(count);
        let mut at = directory;
        for _ in 0..count {
            if u32_at(data, at)? != 0x0201_4B50 {
                return Err(bad("corrupt central directory"));
            }
            let name_len = u16_at(data, at + 28)? as usize;
            let extra = u16_at(data, at + 30)? as usize + u16_at(data, at + 32)? as usize;
            let name = data.get(at + 46..at + 46 + name_len).ok_or_else(|| bad("truncated archive"))?;
            let name = std::str::from_utf8(name).map_err(|_| bad("entry name is not UTF-8"))?.to_owned();
            if name.is_empty() || name.starts_with('/') || name.contains('\\') || name.split('/').any(|p| p == "..") {
                return Err(bad("unsafe entry name"));
            }
            entries.push(Entry {
                flags: u16_at(data, at + 8)?,
                method: u16_at(data, at + 10)?,
                crc: u32_at(data, at + 16)?,
                compressed: u32_at(data, at + 20)? as u64,
                size: u32_at(data, at + 24)? as u64,
                offset: u32_at(data, at + 42)? as u64,
                name,
            });
            at += 46 + name_len + extra;
        }
        let mut names: Vec<String> = entries.iter().map(|e| e.name.to_lowercase()).collect();
        names.sort();
        if names.windows(2).any(|w| w[0] == w[1]) {
            return Err(bad("duplicate entries"));
        }
        Ok(Self { data, entries })
    }

    pub fn names(&self) -> impl Iterator<Item = &str> {
        self.entries.iter().map(|e| e.name.as_str())
    }

    pub fn read(&self, name: &str, limit: u64) -> Result<Vec<u8>, Failure> {
        let entry = self.entries.iter().find(|e| e.name == name).ok_or_else(|| bad(format!("missing {}", short(name))))?;
        if entry.size > limit {
            return Err(bad(format!("{} is too large", short(name))));
        }
        if entry.flags & 1 != 0 {
            return Err(bad("encrypted entries are not supported"));
        }
        let at = entry.offset as usize;
        if u32_at(self.data, at)? != 0x0403_4B50 {
            return Err(bad("corrupt local header"));
        }
        let start = at + 30 + u16_at(self.data, at + 26)? as usize + u16_at(self.data, at + 28)? as usize;
        let raw = self.data.get(start..start + entry.compressed as usize).ok_or_else(|| bad("truncated entry"))?;
        let bytes = match entry.method {
            0 => raw.to_vec(),
            8 => {
                let mut out = Vec::with_capacity(entry.size as usize);
                flate2::read::DeflateDecoder::new(raw).take(entry.size + 1).read_to_end(&mut out).map_err(|_| bad("corrupt deflate data"))?;
                out
            }
            _ => return Err(bad("unsupported compression method")),
        };
        let mut crc = flate2::Crc::new();
        crc.update(&bytes);
        if bytes.len() as u64 != entry.size || crc.sum() != entry.crc {
            return Err(bad(format!("{} fails its checksum", short(name))));
        }
        Ok(bytes)
    }
}

fn short(name: &str) -> String {
    crate::diagnostics::field(name.rsplit('/').next().unwrap_or(name))
}

/// Platforms, minimum OS and signature presence for each Mach-O slice.
#[derive(Debug, PartialEq)]
pub struct Slice {
    pub cpu: u32,
    pub platforms: Vec<u32>,
    pub minimum: Option<(u32, u32, u32)>,
    pub signed: bool,
}

pub fn is_macho(data: &[u8]) -> bool {
    matches!(data.get(..4), Some([0xCF, 0xFA, 0xED, 0xFE] | [0xCA, 0xFE, 0xBA, 0xBE] | [0xCA, 0xFE, 0xBA, 0xBF] | [0xCE, 0xFA, 0xED, 0xFE]))
}

pub fn slices(data: &[u8]) -> Result<Vec<Slice>, Failure> {
    let be = |at: usize| data.get(at..at + 4).map(|b| u32::from_be_bytes([b[0], b[1], b[2], b[3]])).ok_or_else(|| bad("truncated universal binary"));
    match data.get(..4) {
        Some([0xCF, 0xFA, 0xED, 0xFE]) => Ok(vec![thin(data)?]),
        Some([0xCA, 0xFE, 0xBA, wide @ (0xBE | 0xBF)]) => {
            let wide = *wide == 0xBF;
            let count = be(4)? as usize;
            if !(1..=16).contains(&count) {
                return Err(bad("invalid universal binary"));
            }
            let width = if wide { 32 } else { 20 };
            let mut out = Vec::new();
            for i in 0..count {
                let at = 8 + i * width;
                let (offset, size) = if wide {
                    ((be(at + 8)? as u64) << 32 | be(at + 12)? as u64, (be(at + 16)? as u64) << 32 | be(at + 20)? as u64)
                } else {
                    (be(at + 8)? as u64, be(at + 12)? as u64)
                };
                let slice = data.get(offset as usize..(offset + size) as usize).ok_or_else(|| bad("invalid universal slice"))?;
                out.push(thin(slice)?);
            }
            Ok(out)
        }
        _ => Err(bad("not a 64-bit Mach-O binary")),
    }
}

fn thin(data: &[u8]) -> Result<Slice, Failure> {
    let cpu = u32_at(data, 4)?;
    let count = u32_at(data, 16)? as usize;
    let size = u32_at(data, 20)? as usize;
    if count > 4096 || 32 + size > data.len() {
        return Err(bad("invalid Mach-O load commands"));
    }
    let mut slice = Slice { cpu, platforms: Vec::new(), minimum: None, signed: false };
    let version = |v: u32| (v >> 16, (v >> 8) & 0xFF, v & 0xFF);
    let mut at = 32;
    for _ in 0..count {
        let cmd = u32_at(data, at)? & !0x8000_0000;
        let len = u32_at(data, at + 4)? as usize;
        if len < 8 || at + len > 32 + size {
            return Err(bad("invalid Mach-O load command"));
        }
        match cmd {
            0x32 => {
                slice.platforms.push(u32_at(data, at + 8)?);
                slice.minimum = Some(version(u32_at(data, at + 12)?));
            }
            0x2F => {
                slice.platforms.push(PLATFORM_TVOS);
                slice.minimum = Some(version(u32_at(data, at + 8)?));
            }
            0x24 => slice.platforms.push(1),
            0x25 => slice.platforms.push(2),
            0x30 => slice.platforms.push(4),
            0x1D => slice.signed = true,
            _ => {}
        }
        at += len;
    }
    Ok(slice)
}

pub fn parse_version(text: &str) -> Option<(u32, u32, u32)> {
    let parts: Vec<u32> = text.split('.').map(|p| p.parse().ok().filter(|_| !p.is_empty() && p.len() <= 4)).collect::<Option<_>>()?;
    match parts[..] {
        [a] => Some((a, 0, 0)),
        [a, b] => Some((a, b, 0)),
        [a, b, c] => Some((a, b, c)),
        _ => None,
    }
}

/// The XML plist inside a CMS-wrapped provisioning profile.
fn profile_plist(cms: &[u8]) -> Result<plist::Dictionary, Failure> {
    let find = |needle: &[u8]| cms.windows(needle.len()).position(|w| w == needle);
    let start = find(b"<?xml").ok_or_else(|| bad("embedded profile has no property list"))?;
    let end = find(b"</plist>").filter(|&e| e > start).ok_or_else(|| bad("embedded profile is truncated"))? + 8;
    plist::from_bytes(&cms[start..end]).map_err(|_| bad("embedded profile is unreadable"))
}

/// The validated identity of a tvOS IPA.
#[derive(Debug, Clone, PartialEq)]
pub struct App {
    pub bundle: String,
    pub version: String,
    pub build: String,
    pub team: String,
    pub expires: String,
    pub extensions: Vec<String>,
}

impl App {
    pub fn summary(&self) -> Value {
        json!({"bundle": self.bundle, "version": self.version, "build": self.build, "team": self.team, "profile_expires": self.expires, "extensions": self.extensions})
    }
}

/// Validates a signed tvOS IPA for the Apple TV with `udid` running `device_os`.
pub fn validate(data: &[u8], udid: &str, device_os: &str, now: std::time::SystemTime) -> Result<App, Failure> {
    let zip = Zip::open(data)?;
    let infos: Vec<&str> = zip
        .names()
        .filter(|n| n.strip_prefix("Payload/").and_then(|r| r.strip_suffix(".app/Info.plist")).is_some_and(|app| !app.is_empty() && !app.contains('/')))
        .collect();
    let [info_name] = infos[..] else { return Err(bad("expected exactly one app in Payload")) };
    let root = info_name.strip_suffix("Info.plist").expect("matched").to_owned();
    // Accept only direct PlugIns/<name>.appex children; every discovered
    // component must have independent metadata, signed code and a profile.
    let mut extensions = std::collections::BTreeSet::new();
    for name in zip.names() {
        if !name.starts_with(&root) && !name.starts_with("META-INF/") && name != "Payload/" && name != root.trim_end_matches('/') {
            return Err(bad("unexpected content outside the app"));
        }
        let Some(inner) = name.strip_prefix(&root) else { continue };
        let parts: Vec<&str> = inner.split('/').collect();
        for (index, part) in parts.iter().enumerate() {
            let lower = part.to_ascii_lowercase();
            if lower.ends_with(".app") || lower.ends_with(".appex") || lower.ends_with(".xpc") {
                if index != 1 || parts[0] != "PlugIns" || !part.ends_with(".appex") || part.len() <= 6
                    || part.len() > 126 || !part.bytes().all(|b| b.is_ascii_alphanumeric() || b"_. -".contains(&b)) {
                    return Err(bad("unsupported nested application or extension layout"));
                }
                extensions.insert(format!("{root}PlugIns/{part}/"));
                if extensions.len() > 31 { return Err(bad("too many application extensions")); }
            }
        }
    }
    // Validate children before accepting the archive; no unvalidated PlugIns
    // bundle can be transferred. Profiles are independently device-bound.
    let device = parse_version(device_os).ok_or_else(|| Failure::malformed("the Apple TV reported an invalid tvOS version"))?;
    let mut app = validate_component(&zip, &root, udid, device_os, device, now)?;
    let mut identifiers = std::collections::BTreeSet::new();
    identifiers.insert(app.bundle.to_ascii_lowercase());
    for extension in extensions {
        let child = validate_component(&zip, &extension, udid, device_os, device, now)?;
        if !child.bundle.starts_with(&format!("{}.", app.bundle))
            || !identifiers.insert(child.bundle.to_ascii_lowercase()) {
            return Err(bad("invalid or duplicate extension bundle identifier"));
        }
        if child.team != app.team {
            return Err(Failure::new("profile_mismatch", "extension profile belongs to a different team"));
        }
        app.extensions.push(child.bundle);
    }
    Ok(app)
}

fn validate_component(zip: &Zip<'_>, root: &str, udid: &str, device_os: &str,
                      device: (u32, u32, u32), now: std::time::SystemTime) -> Result<App, Failure> {
    let info_name = format!("{root}Info.plist");
    let info: plist::Dictionary = plist::from_bytes(&zip.read(&info_name, MAX_METADATA)?).map_err(|_| bad("Info.plist is unreadable"))?;
    let text = |key: &str| info.get(key).and_then(plist::Value::as_string).map(str::to_owned);
    let platforms: Vec<&str> = info.get("CFBundleSupportedPlatforms").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|v| v.as_string()).collect()).unwrap_or_default();
    if !platforms.contains(&"AppleTVOS") {
        return Err(Failure::new("not_tvos_app", "this is not a tvOS app; iOS-only apps cannot be installed on Apple TV"));
    }
    let families: Vec<u64> = info.get("UIDeviceFamily").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|v| v.as_unsigned_integer()).collect()).unwrap_or_default();
    if platforms != ["AppleTVOS"] || families != [3] || text("DTPlatformName").as_deref() != Some("appletvos") {
        return Err(Failure::new("not_tvos_app", "the app is not built only for Apple TV devices"));
    }
    let bundle = text("CFBundleIdentifier").filter(|b| b.len() <= 155 && b.contains('.') && b.split('.').all(|part| !part.is_empty() && part.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-'))).ok_or_else(|| bad("invalid bundle identifier"))?;
    let minimum = text("MinimumOSVersion").as_deref().and_then(parse_version).ok_or_else(|| bad("invalid MinimumOSVersion"))?;
    if minimum > device {
        return Err(Failure::new("os_too_old", format!("the app needs tvOS {}.{}; the Apple TV runs {device_os}", minimum.0, minimum.1)));
    }
    let executable = text("CFBundleExecutable").filter(|e| !e.is_empty() && e.len() <= 64 && e.bytes().all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)) && e != "." && e != "..").ok_or_else(|| bad("invalid executable name"))?;

    // Every Mach-O in the bundle must be a signed tvOS device build.
    let main = format!("{root}{executable}");
    let mut saw_main = false;
    for name in zip.names().filter(|n| n.starts_with(root) && !n.ends_with('/')) {
        let entry = zip.entries.iter().find(|e| e.name == name).expect("listed");
        if entry.size < 4 || entry.size > MAX_BINARY {
            continue;
        }
        let head = zip.read(name, MAX_BINARY)?;
        if !is_macho(&head) {
            continue;
        }
        let parts = slices(&head)?;
        if parts.iter().any(|s| s.platforms != [PLATFORM_TVOS]) {
            return Err(Failure::new("not_tvos_app", format!("{} is not built for tvOS devices", short(name))));
        }
        if parts.iter().any(|s| !s.signed) {
            return Err(bad(format!("{} is not signed", short(name))));
        }
        if name == main {
            saw_main = true;
            let arm64 = parts.iter().find(|s| s.cpu == CPU_ARM64).ok_or_else(|| Failure::new("not_tvos_app", "the executable has no arm64 slice"))?;
            if arm64.minimum.is_some_and(|m| m > device) {
                return Err(Failure::new("os_too_old", "the executable needs a newer tvOS than the Apple TV runs"));
            }
        }
    }
    if !saw_main {
        return Err(bad("missing app executable"));
    }
    zip.read(&format!("{root}_CodeSignature/CodeResources"), MAX_METADATA).map_err(|_| bad("the app has no sealed resources"))?;

    let profile = profile_plist(&zip.read(&format!("{root}embedded.mobileprovision"), MAX_METADATA)?)?;
    let strings = |key: &str| -> Vec<String> {
        profile.get(key).and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|v| v.as_string().map(str::to_owned)).collect()).unwrap_or_default()
    };
    if !strings("Platform").iter().any(|p| p == "tvOS") {
        return Err(Failure::new("profile_mismatch", "the embedded profile is not a tvOS profile"));
    }
    if profile.get("ProvisionsAllDevices").and_then(|v| v.as_boolean()) == Some(true) {
        return Err(Failure::new("profile_mismatch", "enterprise profiles are refused"));
    }
    if !strings("ProvisionedDevices").iter().any(|d| d.eq_ignore_ascii_case(udid)) {
        return Err(Failure::new("profile_mismatch", "the embedded profile does not cover this Apple TV"));
    }
    let team = match &strings("TeamIdentifier")[..] {
        [team] if team.len() == 10 && team.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()) => team.clone(),
        _ => return Err(Failure::new("profile_mismatch", "the embedded profile has no single team")),
    };
    let expires = profile.get("ExpirationDate").and_then(|v| v.as_date()).ok_or_else(|| bad("the embedded profile has no expiry"))?;
    if std::time::SystemTime::from(expires) <= now {
        return Err(Failure::new("profile_expired", "the embedded profile has expired"));
    }
    let entitled = profile.get("Entitlements").and_then(|v| v.as_dictionary()).and_then(|e| e.get("application-identifier")).and_then(|v| v.as_string());
    if entitled != Some(format!("{team}.{bundle}").as_str()) {
        return Err(Failure::new("profile_mismatch", "the embedded profile is for a different App ID"));
    }
    Ok(App {
        bundle,
        version: text("CFBundleShortVersionString").unwrap_or_default(),
        build: text("CFBundleVersion").ok_or_else(|| bad("missing CFBundleVersion"))?,
        team,
        expires: expires.to_xml_format(),
        extensions: Vec::new(),
    })
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use std::io::Write;

    pub const UDID: &str = "00008110-000000000000001E";

    pub fn macho(platform: u32, signed: bool) -> Vec<u8> {
        let mut cmds = Vec::new();
        for v in [0x32u32, 24, platform, 17 << 16, 0, 0] {
            cmds.extend_from_slice(&v.to_le_bytes());
        }
        if signed {
            for v in [0x1Du32, 16, 0, 0] {
                cmds.extend_from_slice(&v.to_le_bytes());
            }
        }
        let mut out = Vec::new();
        for v in [0xFEED_FACFu32, CPU_ARM64, 0, 2, 1 + signed as u32, cmds.len() as u32, 0, 0] {
            out.extend_from_slice(&v.to_le_bytes());
        }
        out.extend(cmds);
        out
    }

    pub fn info(overrides: &[(&str, plist::Value)]) -> Vec<u8> {
        let mut dict = plist::Dictionary::new();
        dict.insert("CFBundleIdentifier".into(), "app.zagstore.tvos.ABCDE12345.fixture".into());
        dict.insert("CFBundleExecutable".into(), "App".into());
        dict.insert("CFBundleVersion".into(), "1".into());
        dict.insert("CFBundleShortVersionString".into(), "1.0".into());
        dict.insert("CFBundleSupportedPlatforms".into(), plist::Value::Array(vec!["AppleTVOS".into()]));
        dict.insert("UIDeviceFamily".into(), plist::Value::Array(vec![3u64.into()]));
        dict.insert("DTPlatformName".into(), "appletvos".into());
        dict.insert("MinimumOSVersion".into(), "17.0".into());
        for (k, v) in overrides {
            dict.insert((*k).into(), v.clone());
        }
        let mut out = Vec::new();
        plist::Value::Dictionary(dict).to_writer_binary(&mut out).unwrap();
        out
    }

    pub fn profile(platform: &str, device: &str, days: i64, app_id: &str) -> Vec<u8> {
        let expiry = std::time::SystemTime::now() + std::time::Duration::from_secs((days.max(0) as u64) * 86_400) - std::time::Duration::from_secs(if days < 0 { 86_400 } else { 0 });
        let mut entitlements = plist::Dictionary::new();
        entitlements.insert("application-identifier".into(), app_id.into());
        let mut dict = plist::Dictionary::new();
        dict.insert("Platform".into(), plist::Value::Array(vec![platform.into()]));
        dict.insert("ProvisionedDevices".into(), plist::Value::Array(vec![device.into()]));
        dict.insert("TeamIdentifier".into(), plist::Value::Array(vec!["ABCDE12345".into()]));
        dict.insert("ExpirationDate".into(), plist::Value::Date(expiry.into()));
        dict.insert("Entitlements".into(), plist::Value::Dictionary(entitlements));
        let mut xml = Vec::new();
        plist::Value::Dictionary(dict).to_writer_xml(&mut xml).unwrap();
        // A stand-in CMS envelope around the XML, as in a real profile.
        let mut cms = vec![0x30, 0x80, 0x06, 0x09];
        cms.extend(xml);
        cms.extend([0x00, 0x00]);
        cms
    }

    /// A stored-entry zip, as `zip -0` would write it.
    pub fn zip(files: &[(&str, Vec<u8>)]) -> Vec<u8> {
        let mut out = Vec::new();
        let mut central = Vec::new();
        for (name, data) in files {
            let mut crc = flate2::Crc::new();
            crc.update(data);
            let offset = out.len() as u32;
            let (method, body) = if data.len() > 64 {
                let mut e = flate2::write::DeflateEncoder::new(Vec::new(), flate2::Compression::default());
                e.write_all(data).unwrap();
                (8u16, e.finish().unwrap())
            } else {
                (0u16, data.clone())
            };
            let header = |sig: u32, central: bool| {
                let mut h = Vec::new();
                h.extend(sig.to_le_bytes());
                if central {
                    h.extend(20u16.to_le_bytes());
                }
                h.extend(20u16.to_le_bytes());
                h.extend(0u16.to_le_bytes());
                h.extend(method.to_le_bytes());
                h.extend([0u8; 4]);
                h.extend(crc.sum().to_le_bytes());
                h.extend((body.len() as u32).to_le_bytes());
                h.extend((data.len() as u32).to_le_bytes());
                h.extend((name.len() as u16).to_le_bytes());
                h.extend(0u16.to_le_bytes());
                if central {
                    // comment length, disk, internal and external attributes
                    h.extend([0u8; 10]);
                    h.extend(offset.to_le_bytes());
                }
                h.extend(name.as_bytes());
                h
            };
            out.extend(header(0x0403_4B50, false));
            out.extend(&body);
            central.extend(header(0x0201_4B50, true));
        }
        let start = out.len() as u32;
        out.extend(&central);
        out.extend(0x0605_4B50u32.to_le_bytes());
        out.extend([0u8; 4]);
        out.extend((files.len() as u16).to_le_bytes());
        out.extend((files.len() as u16).to_le_bytes());
        out.extend((central.len() as u32).to_le_bytes());
        out.extend(start.to_le_bytes());
        out.extend(0u16.to_le_bytes());
        out
    }

    pub fn signed_ipa(info: Vec<u8>, binary: Vec<u8>, profile: Vec<u8>) -> Vec<u8> {
        zip(&[
            ("Payload/App.app/Info.plist", info),
            ("Payload/App.app/App", binary),
            ("Payload/App.app/_CodeSignature/CodeResources", b"<plist/>".to_vec()),
            ("Payload/App.app/embedded.mobileprovision", profile),
        ])
    }

    fn good_profile() -> Vec<u8> {
        profile("tvOS", "00008110-000000000000001e", 6, "ABCDE12345.app.zagstore.tvos.ABCDE12345.fixture")
    }

    fn check(ipa: &[u8]) -> Result<App, Failure> {
        validate(ipa, UDID, "26.1", std::time::SystemTime::now())
    }

    #[test]
    fn a_signed_tvos_ipa_for_this_device_passes() {
        let app = check(&signed_ipa(info(&[]), macho(3, true), good_profile())).unwrap();
        assert_eq!(app.bundle, "app.zagstore.tvos.ABCDE12345.fixture");
        assert_eq!(app.team, "ABCDE12345");
        assert_eq!(app.build, "1");
    }

    #[test]
    fn ios_apps_and_binaries_are_refused() {
        let ios = info(&[("CFBundleSupportedPlatforms", plist::Value::Array(vec!["iPhoneOS".into()]))]);
        assert_eq!(check(&signed_ipa(ios, macho(2, true), good_profile())).unwrap_err().code, "not_tvos_app");
        let family = info(&[("UIDeviceFamily", plist::Value::Array(vec![1u64.into(), 3u64.into()]))]);
        assert_eq!(check(&signed_ipa(family, macho(3, true), good_profile())).unwrap_err().code, "not_tvos_app");
        assert_eq!(check(&signed_ipa(info(&[]), macho(2, true), good_profile())).unwrap_err().code, "not_tvos_app");
        assert_eq!(check(&signed_ipa(info(&[]), macho(8, true), good_profile())).unwrap_err().code, "not_tvos_app");
    }

    #[test]
    fn signature_os_and_profile_are_bound_to_this_device() {
        assert_eq!(check(&signed_ipa(info(&[]), macho(3, false), good_profile())).unwrap_err().code, "invalid_ipa");
        let newer = info(&[("MinimumOSVersion", "27.0".into())]);
        assert_eq!(check(&signed_ipa(newer, macho(3, true), good_profile())).unwrap_err().code, "os_too_old");
        let app_id = "ABCDE12345.app.zagstore.tvos.ABCDE12345.fixture";
        for (profile, code) in [
            (profile("iOS", UDID, 6, app_id), "profile_mismatch"),
            (profile("tvOS", "00008110-0000000000000099", 6, app_id), "profile_mismatch"),
            (profile("tvOS", UDID, -1, app_id), "profile_expired"),
            (profile("tvOS", UDID, 6, "ABCDE12345.other"), "profile_mismatch"),
        ] {
            assert_eq!(check(&signed_ipa(info(&[]), macho(3, true), profile)).unwrap_err().code, code);
        }
    }

    #[test]
    fn archive_tampering_and_layout_are_checked() {
        let mut ipa = signed_ipa(info(&[]), macho(3, true), good_profile());
        let at = ipa.windows(8).position(|w| w == b"<plist/>").unwrap();
        ipa[at + 1] = b'x';
        assert_eq!(check(&ipa).unwrap_err().code, "invalid_ipa");
        assert!(Zip::open(b"not a zip").is_err());
        let nested = zip(&[
            ("Payload/App.app/Info.plist", info(&[])),
            ("Payload/App.app/Watch/Nested.app/Info.plist", info(&[])),
        ]);
        assert!(check(&nested).unwrap_err().message.contains("nested"));
        assert!(Zip::open(&zip(&[("../evil", vec![1])])).is_err());
        assert!(Zip::open(&zip(&[("a", vec![1]), ("A", vec![2])])).is_err());
    }

    /// Parses the real fixture IPA written by /usr/bin/zip, when provided:
    /// `ZAG_TVOS_FIXTURE_IPA=… cargo test`. It is unsigned, so validation must
    /// get through the archive, Info.plist and Mach-O and stop at the signature.
    #[test]
    fn real_fixture_archive_parses_when_provided() {
        let Some(path) = std::env::var_os("ZAG_TVOS_FIXTURE_IPA") else { return };
        let failure = check(&std::fs::read(path).unwrap()).unwrap_err();
        assert_eq!((failure.code, failure.message.as_str()), ("invalid_ipa", "ZagTVFixture is not signed"));
    }

    const ROOT_ID: &str = "app.zagstore.tvos.ABCDE12345.fixture";
    const CHILD_ID: &str = "app.zagstore.tvos.ABCDE12345.fixture.topshelf";

    fn extended_files(child_id: &str, child_info: &[(&str, plist::Value)], child_binary: Vec<u8>, child_profile: Vec<u8>) -> Vec<(&'static str, Vec<u8>)> {
        let mut overrides = vec![("CFBundleIdentifier", child_id.into())];
        overrides.extend_from_slice(child_info);
        vec![
            ("Payload/App.app/Info.plist", info(&[])),
            ("Payload/App.app/App", macho(3, true)),
            ("Payload/App.app/_CodeSignature/CodeResources", b"<plist/>".to_vec()),
            ("Payload/App.app/embedded.mobileprovision", good_profile()),
            ("Payload/App.app/PlugIns/Top.appex/Info.plist", info(&overrides)),
            ("Payload/App.app/PlugIns/Top.appex/App", child_binary),
            ("Payload/App.app/PlugIns/Top.appex/_CodeSignature/CodeResources", b"<plist/>".to_vec()),
            ("Payload/App.app/PlugIns/Top.appex/embedded.mobileprovision", child_profile),
        ]
    }

    fn child_profile() -> Vec<u8> {
        profile("tvOS", UDID, 6, &format!("ABCDE12345.{CHILD_ID}"))
    }

    #[test]
    fn extension_and_main_with_separate_profiles_pass() {
        let files = extended_files(CHILD_ID, &[], macho(3, true), child_profile());
        let app = check(&zip(&files)).unwrap();
        assert_eq!(app.bundle, ROOT_ID);
        assert_eq!(app.extensions, vec![CHILD_ID.to_owned()]);
    }

    #[test]
    fn extension_wrong_platform_unsigned_and_minimum_are_refused() {
        for (binary, code) in [(macho(2, true), "not_tvos_app"), (macho(3, false), "invalid_ipa")] {
            assert_eq!(check(&zip(&extended_files(CHILD_ID, &[], binary, child_profile()))).unwrap_err().code, code);
        }
        let newer = [("MinimumOSVersion", "27.0".into())];
        assert_eq!(check(&zip(&extended_files(CHILD_ID, &newer, macho(3, true), child_profile()))).unwrap_err().code, "os_too_old");
    }

    #[test]
    fn extension_profile_must_cover_exact_child_and_device() {
        let qualified = format!("ABCDE12345.{CHILD_ID}");
        for (p, code) in [(good_profile(), "profile_mismatch"),
            (profile("tvOS", "wrong", 6, &qualified), "profile_mismatch"),
            (profile("iOS", UDID, 6, &qualified), "profile_mismatch"),
            (profile("tvOS", UDID, -1, &qualified), "profile_expired")] {
            assert_eq!(check(&zip(&extended_files(CHILD_ID, &[], macho(3, true), p))).unwrap_err().code, code);
        }
    }

    #[test]
    fn extension_profile_must_belong_to_root_team() {
        let mut foreign = child_profile();
        // Change only the TeamIdentifier and application-identifier prefix;
        // the child bundle ID itself must still be the original child ID.
        let needle = b"ABCDE12345";
        let positions: Vec<usize> = foreign.windows(needle.len()).enumerate()
            .filter_map(|(i, bytes)| (bytes == needle).then_some(i)).collect();
        assert_eq!(positions.len(), 3);
        // TeamIdentifier and the application-identifier prefix are the two
        // occurrences not immediately preceded by the bundle namespace.
        for i in positions {
            if i >= b"app.zagstore.tvos.".len() && &foreign[i-b"app.zagstore.tvos.".len()..i] == b"app.zagstore.tvos." { continue; }
            foreign[i..i+needle.len()].copy_from_slice(b"ZZZZZ99999");
        }
        assert_eq!(check(&zip(&extended_files(CHILD_ID, &[], macho(3, true), foreign))).unwrap_err().message,
                   "extension profile belongs to a different team");
    }

    #[test]
    fn unrelated_extension_and_nested_extension_are_refused() {
        let unrelated = "com.unrelated.extension";
        let files = extended_files(unrelated, &[], macho(3, true), profile("tvOS", UDID, 6, &format!("ABCDE12345.{unrelated}")));
        assert!(check(&zip(&files)).unwrap_err().message.contains("extension bundle identifier"));
        let mut files = extended_files(CHILD_ID, &[], macho(3, true), child_profile());
        files.push(("Payload/App.app/PlugIns/Top.appex/PlugIns/Nested.appex/Info.plist", info(&[])));
        assert!(check(&zip(&files)).unwrap_err().message.contains("nested"));
    }

    #[test]
    fn each_extension_requires_its_own_metadata_executable_resources_and_profile() {
        for index in 4..8 {
            let mut files = extended_files(CHILD_ID, &[], macho(3, true), child_profile());
            files.remove(index);
            assert!(check(&zip(&files)).is_err());
        }
    }

    #[test]
    fn repeated_extension_identifier_is_refused() {
        let mut files = extended_files(CHILD_ID, &[], macho(3, true), child_profile());
        let duplicate_names = ["Payload/App.app/PlugIns/Other.appex/Info.plist", "Payload/App.app/PlugIns/Other.appex/App", "Payload/App.app/PlugIns/Other.appex/_CodeSignature/CodeResources", "Payload/App.app/PlugIns/Other.appex/embedded.mobileprovision"];
        for (index, name) in duplicate_names.into_iter().enumerate() {
            let value = files[index + 4].1.clone();
            files.push((name, value));
        }
        assert!(check(&zip(&files)).unwrap_err().message.contains("duplicate extension"));
    }

    #[test]
    fn versions_parse_strictly() {
        assert_eq!(parse_version("26.1"), Some((26, 1, 0)));
        assert_eq!(parse_version("17"), Some((17, 0, 0)));
        assert_eq!(parse_version("1.2.3.4"), None);
        assert_eq!(parse_version("26..1"), None);
        assert_eq!(parse_version("x"), None);
    }
}
