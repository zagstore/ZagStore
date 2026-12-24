mod transfer;
mod installation;
mod inventory;
mod preflight;
mod app_container;
mod pairing_transaction;
#[cfg(windows)]
mod windows_pairing_store;
#[cfg(windows)]
mod windows_device_trust;
#[cfg(windows)]
mod windows_direct;
#[cfg(windows)]
mod windows_native_discovery;
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
mod staged_pair;
use idevice::{IdeviceService, lockdown::LockdownClient, provider::{IdeviceProvider, UsbmuxdProvider}, usbmuxd::{Connection, UsbmuxdAddr}, installation_proxy::InstallationProxyClient, amfi::AmfiClient};
use serde_json::json;
use std::time::Duration;


// Windows authenticates the device certificate and handshake signatures before
// accepting any privileged lockdown response. macOS preserves its existing
// connection behavior.
async fn trusted_lockdown(provider: &UsbmuxdProvider, pairing: &idevice::pairing_file::PairingFile)
    -> Result<LockdownClient, idevice::IdeviceError>
{
    #[cfg(windows)]
    { windows_device_trust::open_lockdown(provider, pairing).await }
    #[cfg(not(windows))]
    {
        let mut lockdown = LockdownClient::connect(provider).await?;
        lockdown.start_session(pairing).await?;
        Ok(lockdown)
    }
}

async fn connect_service<S: IdeviceService>(provider: &UsbmuxdProvider, transport: &str) -> Result<S, idevice::IdeviceError> {
    #[cfg(windows)]
    { windows_device_trust::connect_service(provider, transport).await }
    #[cfg(not(windows))]
    { let _ = transport; S::connect(provider).await }
}


// ZAG_DIRECT_WIFI_INTEGRATION_V1
pub(crate) enum ActiveProvider<'a> {
    Mux(&'a UsbmuxdProvider, &'a str),
    #[cfg(windows)]
    Direct(&'a windows_direct::Session),
}
impl ActiveProvider<'_> {
    pub(crate) async fn service<S: IdeviceService>(&self) -> Result<S, idevice::IdeviceError> {
        match self {
            Self::Mux(provider, transport) => connect_service::<S>(provider, transport).await,
            #[cfg(windows)]
            Self::Direct(session) => session.service::<S>().await,
        }
    }
}
fn valid_target_transport(transport: &str) -> bool {
    if matches!(transport, "usb" | "network") { return true; }
    #[cfg(windows)]
    { windows_direct::target_ip(transport).is_some() }
    #[cfg(not(windows))]
    { false }
}

fn diagnostic(code: &str) -> serde_json::Value {
    json!({"transport":"system-usbmuxd","trust_verified":false,"diagnostic":code})
}

// Explicit target is immutable for one installer operation. Legacy CLI stays sole-USB.
type Target<'a> = Option<(&'a str, &'a str)>;

fn connection_kind(connection: &Connection) -> Option<&'static str> {
    match connection {
        Connection::Usb => Some("usb"),
        Connection::Network(_) => Some("network"),
        _ => None,
    }
}

fn matches_target(udid: &str, connection: Option<&str>, target: Target<'_>) -> bool {
    match target {
        None => connection == Some("usb"),
        Some((id, transport)) => udid.eq_ignore_ascii_case(id)
            && connection == Some(transport),
    }
}

fn supported_mobile_device(class: Option<&str>, product: Option<&str>) -> bool {
    match (class, product) {
        (Some("iPhone"), Some(model)) => model.starts_with("iPhone"),
        (Some("iPad"), Some(model)) => model.starts_with("iPad"),
        _ => false,
    }
}

async fn verify_mobile_device(lockdown: &mut LockdownClient) -> Result<(), Box<dyn std::error::Error>> {
    let class = lockdown.get_value(Some("DeviceClass"), None).await?;
    let product = lockdown.get_value(Some("ProductType"), None).await?;
    if !supported_mobile_device(class.as_string(), product.as_string()) {
        return Err("Expected a supported iPhone or iPad".into());
    }
    Ok(())
}

#[cfg(test)]
#[test]
fn mobile_device_class_must_match_product() {
    assert!(supported_mobile_device(Some("iPhone"), Some("iPhone16,2")));
    assert!(supported_mobile_device(Some("iPad"), Some("iPad6,7")));
    assert!(!supported_mobile_device(Some("iPhone"), Some("iPad6,7")));
    assert!(!supported_mobile_device(Some("iPad"), Some("iPhone16,2")));
    assert!(!supported_mobile_device(Some("AppleTV"), Some("AppleTV11,1")));
    assert!(!supported_mobile_device(None, Some("iPad6,7")));
}

// Query the authenticated Lockdown domain first: the AMFI service may
// be unavailable over network transport. Never interpret absence as enabled.
async fn developer_mode_status(lockdown: &mut LockdownClient, provider: &UsbmuxdProvider, transport: &str) -> Option<bool> {
    if let Ok(value) = lockdown.get_value(Some("DeveloperModeStatus"), Some("com.apple.security.mac.amfi")).await {
        if let Some(enabled) = value.as_boolean() {
            return Some(enabled);
        }
    }
    match connect_service::<AmfiClient>(provider, transport).await {
        Ok(mut amfi) => amfi.get_developer_mode_status().await.ok(),
        Err(_) => None,
    }
}

// Installation Proxy evidence is not proof of an Apple ID, certificate,
// profile expiry or renewal eligibility. Only report an exact bundle-bound
// application identifier when the team entitlement independently agrees.
fn reported_cdhash(info: &plist::Dictionary) -> Option<String> {
    match info.get("CDHash")? {
        plist::Value::Data(bytes) if bytes.len() == 20 =>
            Some(bytes.iter().map(|byte| format!("{byte:02x}")).collect::<Vec<_>>().join("")),
        plist::Value::String(value) if value.len() == 40 && value.bytes().all(|b| b.is_ascii_hexdigit()) =>
            Some(value.to_ascii_lowercase()),
        _ => None,
    }
}

fn reported_signing_team(bundle: &str, info: &plist::Dictionary) -> Option<String> {
    let entitlements = info.get("Entitlements")?.as_dictionary()?;
    let team = entitlements.get("com.apple.developer.team-identifier")?.as_string()?;
    if team.len() != 10 || !team.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()) {
        return None;
    }
    let app = entitlements.get("application-identifier")?.as_string()?;
    let (prefix, suffix) = app.split_once('.')?;
    if prefix != team || suffix != bundle { return None; }
    Some(team.to_owned())
}

#[cfg(test)]
mod signing_metadata_tests {
    use super::reported_signing_team;
    use plist::{Dictionary, Value};
    fn entry(team: &str, app: &str) -> Dictionary {
        let mut entitlements = Dictionary::new();
        entitlements.insert("com.apple.developer.team-identifier".into(), Value::String(team.into()));
        entitlements.insert("application-identifier".into(), Value::String(app.into()));
        let mut info = Dictionary::new();
        info.insert("Entitlements".into(), Value::Dictionary(entitlements));
        info
    }
    #[test]
    fn requires_consistent_exact_bundle_entitlements() {
        assert_eq!(reported_signing_team("app.example", &entry("ABCDEFGHIJ", "ABCDEFGHIJ.app.example")).as_deref(), Some("ABCDEFGHIJ"));
        assert!(reported_signing_team("app.example", &entry("ABCDEFGHIJ", "1234567890.app.example")).is_none());
        assert!(reported_signing_team("app.example", &entry("ABCDEFGHIJ", "ABCDEFGHIJ.app.other")).is_none());
        assert!(reported_signing_team("app.example", &entry("ABCDEFGHIJ", "ABCDEFGHIJ.*")).is_none());
        assert!(reported_signing_team("app.example", &entry("abcdefghij", "abcdefghij.app.example")).is_none());
        assert!(reported_signing_team("app.example", &Dictionary::new()).is_none());
    }
}

async fn inspect(mode: &str, team: Option<&str>, target: Target<'_>) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    #[cfg(windows)]
    if let Some((id, transport)) = target {
        if windows_direct::target_ip(transport).is_some() {
            let (session, heartbeat) = windows_direct::Session::open(id, transport).await?;
            return windows_direct::with_heartbeat(heartbeat, async {
                let result = session.status(transport).await?;
                let active = ActiveProvider::Direct(&session);
                inspect_services(mode, team, id, result, &active).await
            }).await;
        }
    }
    let addr = UsbmuxdAddr::default();
    let mut mux = addr.connect(1).await?;
    let devices: Vec<_> = mux.get_devices().await?.into_iter()
        .filter(|d| matches_target(&d.udid, connection_kind(&d.connection_type), target)).collect();
    if devices.len() != 1 {
        if mode == "status" {
            return Ok(diagnostic(if devices.is_empty() { "no_device" } else { "multiple_devices" }));
        }
        return Err("Exactly one matching device required".into());
    }
    let d = &devices[0];
    let transport = connection_kind(&d.connection_type).ok_or("Unknown device connection")?;
    let provider = UsbmuxdProvider { addr, tag: 2, udid: d.udid.clone(), device_id: d.device_id, label: "Zag Loader".into() };
    let pairing = match provider.get_pairing_file().await {
        Ok(value) => value,
        Err(_) if mode == "status" => return Ok(diagnostic("pairing_unavailable")),
        Err(err) => return Err(err.into()),
    };
    #[cfg(windows)]
    let mut lockdown = match trusted_lockdown(&provider, &pairing).await {
        Ok(value) => value,
        Err(_) if mode == "status" => return Ok(diagnostic("session_failed")),
        Err(err) => return Err(err.into()),
    };
    #[cfg(not(windows))]
    let mut lockdown = match LockdownClient::connect(&provider).await {
        Ok(value) => value,
        Err(_) if mode == "status" => return Ok(diagnostic("connection_failed")),
        Err(err) => return Err(err.into()),
    };
    #[cfg(not(windows))]
    if let Err(err) = lockdown.start_session(&pairing).await {
        if mode == "status" { return Ok(diagnostic("session_failed")); }
        return Err(err.into());
    }
    #[cfg(windows)]
    if !lockdown.get_value(Some("UniqueDeviceID"), None).await?.as_string()
        .is_some_and(|id| id.eq_ignore_ascii_case(&provider.udid)) {
        return Err(pairing_transaction::IDENTITY_MISMATCH.into());
    }
    let mut info = serde_json::Map::new();
    for key in ["DeviceName", "ProductType", "ProductVersion", "DeviceClass"] {
        let value = lockdown.get_value(Some(key), None).await?;
        let value = value.as_string().ok_or("Unexpected device metadata")?;
        info.insert(key.into(), json!(value));
    }
    if !supported_mobile_device(info.get("DeviceClass").and_then(|v| v.as_str()),
                                info.get("ProductType").and_then(|v| v.as_str())) {
        if mode == "status" { return Ok(diagnostic("unsupported_device")); }
        return Err("Expected a supported iPhone or iPad".into());
    }
    let developer_mode = developer_mode_status(&mut lockdown, &provider, transport).await;
    let mut result = json!({"transport":"system-usbmuxd","trust_verified":true,
        "developer_mode":developer_mode,"udid":d.udid,"device":info,
        "connection":transport});
    let active = ActiveProvider::Mux(&provider, transport);
    inspect_services(mode, team, &d.udid, result, &active).await
}

