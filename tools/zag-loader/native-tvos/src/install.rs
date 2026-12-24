//! Development-only native installation over the authenticated transport.
//!
//! Compiled only with the `native-install-dev` feature. Every install needs:
//! - the exact Apple TV: the `--udid` argument, the saved pairing and the UDID
//!   RSD reports over the authenticated tunnel must all agree;
//! - the exact bytes: the IPA's SHA-256 must equal `--sha256`, and those same
//!   in-memory bytes are validated and uploaded;
//! - an independently validated signed tvOS IPA (`ipa::validate`) for that
//!   UDID and tvOS version;
//! - an empty destination or an explicitly approved update of the exact
//!   existing mapped third-party application; never uninstall an app;
//! - the operator typing the confirmation phrase on the terminal.
//!
//! After installation the Installation Proxy inventory must show the bundle
//! with the expected build.

use std::future::Future;
use std::io::Read;
use std::path::Path;
use std::time::Duration;

use idevice::services::afc::opcode::AfcFopenMode;
use idevice::services::afc::AfcClient;
use idevice::services::installation_proxy::InstallationProxyClient;
use idevice::RsdService;
use serde_json::json;
use sha2::{Digest, Sha256};

use crate::diagnostics::{self, Report};
use crate::session::{self, Device};
use crate::store::{PairingRecord, Store};
use crate::{ipa, within, Failure};

const MAX_IPA: u64 = 512 * 1024 * 1024;
const STAGING: &str = "PublicStaging";

pub struct Request<'a> {
    pub ipa: &'a Path,
    pub sha256: &'a str,
    pub udid: &'a str,
    pub allow_existing_import: bool,
}

/// The phrase the operator must type to authorise one installation.
pub fn confirmation_phrase(bundle: &str, record_id: &str) -> String {
    format!("INSTALL {bundle} ON {record_id}")
}

// Numeric Apple bundle versions, compared as zero-padded tuples.
fn version_parts(value: &str) -> Option<[u32; 4]> {
    let mut out = [0; 4];
    for (i, part) in value.split('.').enumerate() {
        if i >= out.len() || part.is_empty() || part.len() > 9 || !part.bytes().all(|c| c.is_ascii_digit()) { return None; }
        out[i] = part.parse().ok()?;
    }
    Some(out)
}

fn mapped_import(app: &ipa::App) -> bool {
    let prefix = format!("app.zagstore.tvos.{}.app-", app.team);
    if let Some(suffix) = app.bundle.strip_prefix(prefix.as_str()) {
        suffix.len() == 24 && suffix.bytes().all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
    } else { false }
}

// Keep an exact, untruncated inventory stamp. If the service exposes signing
// identity, require agreement; Apple independently enforces upgrade signing.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Stamp { version: String, build: String, application_identifier: Option<String>, team: Option<String> }

fn stamp(entry: Option<&plist::Value>, app: &ipa::App) -> Result<Option<Stamp>, Failure> {
    let Some(entry) = entry else { return Ok(None); };
    let denied = || Failure::new("destination_mismatch", "existing destination is not a verified user app of the requested identity");
    let row = entry.as_dictionary().ok_or_else(denied)?;
    let text = |key: &str| row.get(key).and_then(plist::Value::as_string);
    if text("ApplicationType") != Some("User") || text("CFBundleIdentifier").is_some_and(|id| id != app.bundle.as_str()) { return Err(denied()); }
    let version = text("CFBundleShortVersionString").filter(|v| version_parts(v).is_some()).ok_or_else(denied)?.to_owned();
    let build = text("CFBundleVersion").filter(|v| version_parts(v).is_some()).ok_or_else(denied)?.to_owned();
    let application_identifier = text("ApplicationIdentifier").map(str::to_owned);
    let team = text("TeamIdentifier").map(str::to_owned);
    let expected_identifier = format!("{}.{}", app.team, app.bundle);
    if application_identifier.as_deref().is_some_and(|v| v != expected_identifier.as_str()) || team.as_deref().is_some_and(|v| v != app.team.as_str()) { return Err(denied()); }
    Ok(Some(Stamp { version, build, application_identifier, team }))
}

fn operation(app: &ipa::App, previous: Option<&Stamp>, allow: bool) -> Result<&'static str, Failure> {
    let Some(previous) = previous else { return Ok("INSTALL"); };
    if !allow || !mapped_import(app) { return Err(Failure::new("already_installed", "existing destination requires an explicitly approved mapped import")); }
    let pair = |v: &str, b: &str| -> Option<([u32; 4], [u32; 4])> { Some((version_parts(v)?, version_parts(b)?)) };
    let invalid = || Failure::new("destination_mismatch", "cannot compare exact installed and candidate versions");
    let current = pair(&previous.version, &previous.build).ok_or_else(invalid)?;
    let next = pair(&app.version, &app.build).ok_or_else(invalid)?;
    if next < current { return Err(Failure::new("downgrade_blocked", "downgrade requires a separate validated policy")); }
    Ok(if next == current { "REINSTALL" } else { "UPDATE" })
}

