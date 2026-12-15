//! Development-only, explicitly consented creation on an already trusted USB device.
use idevice::{
    IdeviceError,
    provider::{IdeviceProvider, UsbmuxdProvider},
    remote_pairing::{RpPairingFile, errors::RemotePairingError},
    usbmuxd::{Connection, UsbmuxdAddr},
};
use serde_json::{Value, json};
use std::{cell::Cell, fs::OpenOptions, io::Write, path::Path, time::Duration};
#[cfg(unix)]
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};

#[path = "../trusted.rs"]
mod trusted;
use trusted::{open_trusted_lockdown, remote_pairing_service};
#[cfg(windows)]
use trusted::connection_kind;

/// Owner-only reservation of the candidate file. On Windows the parent is the
/// engine's per-user private scratch directory, which inherits the profile ACL.
fn reserve(destination: &Path) -> Result<std::fs::File, &'static str> {
    let parent = destination.parent().ok_or("invalid_destination")?;
    let meta = std::fs::symlink_metadata(parent).map_err(|_| "private_directory_missing")?;
    if !meta.is_dir() || meta.file_type().is_symlink() {
        return Err("private_directory_required");
    }
    #[cfg(unix)]
    if meta.permissions().mode() & 0o077 != 0 {
        return Err("private_directory_required");
    }
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    options.mode(0o600);
    options.open(destination).map_err(|_| "destination_reservation_failed")
}
use zeroize::Zeroizing;

fn valid_udid(id: &str) -> bool {
    let bytes = id.as_bytes();
    match bytes.len() {
        40 => bytes.iter().all(u8::is_ascii_hexdigit),
        25 => bytes.iter().enumerate().all(|(i, b)| {
            if i == 8 { *b == b'-' } else { b.is_ascii_hexdigit() }
        }),
        _ => false,
    }
}

async fn authenticated_target(id: &str) -> Result<(UsbmuxdProvider, String, String), &'static str> {
    let addr = UsbmuxdAddr::default();
    let mut mux = addr.connect(1).await.map_err(|_| "mux_unavailable")?;
    let mut rows = mux.get_devices().await.map_err(|_| "inventory_unavailable")?
        .into_iter().filter(|d| d.udid.eq_ignore_ascii_case(id)
            && matches!(&d.connection_type, Connection::Usb));
    let device = rows.next().ok_or("selected_usb_device_missing")?;
    if rows.next().is_some() { return Err("ambiguous_usb_device"); }
    let provider = UsbmuxdProvider {
        addr, tag: 2, udid: device.udid, device_id: device.device_id,
        label: "Zag Loader capability probe".into(),
    };
    let record = provider.get_pairing_file().await.map_err(|_| "usb_trust_missing")?;
    let mut lockdown = open_trusted_lockdown(&provider, &record).await?;
    let identity = lockdown.get_value(Some("UniqueDeviceID"), None).await
        .map_err(|_| "identity_unavailable")?;
    if !identity.as_string().is_some_and(|s| s.eq_ignore_ascii_case(id)) {
        return Err("identity_mismatch");
    }
    let kind = lockdown.get_value(Some("DeviceClass"), None).await
        .map_err(|_| "device_class_unavailable")?;
    if !matches!(kind.as_string(), Some("iPad" | "iPhone")) {
        return Err("unsupported_device_class");
    }
    let version = lockdown.get_value(Some("ProductVersion"), None).await
        .map_err(|_| "version_unavailable")?;
    let version = version.as_string().ok_or("invalid_version")?.to_owned();
    let model = lockdown.get_value(Some("ProductType"), None).await
        .map_err(|_| "model_unavailable")?;
    let model = model.as_string().ok_or("invalid_model")?.to_owned();
    let _ = lockdown.stop_session().await;
    drop(lockdown);
    Ok((provider, version, model))
}


fn supported_version(version: &str) -> bool {
    let mut parts = version.split('.');
    match (parts.next().and_then(|x| x.parse::<u32>().ok()), parts.next().and_then(|x| x.parse::<u32>().ok())) {
        (Some(17), Some(minor)) => minor >= 4,
        (Some(major), Some(_)) => major >= 18,
        _ => false,
    }
}