async fn inspect_services(mode: &str, team: Option<&str>, udid: &str,
    mut result: serde_json::Value, active: &ActiveProvider<'_>) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    // Lightweight authenticated status for the GUI poller. No app enumeration.
    if mode == "status" { return Ok(result); }
    // Local GUI pipe only. Do not print profile details to diagnostic logs.
    // CMS validation and metadata filtering are performed in the GUI before display.
    if mode == "device-profiles" {
        use base64::{Engine as _, engine::general_purpose::STANDARD};
        use idevice::misagent::MisagentClient;
        let mut client = active.service::<MisagentClient>().await?;
        let profiles = client.copy_all().await?;
        let mut size = 0usize;
        if profiles.len() > 256 { return Err("Oversized profile inventory".into()); }
        let mut encoded = Vec::new();
        for profile in profiles {
            size = size.checked_add(profile.len()).ok_or("Profile inventory overflow")?;
            if profile.is_empty() || profile.len() > 512 * 1024 || size > 1_200_000 {
                return Err("Oversized profile inventory".into());
            }
            encoded.push(STANDARD.encode(profile));
        }
        return Ok(json!({"udid":udid,"profiles":encoded}));
    }
    let mut proxy = active.service::<InstallationProxyClient>().await?;
    if mode == "user-apps" {
        let apps = proxy.get_apps(Some("User"), None).await?;
        if apps.len() > 2000 { return Err("Oversized user app inventory".into()); }
        let mut rows = Vec::new();
        for (bundle, info) in apps {
            if bundle.is_empty() || bundle.len() > 255 || !bundle.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-' || b == b'_') { continue; }
            let Some(dict) = info.as_dictionary() else { continue; };
            let text = |key: &str, limit: usize| -> String {
                dict.get(key).and_then(plist::Value::as_string).unwrap_or("")
                    .chars().filter(|c| !c.is_control()).take(limit).collect()
            };
            let name = text("CFBundleDisplayName", 128);
            let name = if name.is_empty() { text("CFBundleName", 128) } else { name };
            rows.push(json!({"bundle":bundle,"name":name,
                "version":text("CFBundleShortVersionString", 64),"build":text("CFBundleVersion", 64),
                "reported_signing_team":reported_signing_team(&bundle, dict),
                "reported_cdhash":reported_cdhash(dict)}));
        }
        result = json!({"udid":udid,"apps":rows});
    } else if mode == "inspect" {
        // Keep the original low-cost inspection contract.
        let apps = proxy.get_apps(Some("User"), None).await?;
        result["user_app_count"] = json!(apps.len());
    } else if mode == "inventory-imported" {
        let bundle = team.ok_or("Missing imported destination")?;
        let entry = inventory::imported_lookup(&mut proxy, bundle).await?;
        let apps: Vec<_> = entry.into_iter().map(|app| json!({
            "bundleIdentifier":app.bundle, "version":app.version, "bundleVersion":app.build
        })).collect();
        result["targeted_checked"] = json!(true);
        result["targeted_apps"] = json!(apps);
        result["zag_apps"] = json!(apps);
    } else {
        let snapshot = inventory::inspect(&mut proxy, team).await?;
        result["user_app_count"] = json!(snapshot.user_count);
        let diagnostics = snapshot.as_json();
        result["zag_apps"] = diagnostics["zag_apps"].clone();
        result["inventory_sources"] = diagnostics["inventory_sources"].clone();
        result["inventory_note"] = diagnostics["inventory_note"].clone();
        result["legacy_app"] = diagnostics["legacy_app"].clone();
        result["targeted_apps"] = diagnostics["targeted_apps"].clone();
        result["targeted_checked"] = diagnostics["targeted_checked"].clone();
    }
    Ok(result)
}


/// Developer-only profile handoff. The frontend verifies Apple CMS, original
/// signing owner, certificate and entitlement grants. Recheck exact old bytes
/// on-device before writing and exact new bytes after writing. Never delete.
#[cfg(all(feature = "native-install-dev", not(windows)))]
async fn install_renewal_profiles(target: Target<'_>, input: &str) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    use idevice::misagent::MisagentClient;
    use sha2::{Digest, Sha256};
    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Component { identifier: String, cdhash: String, old_sha256: String, profile: String }
    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Plan { udid: String, team: String, components: Vec<Component> }
    let plan: Plan = serde_json::from_str(input)?;
    let (id, transport) = target.ok_or("Explicit device required")?;
    if !plan.udid.eq_ignore_ascii_case(id) || plan.components.is_empty() || plan.components.len() > 32 ||
        plan.team.len() != 10 || !plan.team.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()) {
        return Err("Invalid renewal target".into());
    }
    let addr = UsbmuxdAddr::default();
    let mut mux = addr.connect(1).await?;
    let rows: Vec<_> = mux.get_devices().await?.into_iter()
        .filter(|d| matches_target(&d.udid, connection_kind(&d.connection_type), Some((id, transport)))).collect();
    if rows.len() != 1 { return Err("Exactly one matching device required".into()); }
    let d = &rows[0];
    let provider = UsbmuxdProvider { addr, tag: 2, udid: d.udid.clone(), device_id: d.device_id, label: "zLoader renewal".into() };
    let mut proxy = connect_service::<InstallationProxyClient>(&provider, transport).await?;
    let inventory = proxy.get_apps(Some("User"), None).await?;
    let mut seen = std::collections::HashSet::new();
    let mut new_profiles = Vec::new();
    for component in &plan.components {
        if !seen.insert(&component.identifier) || component.old_sha256.len() != 64 ||
            !component.old_sha256.bytes().all(|b| b.is_ascii_hexdigit()) ||
            component.cdhash.len() != 40 || !component.cdhash.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("Invalid renewal component".into());
        }
        let info = inventory.get(&component.identifier).and_then(plist::Value::as_dictionary).ok_or("Component identity unavailable")?;
        if reported_signing_team(&component.identifier, info).as_deref() != Some(plan.team.as_str()) ||
            reported_cdhash(info).as_deref() != Some(component.cdhash.as_str()) {
            return Err("Installed component code identity changed or unavailable".into());
        }
        let profile = STANDARD.decode(&component.profile)?;
        if profile.is_empty() || profile.len() > 512 * 1024 { return Err("Invalid profile size".into()); }
        new_profiles.push(profile);
    }
    let mut client = connect_service::<MisagentClient>(&provider, transport).await?;
    let old = client.copy_all().await?;
    let old_hashes: std::collections::HashSet<String> = old.iter().map(|data| format!("{:x}", Sha256::digest(data))).collect();
    if !plan.components.iter().all(|component| old_hashes.contains(&component.old_sha256)) {
        return Err("Original profile evidence no longer present".into());
    }
    for profile in &new_profiles { client.install(profile.clone()).await?; }
    let current = client.copy_all().await?;
    if !new_profiles.iter().all(|profile| current.contains(profile)) {
        return Err("Profile installation readback not confirmed".into());
    }
    let mut proxy = connect_service::<InstallationProxyClient>(&provider, transport).await?;
    let inventory = proxy.get_apps(Some("User"), None).await?;
    for component in &plan.components {
        let info = inventory.get(&component.identifier).and_then(plist::Value::as_dictionary).ok_or("Component identity unavailable after handoff")?;
        if reported_signing_team(&component.identifier, info).as_deref() != Some(plan.team.as_str()) ||
            reported_cdhash(info).as_deref() != Some(component.cdhash.as_str()) {
            return Err("Component identity changed during handoff".into());
        }
    }
    Ok(json!({"udid":d.udid,"verified":true}))
}