fn check_unchanged(previous: &Option<Stamp>, current: &Option<Stamp>) -> Result<(), Failure> {
    if previous != current { return Err(Failure::new("destination_changed", "installed destination changed after preflight")); }
    Ok(())
}

pub fn read_bound(path: &Path, sha256: &str) -> Result<Vec<u8>, Failure> {
    if sha256.len() != 64 || !sha256.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(Failure::new("invalid_argument", "--sha256 must be 64 hex digits"));
    }
    let invalid = || Failure::new("invalid_argument", "the IPA must be a regular file under 512 MiB");
    let mut options = std::fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::custom_flags(&mut options, libc::O_NOFOLLOW | libc::O_NONBLOCK);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options.custom_flags(0x0020_0000).share_mode(1); // Open reparse point itself, share only reads.
    }
    let file = options.open(path).map_err(|_| invalid())?;
    let meta = file.metadata().map_err(|_| invalid())?;
    #[cfg(windows)]
    if std::os::windows::fs::MetadataExt::file_attributes(&meta) & 0x400 != 0 {
        return Err(invalid());
    }
    if !meta.is_file() || meta.len() == 0 || meta.len() > MAX_IPA {
        return Err(invalid());
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    file.take(meta.len() + 1).read_to_end(&mut bytes).map_err(|_| invalid())?;
    if bytes.len() as u64 != meta.len() {
        return Err(invalid());
    }
    let digest: String = Sha256::digest(&bytes).iter().map(|b| format!("{b:02x}")).collect();
    if !digest.eq_ignore_ascii_case(sha256) {
        return Err(Failure::new("checksum_mismatch", "the IPA does not match --sha256"));
    }
    Ok(bytes)
}

fn device_udid(device: &Device) -> String {
    device.handshake.properties.get("UniqueDeviceID").and_then(plist::Value::as_string).unwrap_or_default().to_owned()
}