async fn create(id: &str, destination: &Path, stage: &Cell<&'static str>,
                created: &Cell<&'static str>, saved: &Cell<bool>) -> Result<Value, &'static str> {
    let (provider, version, model) = authenticated_target(id).await?;
    if !supported_version(&version) { return Err("unsupported_test_os"); }
    if !destination.is_absolute() || destination.extension().and_then(|x| x.to_str()) != Some("plist") {
        return Err("invalid_destination");
    }
    // Reserve a new file before making any device-side changes. Never overwrite.
    let mut file = reserve(destination)?;
    let hostname = format!("Zag Store USB {}", uuid::Uuid::new_v4());
    let mut pairing = RpPairingFile::generate(&hostname);
    stage.set("opening_usb_remote_pairing_service");
    let service = remote_pairing_service(&provider).await
        .map_err(|_| "remote_pairing_service_unavailable")?;
    let mut client = service.into_client(&hostname).map_err(|_| "remote_pairing_socket_unavailable")?;
    client.attempt_pair_verify().await.map_err(|_| "remote_pairing_handshake_failed")?;
    stage.set("checking_new_identity");
    // A fresh random host identity must not already be accepted. Only the
    // explicit protocol rejection permits proceeding to initial pairing.
    match client.validate_pairing(&mut pairing).await {
        Err(IdeviceError::RemotePairing(RemotePairingError::PairVerifyFailed)) => (),
        Ok(()) => return Err("unexpected_existing_identity"),
        Err(_) => return Err("initial_verification_failed_unexpectedly"),
    }
    stage.set("creating_dedicated_identity");
    created.set("unknown");
    // This is the fixed SRP input for the already authenticated USB
    // lockdown control channel, not a user PIN or a device passcode.
    // Reference: idevice_pair fc18e590, src/backend/pairing.rs remote_file;
    // IDeviceKit-Zag 191f36ca, tools/src/remotepairing_lockdown.rs.
    // Never reuse this callback on a network or untrusted transport.
    client.pair(&mut pairing, || {
        stage.set("trusted_usb_protocol_exchange");
        async { "000000".to_string() }
    }).await.map_err(|err| match err {
        IdeviceError::RemotePairing(RemotePairingError::PairingRejected(_)) => "device_rejected_pairing",
        IdeviceError::RemotePairing(RemotePairingError::SrpAuthFailed) => "usb_protocol_authentication_failed",
        _ => "remote_pairing_creation_failed",
    })?;
    created.set("yes");
    let peer = client.paired_peer_device().map_err(|_| "peer_identity_missing")?;
    if !peer.remotepairing_udid.eq_ignore_ascii_case(id) || peer.model != model {
        return Err("remote_peer_identity_mismatch");
    }
    if pairing.alt_irk().map(|v| v.len()) != Some(16) {
        return Err("invalid_remote_identity_key");
    }
    stage.set("saving_private_candidate");
    let bytes = Zeroizing::new(pairing.to_bytes());
    file.write_all(&bytes).and_then(|_| file.sync_all()).map_err(|_| "candidate_save_failed")?;
    saved.set(true);
    drop(file);
    drop(client);
    drop(pairing);
    drop(bytes);

    // Reload exactly the saved record. Fresh USB trust/identity check and
    // fresh RemotePairing connection. No automatic re-pair on any failure.
    stage.set("verifying_saved_candidate");
    let (provider, current_version, current_model) = authenticated_target(id).await?;
    if current_version != version || current_model != model { return Err("device_changed"); }
    let mut candidate = RpPairingFile::read_from_file(destination).await.map_err(|_| "candidate_read_failed")?;
    let service = remote_pairing_service(&provider).await
        .map_err(|_| "verification_service_unavailable")?;
    let mut verifier = service.into_client("Zag Store").map_err(|_| "verification_socket_unavailable")?;
    verifier.attempt_pair_verify().await.map_err(|_| "verification_handshake_failed")?;
    verifier.validate_pairing(&mut candidate).await.map_err(|_| "fresh_pair_verify_failed")?;
    Ok(json!({
        "ok": true, "connection": "usb", "os_version": version, "model": model,
        "device_identity_verified": true, "remote_peer_identity_matched": true,
        "pairing_created": true, "private_candidate_saved": true,
        "fresh_usb_pair_verify": true, "existing_pairings_removed": false,
        "on_device_tunnel_verified": false
    }))
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() != 3 || args[0] != "--create" || !valid_udid(&args[1]) {
        eprintln!("Usage: zag-modern-pairing-create --create <USB-device-UDID> <new-private-plist-path>");
        std::process::exit(2);
    }
    let stage = Cell::new("authenticating_usb");
    let created = Cell::new("no");
    let saved = Cell::new(false);
    match tokio::time::timeout(Duration::from_secs(90), create(&args[1], Path::new(&args[2]), &stage, &created, &saved)).await {
        Ok(Ok(result)) => println!("{result}"),
        result => {
            let reason = match result { Ok(Err(reason)) => reason, _ => "timeout" };
            println!("{}", json!({
                "ok": false, "stage": stage.get(), "reason": reason,
                "pairing_creation": created.get(), "private_candidate_saved": saved.get(),
                "fresh_usb_pair_verify": false, "retry_automatically": false
            }));
            std::process::exit(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{supported_version, valid_udid};
    #[test]
    fn restricts_test_os() {
        assert!(!supported_version("16.7.3"));
        assert!(!supported_version("17.3"));
        assert!(supported_version("17.4"));
        assert!(supported_version("26.7.3"));
        assert!(!supported_version("26"));
        assert!(!supported_version("unknown"));
    }
    #[test]
    fn requires_exact_udid() {
        assert!(valid_udid("00008020-0000000000000000"));
        assert!(!valid_udid("all"));
    }
}