/// Export only an existing pairing record for an explicitly selected and
/// authenticated device. No new pairing, unpairing, stdout secrets or overwrite.
async fn export_pairing(target: Target<'_>, destination: &std::path::Path) -> Result<(), Box<dyn std::error::Error>> {
    let (id, transport) = target.ok_or("Explicit device required")?;
    #[cfg(windows)]
    let _pairing_lock = lock_device_transaction(target, id, true)?;
    if !destination.is_absolute() || destination.extension().and_then(|v| v.to_str()) != Some("mobiledevicepairing") {
        return Err("Invalid pairing export destination".into());
    }
    let addr = UsbmuxdAddr::default();
    let mut mux = addr.connect(1).await?;
    let rows: Vec<_> = mux.get_devices().await?.into_iter()
        .filter(|d| matches_target(&d.udid, connection_kind(&d.connection_type), Some((id, transport)))).collect();
    if rows.len() != 1 { return Err("Exactly one matching device required".into()); }
    let d = &rows[0];
    require_no_pending_pairing_change(&d.udid)?;
    let provider = UsbmuxdProvider { addr, tag: 2, udid: d.udid.clone(), device_id: d.device_id, label: "zLoader pairing export".into() };
    let mut pairing = provider.get_pairing_file().await?;
    let _lockdown = trusted_lockdown(&provider, &pairing).await?;
    if pairing.udid.as_ref().is_some_and(|value| !value.eq_ignore_ascii_case(id)) {
        return Err("Pairing record identity mismatch".into());
    }
    pairing.udid = Some(d.udid.clone());
    let payload = pairing.serialize()?;
    if payload.is_empty() || payload.len() > 1024 * 1024 { return Err("Invalid pairing record".into()); }
    write_private_work_file(destination, &payload)?;
    Ok(())
}

fn write_private_work_file(path: &std::path::Path, bytes: &[u8]) -> std::io::Result<()> {
    #[cfg(windows)]
    { windows_pairing_store::write_owner_file(path, bytes) }
    #[cfg(not(windows))]
    {
        use std::{fs::OpenOptions, io::Write, os::unix::fs::OpenOptionsExt};
        let mut output = OpenOptions::new().write(true).create_new(true).mode(0o600).open(path)?;
        if let Err(error) = output.write_all(bytes).and_then(|_| output.sync_all()) {
            drop(output);
            let _ = std::fs::remove_file(path);
            return Err(error);
        }
        Ok(())
    }
}

fn read_pairing_file(source: &std::path::Path, id: &str) -> Result<idevice::pairing_file::PairingFile, Box<dyn std::error::Error>> {
    #[cfg(not(windows))]
    use std::io::Read;
    if !source.is_absolute() { return Err("Absolute file path required".into()); }
    #[cfg(windows)]
    let payload = windows_pairing_store::read_owner_input(source, 1024 * 1024)?;
    #[cfg(not(windows))]
    let payload = {
        let file = std::fs::File::open(source)?;
        if !file.metadata()?.is_file() { return Err("Expected regular file".into()); }
        let mut payload = Vec::new();
        file.take(1024 * 1024 + 1).read_to_end(&mut payload)?;
        payload
    };
    if payload.is_empty() || payload.len() > 1024 * 1024 { return Err("Invalid pairing file size".into()); }
    let pairing = idevice::pairing_file::PairingFile::from_bytes(&payload)?;
    if pairing.udid.as_ref().is_some_and(|value| !value.eq_ignore_ascii_case(id)) {
        return Err("Pairing record identity mismatch".into());
    }
    Ok(pairing)
}

async fn usb_pairing_target(target: Target<'_>) -> Result<UsbmuxdProvider, Box<dyn std::error::Error>> {
    let (id, transport) = target.ok_or("Explicit device required")?;
    if transport != "usb" { return Err("USB device required".into()); }
    let addr = UsbmuxdAddr::default();
    let mut mux = addr.connect(1).await?;
    let rows: Vec<_> = mux.get_devices().await?.into_iter()
        .filter(|d| matches_target(&d.udid, connection_kind(&d.connection_type), Some((id, transport)))).collect();
    if rows.len() != 1 { return Err("Exactly one matching USB device required".into()); }
    let d = &rows[0];
    Ok(UsbmuxdProvider { addr, tag: 2, udid: d.udid.clone(), device_id: d.device_id, label: "zLoader pairing".into() })
}

async fn verify_pairing_session(provider: &UsbmuxdProvider, pairing: &idevice::pairing_file::PairingFile) -> Result<(), Box<dyn std::error::Error>> {
    let mut lockdown = trusted_lockdown(provider, pairing).await?;
    let identity = lockdown.get_value(Some("UniqueDeviceID"), None).await?;
    if !identity.as_string().is_some_and(|value| value.eq_ignore_ascii_case(&provider.udid)) {
        return Err(pairing_transaction::IDENTITY_MISMATCH.into());
    }
    let _ = lockdown.stop_session().await;
    Ok(())
}

/// Validate first, without touching stored system pairing records.
async fn validate_pairing(target: Target<'_>, source: &std::path::Path) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    let provider = usb_pairing_target(target).await?;
    let pairing = read_pairing_file(source, &provider.udid)?;
    verify_pairing_session(&provider, &pairing).await?;
    Ok(json!({"validated":true,"udid":provider.udid}))
}

/// Controlled faults for physical-device validation (`ZAG_PAIRING_FAULT`, comma
/// separated). Compiled only into the test helper; packaged builds always say no.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
fn pairing_fault(point: &str) -> bool {
    #[cfg(all(feature = "pairing-fault-injection", not(windows)))]
    { std::env::var("ZAG_PAIRING_FAULT").is_ok_and(|v| v.split(',').any(|f| f == point)) }
    #[cfg(not(all(feature = "pairing-fault-injection", not(windows))))]
    { let _ = point; false }
}

/// Set once a candidate record has been handed to usbmuxd (for `stale:` faults).
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
static CANDIDATE_SAVED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Whether the device accepts the live record right now, without any test faults.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn live_session_verified(provider: &UsbmuxdProvider) -> bool {
    let Ok(mut mux) = UsbmuxdAddr::default().connect(1).await else { return false };
    let Ok(record) = mux.get_pair_record(&provider.udid).await else { return false };
    verify_pairing_session(provider, &record).await.is_ok()
}

/// What the device says about one record. Test faults: `unavailable`; `reject:ID`
/// (the device refuses this record); `stale:ID` (refuses it until a candidate is saved);
/// `reject-next` (the first probe in this process fails); `reject-after-save` (the
/// first probe after the candidate is saved fails).
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn probe_record(provider: &UsbmuxdProvider, record: &idevice::pairing_file::PairingFile) -> pairing_transaction::Probe {
    use pairing_transaction::{Probe, classify};
    #[cfg(all(feature = "pairing-fault-injection", not(windows)))]
    use pairing_transaction::identity;
    if record.udid.as_ref().is_some_and(|value| !value.eq_ignore_ascii_case(&provider.udid)) { return Probe::Rejected; }
    let probe = match verify_pairing_session(provider, record).await {
        Ok(()) => Probe::Verified,
        Err(error) => classify(error.as_ref()),
    };
    #[cfg(all(feature = "pairing-fault-injection", not(windows)))]
    {
        let id = identity(record);
        if pairing_fault("unavailable") { return Probe::Unavailable; }
        use std::sync::atomic::{AtomicBool, Ordering};
        static FIRST: AtomicBool = AtomicBool::new(true);
        static FIRST_AFTER_SAVE: AtomicBool = AtomicBool::new(true);
        let saved = CANDIDATE_SAVED.load(Ordering::SeqCst);
        if pairing_fault(&format!("reject:{id}"))
            || (pairing_fault(&format!("stale:{id}")) && !saved)
            || (pairing_fault("reject-next") && FIRST.swap(false, Ordering::SeqCst))
            || (pairing_fault("reject-after-save") && saved && FIRST_AFTER_SAVE.swap(false, Ordering::SeqCst)) {
            return Probe::Rejected;
        }
    }
    probe
}

/// The live usbmuxd record and what the device says about it. `Missing` only when
/// usbmuxd answers without a readable record; a lost connection is `Unavailable`.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn probe_system_pairing(provider: &UsbmuxdProvider) -> (pairing_transaction::Probe, Option<idevice::pairing_file::PairingFile>) {
    use pairing_transaction::Probe;
    let record = match UsbmuxdAddr::default().connect(1).await {
        Ok(mut mux) => match mux.get_pair_record(&provider.udid).await {
            Ok(record) => record,
            // No record, or one that does not parse (unusable and not restorable).
            Err(idevice::IdeviceError::UnexpectedResponse(_)) => return (Probe::Missing, None),
            Err(_) => return (Probe::Unavailable, None),
        },
        Err(_) => return (Probe::Unavailable, None),
    };
    (probe_record(provider, &record).await, Some(record))
}

/// Save only if the live record is still the one the decision was based on, so a
/// record Finder, Xcode or macOS wrote meanwhile is never overwritten. `Ok(false)`:
/// it changed; decide again. Test fault: `external-change` (the first check sees a change).
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn save_if_unchanged(provider: &UsbmuxdProvider, expected: Option<&str>, bytes: Vec<u8>) -> Result<bool, idevice::IdeviceError> {
    let mut mux = UsbmuxdAddr::default().connect(1).await?;
    let live = match mux.get_pair_record(&provider.udid).await {
        Ok(record) => Some(pairing_transaction::identity(&record)),
        Err(idevice::IdeviceError::UnexpectedResponse(_)) => None,
        Err(error) => return Err(error),
    };
    #[cfg(all(feature = "pairing-fault-injection", not(windows)))]
    {
        use std::sync::atomic::{AtomicBool, Ordering};
        static FIRST: AtomicBool = AtomicBool::new(true);
        if pairing_fault("external-change") && FIRST.swap(false, Ordering::SeqCst) { return Ok(false); }
    }
    if live.as_deref() != expected { return Ok(false); }
    mux.save_pair_record(&provider.udid, bytes).await?;
    Ok(true)
}