pub async fn install<F, Fut>(
    report: &mut Report,
    store: &Store,
    record: &PairingRecord,
    window: Duration,
    request: Request<'_>,
    confirm: F,
) -> Result<(), Failure>
where
    F: FnOnce(String) -> Fut,
    Fut: Future<Output = Result<String, Failure>>,
{
    // Local checks first: nothing touches the network until the target and
    // the bytes are bound.
    if !session::valid_udid(request.udid) || !request.udid.eq_ignore_ascii_case(&record.peer.udid) {
        return Err(Failure::new("target_mismatch", "--udid does not match the saved pairing"));
    }
    let bytes = read_bound(request.ipa, request.sha256)?;
    report.set("ipa", json!({"bytes": bytes.len(), "sha256": request.sha256.to_ascii_lowercase()}));

    let mut device = session::open(report, store, record, window).await?;
    report.set("device", device.summary.clone());
    if !device_udid(&device).eq_ignore_ascii_case(request.udid) {
        return Err(Failure::new("target_mismatch", "the authenticated Apple TV is not the requested device"));
    }
    let device_os = device.summary["tvos_version"].as_str().ok_or_else(|| Failure::new("peer_identity_incomplete", "RSD did not report the tvOS version"))?.to_owned();
    let app = ipa::validate(&bytes, request.udid, &device_os, std::time::SystemTime::now())?;
    report.set("app", app.summary());

    let before = report.stage("preinstall_lookup", session::lookup(&mut device, Some(vec![app.bundle.clone()]))).await?;
    let previous = stamp(before.get(&app.bundle), &app)?;
    let verb = operation(&app, previous.as_ref(), request.allow_existing_import)?;
    report.set("install_action", json!(verb));
    let phrase = if verb == "INSTALL" { confirmation_phrase(&app.bundle, &record.id()) }
        else { format!("{verb} {} ON {}", app.bundle, record.id()) };
    let typed = confirm(phrase.clone()).await?;
    if typed != phrase {
        return Err(Failure::new("not_confirmed", "installation was not confirmed"));
    }

    let confirmed = report.stage("confirmed_lookup", session::lookup(&mut device, Some(vec![app.bundle.clone()]))).await?;
    check_unchanged(&previous, &stamp(confirmed.get(&app.bundle), &app)?)?;

    let staged = format!("{STAGING}/zag-tvos-{}.ipa", &request.sha256[..16].to_ascii_lowercase());
    report
        .stage("upload", within(300, "uploading the IPA", async {
            let mut afc = AfcClient::connect_rsd(&mut device.adapter, &mut device.handshake).await.map_err(|e| Failure::transport("AFC", e))?;
            let _ = afc.mk_dir(STAGING).await;
            let mut file = afc.open(staged.clone(), AfcFopenMode::WrOnly).await.map_err(|e| Failure::transport("AFC open", e))?;
            file.write_entire(&bytes).await.map_err(|e| Failure::transport("AFC write", e))?;
            file.close().await.map_err(|e| Failure::transport("AFC close", e))?;
            let info = afc.get_file_info(staged.clone()).await.map_err(|e| Failure::transport("AFC stat", e))?;
            if info.size != bytes.len() {
                return Err(Failure::new("upload_incomplete", "the staged IPA has the wrong size"));
            }
            Ok(())
        }))
        .await?;

    let installed = report
        .stage("install", within(600, "installation", async {
            let during = session::lookup(&mut device, Some(vec![app.bundle.clone()])).await?;
            check_unchanged(&previous, &stamp(during.get(&app.bundle), &app)?)?;
            let mut proxy = InstallationProxyClient::connect_rsd(&mut device.adapter, &mut device.handshake)
                .await
                .map_err(|e| Failure::transport("Installation Proxy", e))?;
            let options = Some(plist::Value::Dictionary(plist::Dictionary::from_iter([("PackageType".to_string(), plist::Value::from("Developer"))])));
            if previous.is_some() {
                proxy.upgrade_with_callback(staged.clone(), options, |(_, ())| async {}, ()).await
            } else {
                proxy.install(staged.clone(), options).await
            }.map_err(|e| Failure::new("install_failed", format!("the Apple TV refused the installation: {}", diagnostics::field(&e.to_string()))))
        }))
        .await;
    // Remove the staged copy whatever the outcome.
    if let Ok(mut afc) = AfcClient::connect_rsd(&mut device.adapter, &mut device.handshake).await {
        let _ = afc.remove(staged.clone()).await;
    }
    installed?;

    let after = report.stage("postinstall_lookup", session::lookup(&mut device, Some(vec![app.bundle.clone()]))).await?;
    let entry = after.get(&app.bundle).and_then(plist::Value::as_dictionary).ok_or_else(|| Failure::new("install_unverified", "the app is not in the inventory after installation"))?;
    let build = entry.get("CFBundleVersion").and_then(plist::Value::as_string);
    let version = entry.get("CFBundleShortVersionString").and_then(plist::Value::as_string);
    let kind = entry.get("ApplicationType").and_then(plist::Value::as_string);
    if build != Some(app.build.as_str()) || version != Some(app.version.as_str()) || kind != Some("User") {
        return Err(Failure::new("install_unverified", "the installed app does not match the validated IPA"));
    }
    report.set("installed", json!({"bundle": app.bundle, "version": app.version, "build": app.build, "verified": true}));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_ipa_is_bound_to_its_checksum() {
        let dir = std::env::temp_dir().join(format!("zag-tvos-install-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("a.ipa");
        std::fs::write(&path, b"ipa bytes").unwrap();
        let digest: String = Sha256::digest(b"ipa bytes").iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(read_bound(&path, &digest).unwrap(), b"ipa bytes");
        assert_eq!(read_bound(&path, &digest.to_uppercase()).unwrap(), b"ipa bytes");
        assert_eq!(read_bound(&path, &"0".repeat(64)).unwrap_err().code, "checksum_mismatch");
        assert_eq!(read_bound(&path, "abc").unwrap_err().code, "invalid_argument");
        #[cfg(unix)]
        {
            let link = dir.join("link.ipa");
            let _ = std::fs::remove_file(&link);
            std::os::unix::fs::symlink(&path, &link).unwrap();
            assert_eq!(read_bound(&link, &digest).unwrap_err().code, "invalid_argument");
        }
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn mapped_import_install_policy() {
        let mut app = ipa::App { bundle: "app.zagstore.tvos.ABCDE12345.app-0123456789abcdef01234567".into(), version: "1.2".into(), build: "4".into(), team: "ABCDE12345".into(), expires: String::new(), extensions: vec![] };
        let mut prior = Stamp { version: "1.2".into(), build: "4".into(), application_identifier: None, team: None };
        assert_eq!(operation(&app, None, false).unwrap(), "INSTALL");
        assert_eq!(operation(&app, Some(&prior), true).unwrap(), "REINSTALL");
        assert!(operation(&app, Some(&prior), false).is_err());
        prior.build = "3".into();
        assert_eq!(operation(&app, Some(&prior), true).unwrap(), "UPDATE");
        prior.build = "5".into();
        assert_eq!(operation(&app, Some(&prior), true).unwrap_err().code, "downgrade_blocked");
        assert!(check_unchanged(&Some(prior.clone()), &None).is_err());
        assert!(check_unchanged(&Some(prior.clone()), &Some(prior.clone())).is_ok());
        app.bundle = "app.zagstore.tvos.ABCDE12345.fixture".into();
        assert!(operation(&app, Some(&prior), true).is_err());
    }

    #[test]
    fn confirmation_names_the_bundle_and_pairing() {
        assert_eq!(confirmation_phrase("app.zagstore.tvos.T.fixture", "f34a0a8b13012f45"), "INSTALL app.zagstore.tvos.T.fixture ON f34a0a8b13012f45");
    }
}