/// A working record still needs replacing when it lacks the escrow bag (the device
/// only sends it in the Pair reply; some services need it while locked), or when it
/// has the single-key layout of earlier zLoader pairings, which macOS MobileDevice
/// rejects so that Finder or Xcode pair again. macOS never shares the two keys.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
fn incomplete(record: Option<&idevice::pairing_file::PairingFile>) -> bool {
    record.is_some_and(|record| record.escrow_bag.as_ref().is_none_or(|bag| bag.is_empty())
        || record.root_private_key == record.host_private_key)
}

#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
fn sha256_hex(bytes: &[u8]) -> String {
    use sha2::Digest;
    sha2::Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

/// Resolve an interrupted or just-saved change for this device; see
/// pairing_transaction for the semantics. Returns None when nothing was pending.
/// Never deletes records; leaves the journal whenever the device cannot answer.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn resolve_pairing_transaction(provider: &UsbmuxdProvider, store: &pairing_transaction::Store, key: &str)
    -> Result<Option<&'static str>, Box<dyn std::error::Error>> {
    use pairing_transaction::{Examined, Probe, Step, after_restore, examine, identity, kept, outcome, plan};
    use pairing_transaction::after_refusal;
    let Some((journal, previous, candidate)) = store.pending(key)? else { return Ok(None) };
    // Each save re-checks the live record; if another app changed it, decide again.
    let mut attempts = 0;
    let result = loop {
        attempts += 1;
        if attempts > 3 { return Ok(Some(outcome::PENDING)); }
        let (live, record) = probe_system_pairing(provider).await;
        let live_id = record.as_ref().map(identity);
        let unchanged = |bytes: Vec<u8>| save_if_unchanged(provider, live_id.as_deref(), bytes);
        break match plan(&journal, live, live_id.as_deref()) {
            Step::Pending => return Ok(Some(outcome::PENDING)),
            Step::Done(result) => result,
            Step::ExamineCandidate => {
                let bytes = candidate.clone().ok_or("Pairing transaction candidate is missing")?;
                let mut file = idevice::pairing_file::PairingFile::from_bytes(&bytes)?;
                file.udid = Some(provider.udid.clone());
                if identity(&file) != journal.candidate { return Err("Pairing transaction candidate does not match".into()); }
                match examine(probe_record(provider, &file).await) {
                    Examined::Pending => return Ok(Some(outcome::PENDING)),
                    Examined::Forward => {
                        // The device trusts the new host: keep it, whatever the Mac had before.
                        match unchanged(bytes).await {
                            Ok(true) => {}
                            Ok(false) => continue,
                            Err(_) => return Ok(Some(outcome::PENDING)),
                        }
                        let (after, saved) = probe_system_pairing(provider).await;
                        if after != Probe::Verified || saved.as_ref().map(identity).as_deref() != Some(journal.candidate.as_str()) {
                            return Ok(Some(outcome::PENDING));
                        }
                        kept(&journal)
                    }
                    Examined::NotAccepted => {
                        // The device never trusted it: the Mac record goes back to how it was.
                        let (restore, result) = after_refusal(&journal, live_id.as_deref());
                        if restore {
                            match unchanged(previous.clone().ok_or("Pairing transaction backup is missing")?).await {
                                Ok(true) => {}
                                Ok(false) => continue,
                                Err(_) => return Ok(Some(outcome::PENDING)),
                            }
                        }
                        result
                    }
                }
            }
            Step::RestorePrevious => {
                // Always rewrite it: the device's answer below is what counts, not matching bytes.
                match unchanged(previous.clone().ok_or("Pairing transaction backup is missing")?).await {
                    Ok(true) => {}
                    Ok(false) => continue,
                    Err(_) => return Ok(Some(outcome::PENDING)),
                }
                let (after, restored) = probe_system_pairing(provider).await;
                if restored.as_ref().map(identity) != journal.previous { return Ok(Some(outcome::PENDING)); }
                match after_restore(after) {
                    outcome::PENDING => return Ok(Some(outcome::PENDING)),
                    result => result,
                }
            }
        };
    };
    store.finish(key)?;
    Ok(Some(result))
}

/// A pairing change in progress: the device lock is held and any earlier change resolved.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
struct Change {
    provider: UsbmuxdProvider,
    store: pairing_transaction::Store,
    key: String,
    _lock: pairing_transaction::Lock,
    recovered: Option<&'static str>,
    existing: Option<idevice::pairing_file::PairingFile>,
}

#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
impl Change {
    fn report(&self, status: &str) -> serde_json::Value {
        json!({"status":status,"udid":self.provider.udid,"recovered":self.recovered})
    }

    fn rejected(&self, reason: &str) -> serde_json::Value {
        json!({"status":"candidate_rejected","reason":reason,"udid":self.provider.udid,"recovered":self.recovered})
    }

    async fn finished(&self, result: Option<&'static str>) -> serde_json::Value {
        use pairing_transaction::outcome;
        let status = match result {
            // Saved and accepted, but not complete: never reported as trusted.
            Some(outcome::COMMITTED) if incomplete(probe_system_pairing(&self.provider).await.1.as_ref()) => "incomplete",
            Some(outcome::COMMITTED) => "trusted",
            Some(other) => other,
            None => outcome::PENDING,
        };
        let mut report = self.report(status);
        report["live_session_verified"] = json!(live_session_verified(&self.provider).await);
        report
    }

    /// A complete record the device still accepts is never replaced, and a check
    /// that cannot be completed (locked, disconnected) changes nothing.
    async fn start(target: Target<'_>) -> Result<Result<Change, serde_json::Value>, Box<dyn std::error::Error>> {
        use pairing_transaction::{Probe, Store, outcome};
        let provider = usb_pairing_target(target).await?;
        let store = Store::open_default()?;
        let key = Store::key(&provider.udid);
        let Ok(lock) = store.lock(&key) else { return Ok(Err(json!({"status":"busy","udid":provider.udid}))) };
        if pairing_fault("hold-lock") { tokio::time::sleep(Duration::from_secs(20)).await; }
        let recovered = resolve_pairing_transaction(&provider, &store, &key).await?;
        let mut change = Change { provider, store, key, _lock: lock, recovered, existing: None };
        if recovered == Some(outcome::PENDING) { return Ok(Err(change.report(outcome::PENDING))); }
        let (live, existing) = probe_system_pairing(&change.provider).await;
        match live {
            Probe::Verified if !incomplete(existing.as_ref()) => return Ok(Err(change.report("already_trusted"))),
            Probe::Unavailable => return Ok(Err(change.report("unavailable"))),
            Probe::Verified | Probe::Rejected | Probe::Missing => {}
        }
        change.existing = existing;
        Ok(Ok(change))
    }

    fn journal(&self, operation: pairing_transaction::Operation, state: pairing_transaction::State, candidate: String,
               candidate_bytes: Option<&[u8]>, previous: Option<&[u8]>) -> Result<pairing_transaction::Journal, Box<dyn std::error::Error>> {
        Ok(pairing_transaction::Journal {
            version: 1, operation, state, candidate,
            created: std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs(),
            candidate_sha256: candidate_bytes.map(sha256_hex),
            previous: self.existing.as_ref().map(pairing_transaction::identity),
            previous_sha256: previous.map(sha256_hex),
        })
    }
}

/// Pair Device. iOS replaces its trust for this Mac (same SystemBUID) when the
/// user taps Trust, so this recovers forward: the complete candidate is journalled
/// before the Pair request, and once the device accepts it, it is kept.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn pair_device(target: Target<'_>, host_id: &str) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    use pairing_transaction::{Operation, State, identity, outcome};
    use staged_pair::Answer;
    if host_id.len() != 36 || !host_id.bytes().enumerate().all(|(i,b)| if matches!(i,8|13|18|23) { b == b'-' } else { b.is_ascii_hexdigit() }) {
        return Err("Invalid host identifier".into());
    }
    let change = match Change::start(target).await? { Ok(change) => change, Err(report) => return Ok(report) };
    let udid = change.provider.udid.clone();
    let buid = UsbmuxdAddr::default().connect(1).await?.get_buid().await?;
    let mut lockdown = LockdownClient::connect(&change.provider).await?;
    let staged = staged_pair::stage(&mut lockdown, host_id, &buid, "zLoader pairing", "zLoader").await?;
    let early = staged_pair::record(&staged.record, None, &udid)?;
    let early_bytes = early.clone().serialize()?;
    let previous = change.existing.clone().map(|record| record.serialize()).transpose()?;
    let mut journal = change.journal(Operation::Pair, State::Requested, identity(&early), Some(&early_bytes), previous.as_deref())?;
    change.store.begin(&change.key, &journal, previous.as_deref(), Some(&early_bytes))?;
    if pairing_fault("exit-before-pair") { std::process::exit(70); }

    match staged_pair::send(&mut lockdown, &staged, Duration::from_secs(60)).await {
        Answer::Refused(reason) => {
            // The device answered and stored nothing; the Mac record was never touched.
            change.store.finish(&change.key)?;
            Ok(change.rejected(reason))
        }
        Answer::Uncertain(reason) => {
            // Possibly accepted: only the device can say, now or on the next operation.
            let result = resolve_pairing_transaction(&change.provider, &change.store, &change.key).await?;
            Ok(if result == Some(outcome::NOT_PAIRED) { change.rejected(reason) } else { change.finished(result).await })
        }
        Answer::Accepted(reply) => {
            if pairing_fault("exit-after-pair") { std::process::exit(71); }
            let escrow = reply.get("EscrowBag").and_then(plist::Value::as_data);
            let bytes = staged_pair::record(&staged.record, escrow, &udid)?.serialize()?;
            journal.state = State::Accepted;
            journal.candidate_sha256 = Some(sha256_hex(&bytes));
            change.store.advance(&change.key, &journal, &bytes)?;
            if pairing_fault("exit-after-accept") { std::process::exit(72); }
            // Skipped if another app replaced the record meanwhile; recovery then decides.
            let expected = journal.previous.clone();
            if !pairing_fault("save-fails") { let _ = save_if_unchanged(&change.provider, expected.as_deref(), bytes).await; }
            CANDIDATE_SAVED.store(true, std::sync::atomic::Ordering::SeqCst);
            if pairing_fault("exit-after-save") { std::process::exit(73); }
            if pairing_fault("stall-after-save") { tokio::time::sleep(Duration::from_secs(120)).await; }
            let result = resolve_pairing_transaction(&change.provider, &change.store, &change.key).await?;
            Ok(change.finished(result).await)
        }
    }
}

/// Import Mac Trust File. The device is not changed, so a candidate that is not
/// confirmed after saving is rolled back; the rollback counts only if the device
/// accepts the restored record.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn import_trust(target: Target<'_>, source: &std::path::Path) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    use pairing_transaction::{Operation, Probe, State, classify, identity};
    let change = match Change::start(target).await? { Ok(change) => change, Err(report) => return Ok(report) };
    let mut candidate = read_pairing_file(source, &change.provider.udid)?;
    candidate.udid = Some(change.provider.udid.clone());
    if let Err(error) = verify_pairing_session(&change.provider, &candidate).await {
        return Ok(change.rejected(if classify(error.as_ref()) == Probe::Rejected { "device-refused" } else { "device-unavailable" }));
    }
    // Recheck immediately before saving: a concurrent Finder trust flow must not be
    // replaced if it has succeeded, and the backup must be what is live now.
    let (live, current) = probe_system_pairing(&change.provider).await;
    match live {
        Probe::Verified if !incomplete(current.as_ref()) => return Ok(change.report("already_trusted")),
        Probe::Unavailable => return Ok(change.report("unavailable")),
        Probe::Verified | Probe::Rejected | Probe::Missing => {}
    }
    if current.as_ref().map(identity) != change.existing.as_ref().map(identity) { return Ok(change.report(pairing_transaction::outcome::EXTERNALLY_REPLACED)); }
    let payload = candidate.clone().serialize()?;
    if payload.is_empty() || payload.len() > 1024 * 1024 { return Err("Invalid pairing record size".into()); }
    let previous = current.map(|record| record.serialize()).transpose()?;
    let journal = change.journal(Operation::Import, State::Saving, identity(&candidate), None, previous.as_deref())?;
    change.store.begin(&change.key, &journal, previous.as_deref(), None)?;
    if pairing_fault("exit-before-save") { std::process::exit(70); }
    if !pairing_fault("save-fails") { let _ = save_if_unchanged(&change.provider, journal.previous.as_deref(), payload).await; }
    CANDIDATE_SAVED.store(true, std::sync::atomic::Ordering::SeqCst);
    if pairing_fault("exit-after-save") { std::process::exit(73); }
    if pairing_fault("stall-after-save") { tokio::time::sleep(Duration::from_secs(120)).await; }
    let result = resolve_pairing_transaction(&change.provider, &change.store, &change.key).await?;
    Ok(change.finished(result).await)
}

/// Read-only: would Pair Device replace anything? Lets the app warn first.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn pairing_check(target: Target<'_>) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    use pairing_transaction::{Probe, Store};
    let provider = usb_pairing_target(target).await?;
    if Store::open_default()?.pending(&Store::key(&provider.udid))?.is_some() {
        return Ok(json!({"status":"recovery_pending","udid":provider.udid}));
    }
    let (live, record) = probe_system_pairing(&provider).await;
    let status = match live {
        Probe::Verified if incomplete(record.as_ref()) => "incomplete",
        Probe::Verified => "already_trusted",
        Probe::Unavailable => "unavailable",
        Probe::Rejected | Probe::Missing => "replacement_required",
    };
    Ok(json!({"status":status,"udid":provider.udid}))
}

/// Resolve an interrupted Mac trust change, if one is journalled for this device.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn recover_pairing(target: Target<'_>) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    let (id, _) = target.ok_or("Explicit device required")?;
    let store = pairing_transaction::Store::open_default()?;
    let key = pairing_transaction::Store::key(id);
    if store.pending(&key)?.is_none() { return Ok(json!({"status":"none","udid":id})); }
    let provider = usb_pairing_target(target).await?;
    let Ok(_lock) = store.lock(&key) else { return Ok(json!({"status":"busy","udid":provider.udid})) };
    let outcome = resolve_pairing_transaction(&provider, &store, &key).await?;
    Ok(json!({"status": outcome.unwrap_or("none"), "udid": provider.udid,
              "live_session_verified": live_session_verified(&provider).await}))
}

/// Pairing operations that read the system record must not run while a Mac trust
/// change for the same device is unresolved.
fn require_no_pending_pairing_change(udid: &str) -> Result<(), Box<dyn std::error::Error>> {
    let store = pairing_transaction::Store::open_default()?;
    if store.pending(&pairing_transaction::Store::key(udid))?.is_some() {
        return Err("An interrupted computer trust change must be resolved first".into());
    }
    Ok(())
}

#[cfg(windows)]
fn lock_device_transaction(target: Target<'_>, expected: &str, wired_only: bool)
    -> Result<pairing_transaction::Lock, Box<dyn std::error::Error>> {
    let (udid, transport) = target.ok_or("Explicit device target required")?;
    if (wired_only && transport != "usb") || !udid.eq_ignore_ascii_case(expected) {
        return Err("Operation requires the original selected device and an eligible transport".into());
    }
    let store = pairing_transaction::Store::open_default()?;
    let key = pairing_transaction::Store::key(udid);
    let held = store.lock(&key)?;
    if store.pending(&key)?.is_some() {
        return Err("An interrupted pairing change must be resolved first".into());
    }
    Ok(held)
}

// Dedicated Zag Store identity: create a new trusted host without updating
// or deleting the system usbmuxd pairing record. Never fall back to exporting
// the existing Mac host. This command requires explicit user approval.
#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn prepare_zag_pairing(target: Target<'_>, destination: &std::path::Path,
    host_id: &str, buid: &str) -> Result<(), Box<dyn std::error::Error>> {
    fn uuid_like(value: &str) -> bool {
        value.len() == 36 && value.bytes().enumerate().all(|(i,b)|
            if matches!(i,8|13|18|23) { b == b'-' } else { b.is_ascii_hexdigit() })
    }
    if !destination.is_absolute() || destination.extension().and_then(|v| v.to_str()) != Some("mobiledevicepairing")
        || !uuid_like(host_id) || !uuid_like(buid) || host_id.eq_ignore_ascii_case(buid) {
        return Err("Invalid dedicated pairing request".into());
    }
    let provider = usb_pairing_target(target).await?;
    let store = pairing_transaction::Store::open_default()?;
    let _lock = store.lock(&pairing_transaction::Store::key(&provider.udid))?;
    require_no_pending_pairing_change(&provider.udid)?;
    let existing = provider.get_pairing_file().await?;
    verify_pairing_session(&provider, &existing).await?;
    let mut lockdown = trusted_lockdown(&provider, &existing).await?;
    verify_mobile_device(&mut lockdown).await?;
    let version = lockdown.get_value(Some("ProductVersion"), None).await?;
    let mut parts = version.as_string().ok_or("Missing OS version")?.split('.');
    if parts.next() != Some("16") || parts.next().and_then(|s| s.parse::<u32>().ok()).map_or(true, |minor| minor < 4) {
        return Err("Dedicated lockdown pairing is limited to iOS 16.4 or later in iOS 16".into());
    }
    lockdown.stop_session().await?;
    // Separate connection and independently generated host identifiers.
    let mut pairing_client = LockdownClient::connect(&provider).await?;
    if host_id.eq_ignore_ascii_case(&existing.host_id) || buid.eq_ignore_ascii_case(&existing.system_buid) {
        return Err("Dedicated identity must differ from the system pairing".into());
    }
    // This one-shot helper exits before the receiver acknowledges delivery.
    // Revocation would require the same candidate in a transaction-scoped worker
    // and a lockdown API that checks for an explicit success reply.
    let mut candidate = pairing_client.pair(host_id, buid.to_owned(), Some("Zag Store")).await?;
    candidate.udid = Some(provider.udid.clone());
    if candidate.host_id != host_id || candidate.system_buid != buid {
        return Err("Dedicated pairing identity mismatch".into());
    }
    verify_pairing_session(&provider, &candidate).await?;
    // Confirm the Mac's original trust still works before delivering anything.
    let original = provider.get_pairing_file().await?;
    if !original.host_id.eq_ignore_ascii_case(&existing.host_id)
        || !original.system_buid.eq_ignore_ascii_case(&existing.system_buid) {
        return Err("Original system pairing changed".into());
    }
    verify_pairing_session(&provider, &original).await?;
    let payload = candidate.serialize()?;
    if payload.is_empty() || payload.len() > 32_768 {
        return Err("Invalid dedicated pairing record size".into());
    }
    write_private_work_file(destination, &payload)?;
    Ok(())
}

/// Handle only the existing, explicitly requested encrypted signing-setup
/// transport. No app installation, arbitrary file path, or other bundle access.
async fn handoff_command(args: &[String], target: Target<'_>) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    use std::path::Path;
    #[cfg(not(windows))]
    use std::{fs, os::unix::fs::MetadataExt};
    use sha2::{Digest, Sha256};

    if args.len() != 6 || !matches!(args[0].as_str(), "handoff-read" | "handoff-write") {
        return Err("Expected handoff-read|handoff-write UDID BUNDLE REMOTE LOCAL".into());
    }
    let expected_udid = &args[1];
    let bundle = &args[2];
    let remote = &args[3];
    let local = Path::new(&args[4]);
    // The existing Python handoff workflow supplies this exact phrase only
    // after its user approval / on-device authenticated setup checks.
    if args[5] != format!("HANDOFF {}",bundle) {
        return Err("Missing exact signing handoff confirmation".into());
    }
    if !installation::is_personal_team_bundle(bundle) || !local.is_absolute() {
        return Err("Invalid signing destination or local file path".into());
    }
    let message = if args[0] == "handoff-read" {
        app_container::Message::from_read_path(remote)?
    } else {
        app_container::Message::from_write_path(remote)?
    };
    if message.is_pairing() && !matches!(target, Some((_, "usb"))) {
        return Err("Pairing handoff requires an explicit USB target".into());
    }
    let max_wire = message.max_wire();
    #[cfg(windows)]
    let _pairing_lock = lock_device_transaction(target, expected_udid, true)?;

    // The provider, pairing session and installed bundle are all bound to the
    // same explicitly selected device and transport (or legacy sole USB).
    let addr = UsbmuxdAddr::default();
    let mut mux = addr.connect(1).await?;
    let devices: Vec<_> = mux.get_devices().await?.into_iter()
        .filter(|d| matches_target(&d.udid, connection_kind(&d.connection_type), target)).collect();
    if devices.len() != 1 || !devices[0].udid.eq_ignore_ascii_case(expected_udid) {
        return Err("Signing handoff target is unavailable or ambiguous".into());
    }
    let dev = &devices[0];
    let transport = connection_kind(&dev.connection_type).ok_or("Unknown device connection")?;
    let provider = UsbmuxdProvider { addr, tag: 2, udid: dev.udid.clone(),
        device_id: dev.device_id, label: "Zag Loader handoff".into() };
    let pairing = provider.get_pairing_file().await?;
    let mut lockdown = trusted_lockdown(&provider, &pairing).await?;
    verify_mobile_device(&mut lockdown).await?;
    #[cfg(windows)]
    if !lockdown.get_value(Some("UniqueDeviceID"), None).await?.as_string()
        .is_some_and(|id| id.eq_ignore_ascii_case(&provider.udid)) {
        return Err(pairing_transaction::IDENTITY_MISMATCH.into());
    }
    if developer_mode_status(&mut lockdown, &provider, transport).await != Some(true) {
        return Err("Developer Mode is disabled".into());
    }
    let team = bundle.strip_prefix("app.zagstore.ios.").ok_or("Invalid team bundle")?;
    let mut proxy = connect_service::<InstallationProxyClient>(&provider, transport).await?;
    let matches = inventory::targeted_lookup(&mut proxy, team).await?;
    if !matches.contains_key(bundle) {
        return Err("The Personal Team copy is not verified as installed".into());
    }

    if args[0] == "handoff-read" {
        // Never print any request contents or verification material to stdout.
        let data = app_container::read_message(&provider, transport, bundle, remote).await?;
        write_private_work_file(local, &data)?;
        Ok(json!({"operation":"handoff-read","bundleIdentifier":bundle,
            "bytes":data.len(),"sha256":format!("{:x}",Sha256::digest(&data))}))
    } else {
        #[cfg(windows)]
        let data = windows_pairing_store::read_owner_input(local, max_wire)?;
        #[cfg(not(windows))]
        let data = {
            let meta = fs::symlink_metadata(local)?;
            if !meta.is_file() || meta.len() == 0 || meta.len() > max_wire as u64 ||
                meta.mode() & 0o077 != 0 {
                return Err("The encrypted handoff source must be a private regular file".into());
            }
            let data = fs::read(local)?;
            if data.len() != meta.len() as usize || data.is_empty() || data.len() > max_wire {
                return Err("Encrypted handoff file changed during read".into());
            }
            data
        };
        let digest = app_container::write_envelope(&provider, transport, bundle, remote, &data).await?;
        Ok(json!({"operation":"handoff-write","bundleIdentifier":bundle,
            "bytes":data.len(),"sha256":digest.iter().map(|b|format!("{b:02x}")).collect::<String>()}))
    }
}


#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
fn install_dev_confirmation(bundle: &str, udid: &str, upgrading: bool) -> String {
    let action = if upgrading { "UPGRADE" } else { "INSTALL" };
    format!("{action} {bundle} ON {udid}")
}

#[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
async fn install_developer(args: &[String], target: Target<'_>) -> Result<serde_json::Value, Box<dyn std::error::Error>> {
    // The caller must verify the strict signer result and Apple's IPA
    // signature, certificate, profile, exact device and signed release.
    // An arbitrary JSON plan is NOT cryptographic proof of authorization.
    if args.len() != 4 || args[0] != "install-signed-dev" {
        return Err("Expected install-signed-dev PLAN.json STAGING_TOKEN CONFIRMATION".into());
    }
    if !transfer::valid_token(&args[2]) {
        return Err("Invalid native installation staging token".into());
    }
    let plan = preflight::verify(std::path::Path::new(&args[1])).await?;
    if args[3] != install_dev_confirmation(&plan.bundle_identifier, &plan.device_udid, plan.previous.is_some()) {
        return Err("Exact interactive installation confirmation is required".into());
    }
    #[cfg(windows)]
    let _pairing_lock = lock_device_transaction(target, &plan.device_udid, false)?;
    let observed = if plan.schema == 2 {
        inspect("inventory-imported", Some(&plan.bundle_identifier), target).await?
    } else {
        let team = plan.bundle_identifier.strip_prefix("app.zagstore.ios.").ok_or("Invalid mapped Zag Store bundle")?;
        inspect("inventory", Some(team), target).await?
    };
    let _ = preflight::device_binding(&plan, &observed)?;
    let apps = observed["zag_apps"].as_array().ok_or("Native application inventory unavailable")?;
    let existing = apps.iter().find(|app|
        app["bundleIdentifier"].as_str() == Some(plan.bundle_identifier.as_str()));
    match (existing, &plan.previous) {
        (None, None) => (),
        (Some(app), Some(previous))
            if app["version"].as_str() == Some(previous.version.as_str())
            && app["bundleVersion"].as_str() == Some(previous.build.as_str()) => (),
        _ => return Err("Personal Team installation destination differs from signed plan".into()),
    }

    let hash_bytes = plan.ipa_sha256.as_bytes();
    let mut sha256 = [0u8;32];
    for (i, chunk) in hash_bytes.chunks_exact(2).enumerate() {
        // Use radix-16, not decimal, to match the validated SHA-256 hex.
        sha256[i] = u8::from_str_radix(std::str::from_utf8(chunk)?, 16)?;
    }
    let previous = plan.previous.as_ref().map(|old| installation::VersionStamp {
        version:old.version.clone(), build:old.build.clone()
    });
    let request = installation::AuthorizedInstall {
        ipa:std::path::Path::new(&plan.ipa_path),
        sha256, job_token:&args[2], bundle:&plan.bundle_identifier,
        expected:installation::VersionStamp {version:plan.version.clone(), build:plan.build.clone()},
        previous,
        // This is a developer-only trust assertion, NOT independently verified
        // release provenance. Do not enable this path in production.
        authorization_verified:true,
    };
    #[cfg(windows)]
    if let Some((id, transport)) = target {
        if windows_direct::target_ip(transport).is_some() {
            let (session, heartbeat) = tokio::time::timeout(Duration::from_secs(25), windows_direct::Session::open(id, transport)).await??;
            let result = windows_direct::with_heartbeat(heartbeat, async {
                let status = session.status(transport).await?;
                let _ = preflight::device_binding(&plan, &status)?;
                let active = ActiveProvider::Direct(&session);
                installation::install_authorized(&active, &request).await
            }).await?;
            return Ok(json!({"installed_bundle":plan.bundle_identifier,"version":result.version,
                "build":result.build,"mode":"native-install-dev","installed":true,"legacy_app_untouched":true}));
        }
    }
    // Reacquire the exact selected transport and pairing for the write-capable session;
    // installation::install_authorized independently checks destination
    // before and after staging as well as installed version/build readback.
    let addr = UsbmuxdAddr::default();
    let mut mux = addr.connect(1).await?;
    let devices: Vec<_> = mux.get_devices().await?.into_iter()
        .filter(|d| matches_target(&d.udid, connection_kind(&d.connection_type), target)).collect();
    if devices.len() != 1 || !devices[0].udid.eq_ignore_ascii_case(&plan.device_udid) {
        return Err("The original device and transport are no longer available".into());
    }
    let device = &devices[0];
    let transport = connection_kind(&device.connection_type).ok_or("Unknown device connection")?;
    let provider = UsbmuxdProvider {addr, tag:2, udid:device.udid.clone(),
        device_id:device.device_id, label:"Zag Loader native installation developer mode".into()};
    let pairing = provider.get_pairing_file().await?;
    let mut lockdown = trusted_lockdown(&provider, &pairing).await?;
    verify_mobile_device(&mut lockdown).await?;
    #[cfg(windows)]
    if !lockdown.get_value(Some("UniqueDeviceID"), None).await?.as_string()
        .is_some_and(|id| id.eq_ignore_ascii_case(&provider.udid)) {
        return Err(pairing_transaction::IDENTITY_MISMATCH.into());
    }
    if developer_mode_status(&mut lockdown, &provider, transport).await != Some(true) {
        return Err("Refusing to install without Developer Mode".into());
    }
    let active = ActiveProvider::Mux(&provider, transport);
    let result = installation::install_authorized(&active, &request).await?;
    Ok(json!({"installed_bundle":plan.bundle_identifier,"version":result.version,
        "build":result.build,"mode":"native-install-dev","installed":true,
        "legacy_app_untouched":true}))
}

#[cfg(all(test, any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows))))]
mod developer_install_gate_tests {
    use super::*;
    #[test]
    fn typed_confirmation_binds_exact_operation_bundle_and_device() {
        let bundle = "app.zagstore.ios.FTB8PRW638";
        let udid = "00000000-0000000000000000";
        assert_eq!(install_dev_confirmation(bundle, udid, false),
            format!("INSTALL {bundle} ON {udid}"));
        assert_eq!(install_dev_confirmation(bundle, udid, true),
            format!("UPGRADE {bundle} ON {udid}"));
        assert_ne!(install_dev_confirmation(bundle, udid, false),
            install_dev_confirmation(bundle, udid, true));
        assert_ne!(install_dev_confirmation(bundle, udid, false),
            install_dev_confirmation(bundle, "11111111-1111111111111111", false));
    }
}

fn group_transports(devices: impl IntoIterator<Item = (String, bool)>) -> Vec<serde_json::Value> {
    let mut grouped = std::collections::BTreeMap::<String, (bool, bool)>::new();
    for (udid, usb) in devices {
        let entry = grouped.entry(udid.to_ascii_lowercase()).or_default();
        if usb { entry.0 = true; } else { entry.1 = true; }
    }
    grouped.into_iter().map(|(udid, (usb, network))|
        json!({"udid":udid,"usb":usb,"network":network,
            "preferred_connection":if usb {"usb"} else {"network"}})).collect()
}

#[cfg(test)]
mod grouped_discovery_tests {
    use super::*;
    #[test]
    fn exact_binding_rejects_other_devices_and_transport_changes() {
        assert!(matches_target("ABC", Some("network"), Some(("abc", "network"))));
        assert!(!matches_target("ABC", Some("usb"), Some(("abc", "network"))));
        assert!(!matches_target("DEF", Some("network"), Some(("abc", "network"))));
        assert!(!matches_target("ABC", Some("network"), None));
        assert!(matches_target("ABC", Some("usb"), None));
        assert!(!matches_target("ABC", None, Some(("abc", "network"))));
        assert_eq!(connection_kind(&Connection::Unknown("other".into())), None);
    }
    #[test]
    fn merges_case_insensitive_identity_and_prefers_usb() {
        let rows = group_transports([("ABC".into(), false), ("abc".into(), true),
            ("ABC".into(), true), ("DEF".into(), false)]);
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0], json!({"udid":"abc","usb":true,"network":true,"preferred_connection":"usb"}));
        assert_eq!(rows[1], json!({"udid":"def","usb":false,"network":true,"preferred_connection":"network"}));
    }
}

#[tokio::main(flavor="current_thread")]
async fn main() {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let binding = if args.first().is_some_and(|s| s == "--target") {
        if args.len() < 4 || !valid_target_transport(&args[2])
            || !((args[1].len() == 40 && args[1].bytes().all(|b| b.is_ascii_hexdigit()))
                || (args[1].len() == 25 && args[1].as_bytes()[8] == b'-'
                    && args[1].bytes().enumerate().all(|(i,b)| i == 8 || b.is_ascii_hexdigit()))) {
            eprintln!("Invalid explicit device binding");
            std::process::exit(2);
        }
        let prefix: Vec<_> = args.drain(..3).collect();
        Some((prefix[1].clone(), prefix[2].clone()))
    } else { None };
    let target = binding.as_ref().map(|(id, transport)| (id.as_str(), transport.as_str()));
    // Read-only proof of direct transport using an existing pairing record.
    #[cfg(windows)]
    if args.len() == 3 && args[0] == "direct-wifi-probe" && target.is_none() {
        println!("{}", windows_direct::probe(&args[1], &args[2]).await);
        return;
    }
    #[cfg(windows)]
    if args.first().is_some_and(|s| s == "discover-direct") && binding.is_none() && args.len() <= 65 {
        let report = tokio::time::timeout(Duration::from_secs(30), windows_native_discovery::discover(&args[1..])).await
            .unwrap_or_else(|_| json!({"devices":[],"addresses":[],"diagnostic":"native_discovery_timeout"}));
        println!("{}", report); return;
    }
    #[cfg(all(windows, feature = "windows-native-install"))]
    if args.len() == 2 && args[0] == "enable-wifi-debugging" && args[1] == "ENABLE-WIFI-DEBUGGING" {
        if let Some((id,"usb")) = target {
            match tokio::time::timeout(Duration::from_secs(20), windows_native_discovery::enable_wifi(id)).await {
                Ok(Ok(report)) => { println!("{}",report); return; },
                _ => { eprintln!("Wi-Fi debugging configuration not confirmed"); std::process::exit(1); }
            }
        }
        eprintln!("Explicit USB target required"); std::process::exit(2);
    }
    // Explicit UI preparation only. The device owner enables Developer Mode
    // and confirms the restart on the device; this command never enables it.
    if args.len() == 1 && args[0] == "reveal-developer-mode" {
        let job = async {
            let (requested, transport) = target.ok_or("Explicit device target required")?;
            if transport != "usb" { return Err("Connect the selected device by USB".into()); }
            let addr = UsbmuxdAddr::default();
            let mut mux = addr.connect(1).await?;
            let devices = mux.get_devices().await?;
            let mut matches = devices.iter().filter(|d|
                matches_target(&d.udid, connection_kind(&d.connection_type), target));
            let d = matches.next().ok_or("Selected USB device not connected")?;
            if matches.next().is_some() { return Err("Ambiguous USB device".into()); }
            let provider = UsbmuxdProvider { addr, tag: 2, udid: d.udid.clone(),
                device_id: d.device_id, label: "Zag Loader Developer Mode preparation".into() };
            let pairing = provider.get_pairing_file().await?;
            let mut lockdown = LockdownClient::connect(&provider).await?;
            lockdown.start_session(&pairing).await?;
            verify_mobile_device(&mut lockdown).await?;
            if developer_mode_status(&mut lockdown, &provider, "usb").await == Some(true) {
                return Ok::<_, Box<dyn std::error::Error>>(json!({"udid":requested,
                    "result":"already_enabled"}));
            }
            let mut amfi = AmfiClient::connect(&provider).await?;
            amfi.reveal_developer_mode_option_in_ui().await?;
            Ok::<_, Box<dyn std::error::Error>>(json!({"udid":requested,
                "result":"reveal_requested"}))
        };
        match tokio::time::timeout(Duration::from_secs(12), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Developer Mode preparation unavailable. Unlock and reconnect the selected device.");
                std::process::exit(1); }
        }
        return;
    }
    // Explicit read-only inspection of one advertised device. Never pair or install.
    if matches!(args.len(), 2 | 3) && args[0] == "device-status" {
        let requested = &args[1];
        let requested_transport = args.get(2).map(String::as_str);
        let job = async {
            let addr = UsbmuxdAddr::default();
            let mut mux = addr.connect(1).await?;
            let devices = mux.get_devices().await?;
            let d = devices.iter().filter(|d| d.udid.eq_ignore_ascii_case(requested)
                && connection_kind(&d.connection_type).is_some()
                && requested_transport.map_or(true, |t| matches_target(&d.udid, connection_kind(&d.connection_type), Some((requested.as_str(), t)))))
                .min_by_key(|d| if d.connection_type == Connection::Usb { 0 } else { 1 })
                .ok_or("Device no longer advertised")?;
            let connection = connection_kind(&d.connection_type).ok_or("Unknown device connection")?;
            let provider = UsbmuxdProvider { addr, tag: 2, udid: d.udid.clone(),
                device_id: d.device_id, label: "zLoader device status".into() };
            let pairing = provider.get_pairing_file().await?;
            let mut lockdown = trusted_lockdown(&provider, &pairing).await?;
            #[cfg(windows)]
            if !lockdown.get_value(Some("UniqueDeviceID"), None).await?.as_string()
                .is_some_and(|id| id.eq_ignore_ascii_case(&provider.udid)) {
                return Err(pairing_transaction::IDENTITY_MISMATCH.into());
            }
            let mut info = serde_json::Map::new();
            for key in ["DeviceName", "ProductType", "ProductVersion", "DeviceClass"] {
                let value = lockdown.get_value(Some(key), None).await?;
                info.insert(key.into(), json!(value.as_string().ok_or("Unexpected device metadata")?));
            }
            let developer_mode = developer_mode_status(&mut lockdown, &provider, connection).await;
            Ok::<_, Box<dyn std::error::Error>>(json!({"connection":connection,
                "trust_verified":true,"developer_mode":developer_mode,"device":info}))
        };
        match tokio::time::timeout(Duration::from_secs(10), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => println!("{}", json!({"trust_verified":false,"diagnostic":"session_unavailable"})),
        }
        return;
    }
    // Group transport advertisements by physical device identity.
    if args.len() == 1 && args[0] == "discover-grouped" {
        let job = async {
            let mut mux = UsbmuxdAddr::default().connect(1).await?;
            let devices = mux.get_devices().await?;
            let rows = group_transports(devices.into_iter().filter_map(|d| connection_kind(&d.connection_type).map(|kind| (d.udid, kind == "usb"))));
            Ok::<_, Box<dyn std::error::Error>>(json!({"devices":rows}))
        };
        match tokio::time::timeout(Duration::from_secs(10), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Device discovery unavailable"); std::process::exit(1); }
        }
        return;
    }
    // Local capability query: never opens a device connection.
    // Read-only discovery of devices already advertised by the system mux.
    // No pairing creation, network scanning or write-capable service access.
    if args.len() == 1 && args[0] == "discover-devices" {
        let job = async {
            let mut mux = UsbmuxdAddr::default().connect(1).await?;
            let devices = mux.get_devices().await?;
            let rows: Vec<_> = devices.into_iter().filter_map(|d| {
                let connection = connection_kind(&d.connection_type)?;
                Some(json!({"udid": d.udid, "connection": connection}))
            }).collect();
            Ok::<_, Box<dyn std::error::Error>>(json!({"devices": rows}))
        };
        match tokio::time::timeout(Duration::from_secs(10), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Device discovery unavailable"); std::process::exit(1); }
        }
        return;
    }
    if args.len() == 1 && args[0] == "capabilities" {
        println!("{}", json!({"native_install_dev": cfg!(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))}));
        return;
    }
    #[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
    if args.first().is_some_and(|a| a == "install-signed-dev") {
        // This feature is never compiled into default / GUI release builds.
        // No fixed short timeout on device installation: a large IPA can take
        // longer than a USB status poll; errors are still propagated.
        match install_developer(&args, target).await {
            Ok(result) => println!("{}", result),
            Err(err) => { eprintln!("Native developer installation failed: {err}");
                          std::process::exit(1); }
        }
        return;
    }
    #[cfg(any(not(windows), feature = "windows-native-install"))]
    if matches!(args.first().map(String::as_str), Some("handoff-read" | "handoff-write")) {
        let job = handoff_command(&args, target);
        match tokio::time::timeout(Duration::from_secs(45), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Native signing handoff failed; verify USB trust and the exact Personal Team app");
                   std::process::exit(1); }
        }
        return;
    }
    #[cfg(all(feature = "native-install-dev", not(windows)))]
    if args.len() == 2 && args[0] == "install-renewal-profiles" && args[1] == "INSTALL-VERIFIED-PROFILES" && target.is_some() {
        use std::io::Read;
        let mut input = String::new();
        if std::io::stdin().take(24 * 1024 * 1024 + 1).read_to_string(&mut input).is_err() || input.len() > 24 * 1024 * 1024 {
            eprintln!("Invalid renewal request"); std::process::exit(2);
        }
        match tokio::time::timeout(Duration::from_secs(120), install_renewal_profiles(target, &input)).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Profile handoff not confirmed; device readback required before retry"); std::process::exit(1); }
        }
        return;
    }
    if args.len() == 1 && matches!(args[0].as_str(), "user-apps" | "device-profiles") && target.is_some() {
        match tokio::time::timeout(Duration::from_secs(45), inspect(&args[0], None, target)).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("User app inventory unavailable"); std::process::exit(1); }
        }
        return;
    }
    #[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
    if args.len() == 3 && matches!(args[0].as_str(), "import-pairing" | "pair-device") {
        let importing = args[0] == "import-pairing";
        if !matches!(target, Some((_, "usb"))) || args[2] != (if importing { "IMPORT-PAIRING" } else { "PAIR-DEVICE" }) {
            eprintln!("Explicit USB pairing confirmation required"); std::process::exit(2);
        }
        let job = async {
            if importing { import_trust(target, std::path::Path::new(&args[1])).await } else { pair_device(target, &args[1]).await }
        };
        match tokio::time::timeout(Duration::from_secs(90), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Pairing not confirmed; check current device trust before retrying"); std::process::exit(1); }
        }
        return;
    }
    #[cfg(all(feature = "pairing-fault-injection", not(windows)))]
    if args.len() == 1 && args[0] == "pairing-identity" && matches!(target, Some((_, "usb"))) {
        let job = async {
            let provider = usb_pairing_target(target).await?;
            let record = UsbmuxdAddr::default().connect(1).await?.get_pair_record(&provider.udid).await?;
            let verified = verify_pairing_session(&provider, &record).await.is_ok();
            Ok::<_, Box<dyn std::error::Error>>(json!({"udid":provider.udid,"identity":pairing_transaction::identity(&record),"verified":verified}))
        };
        match tokio::time::timeout(Duration::from_secs(30), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Pairing identity unavailable"); std::process::exit(1); }
        }
        return;
    }
    #[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
    if args.len() == 2 && args[0] == "pairing-check" {
        if !matches!(target, Some((_, "usb"))) || args[1] != "CHECK-PAIRING" {
            eprintln!("Explicit USB pairing check required"); std::process::exit(2);
        }
        match tokio::time::timeout(Duration::from_secs(30), pairing_check(target)).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Pairing check unavailable; nothing was changed"); std::process::exit(1); }
        }
        return;
    }
    #[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
    if args.len() == 2 && args[0] == "recover-pairing" {
        if !matches!(target, Some((_, "usb"))) || args[1] != "RECOVER-PAIRING" {
            eprintln!("Explicit USB pairing recovery required"); std::process::exit(2);
        }
        match tokio::time::timeout(Duration::from_secs(60), recover_pairing(target)).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Pairing recovery not confirmed; the transaction remains journalled"); std::process::exit(1); }
        }
        return;
    }
    #[cfg(any(all(feature = "native-install-dev", not(windows)), all(feature = "windows-native-install", windows)))]
    if args.len() == 5 && args[0] == "prepare-zag-pairing" {
        if !matches!(target, Some((_, "usb"))) || args[4] != "CREATE-DEDICATED-ZAG-PAIRING" {
            eprintln!("Explicit dedicated USB pairing confirmation required"); std::process::exit(2);
        }
        match tokio::time::timeout(Duration::from_secs(90),
            prepare_zag_pairing(target, std::path::Path::new(&args[1]), &args[2], &args[3])).await {
            Ok(Ok(())) => println!("{}", json!({"prepared":true})),
            _ => { eprintln!("Dedicated Zag Store pairing not confirmed; check USB trust on the device"); std::process::exit(1); }
        }
        return;
    }
    if args.len() == 3 && args[0] == "validate-pairing" {
        if !matches!(target, Some((_, "usb"))) || args[2] != "VALIDATE-PAIRING" {
            eprintln!("Explicit USB pairing validation required"); std::process::exit(2);
        }
        match tokio::time::timeout(Duration::from_secs(30), validate_pairing(target, std::path::Path::new(&args[1]))).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Pairing validation failed; no pairing records changed"); std::process::exit(1); }
        }
        return;
    }
    #[cfg(any(not(windows), feature = "windows-native-install"))]
    if args.len() == 3 && args[0] == "export-pairing" {
        if target.is_none() || args[2] != "EXPORT-PAIRING" {
            eprintln!("Explicit pairing export confirmation required"); std::process::exit(2);
        }
        match tokio::time::timeout(Duration::from_secs(30), export_pairing(target, std::path::Path::new(&args[1]))).await {
            Ok(Ok(())) => println!("{}", json!({"exported":true})),
            _ => { eprintln!("Pairing export failed; no pairing changes performed"); std::process::exit(1); }
        }
        return;
    }
    if args.len() == 2 && args[0] == "inventory-imported" {
        match tokio::time::timeout(Duration::from_secs(45), inspect("inventory-imported", Some(&args[1]), target)).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Imported destination inventory failed"); std::process::exit(1); }
        }
        return;
    }
    if args.len() == 2 && args[0] == "inventory-team" {
        let team = &args[1];
        if team.len() != 10 || !team.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()) {
            eprintln!("Invalid Personal Team identifier");
            std::process::exit(2);
        }
        match tokio::time::timeout(Duration::from_secs(45), inspect("inventory", Some(team), target)).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Targeted native inventory failed; no device writes performed");
                   std::process::exit(1); }
        }
        return;
    }
    if args.len() == 2 && args[0] == "preflight" {
        // Read-only, bounded digest and USB identity check. The plan is
        // untrusted input and never authorizes a device installation.
        let job = async {
            let plan = preflight::verify(std::path::Path::new(&args[1])).await?;
            let status = if plan.schema == 2 {
                inspect("inventory-imported", Some(&plan.bundle_identifier), target).await?
            } else {
                let team = plan.bundle_identifier.strip_prefix("app.zagstore.ios.").ok_or("Invalid destination")?;
                inspect("inventory", Some(team), target).await?
            };
            let mut report = preflight::device_binding(&plan, &status)?;
            let apps = status["zag_apps"].as_array().ok_or("Missing inventory")?;
            let existing = apps.iter().find(|app| app["bundleIdentifier"].as_str() == Some(plan.bundle_identifier.as_str()));
            report["destination_state"] = match (existing, &plan.previous) {
                (Some(app), Some(prior)) if app["version"].as_str() == Some(prior.version.as_str()) &&
                    app["bundleVersion"].as_str() == Some(prior.build.as_str()) => json!("expected_upgrade_detected"),
                (Some(_), _) => return Err("Destination already occupied or changed".into()),
                (None, Some(_)) => return Err("Expected upgrade destination missing".into()),
                (None, None) => json!("not_reported_by_inventory"),
            };
            report["legacy_app"] = status["legacy_app"].clone();
            Ok::<_, Box<dyn std::error::Error>>(report)
        };
        match tokio::time::timeout(Duration::from_secs(90), job).await {
            Ok(Ok(result)) => println!("{}", result),
            _ => { eprintln!("Native IPA preflight failed; no device writes performed"); std::process::exit(1); }
        }
        return;
    }
    if args.len() != 1 || !matches!(args[0].as_str(), "inspect" | "status" | "inventory") {
        eprintln!("Usage: zag-usb inspect|status|inventory|preflight PLAN.json");
        #[cfg(not(windows))]
        eprintln!("Signing transport: handoff-read|handoff-write UDID BUNDLE REMOTE LOCAL \"HANDOFF BUNDLE\"");
        std::process::exit(2);
    }
    match tokio::time::timeout(Duration::from_secs(30), inspect(&args[0], None, target)).await {
        Ok(Ok(result)) => println!("{}", result),
        _ => { eprintln!("Trusted device inspection failed; check pairing, unlock and selected connection"); std::process::exit(1); }
    }
}
