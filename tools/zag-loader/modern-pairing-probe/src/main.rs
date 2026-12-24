//! Development-only capability probe. Never creates or changes a pairing.
use idevice::{
    IdeviceService,
    lockdown::LockdownClient,
    provider::{IdeviceProvider, UsbmuxdProvider},
    remote_pairing::RemotePairingLockdownService,
    usbmuxd::{Connection, UsbmuxdAddr},
};
use serde_json::{Value, json};
use std::time::Duration;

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

async fn inspect(id: &str) -> Result<Value, &'static str> {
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
    let mut lockdown = LockdownClient::connect(&provider).await.map_err(|_| "lockdown_unavailable")?;
    lockdown.start_session(&record).await.map_err(|_| "usb_trust_failed")?;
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
    let service = RemotePairingLockdownService::connect(&provider).await
        .map_err(|_| "remote_pairing_service_unavailable")?;
    let mut client = service.into_client("Zag Loader capability probe")
        .map_err(|_| "remote_pairing_socket_unavailable")?;
    // Only negotiate the control-channel handshake. Do NOT call connect(),
    // pair(), validate_pairing() or write any pairing material.
    let _ = client.attempt_pair_verify().await
        .map_err(|_| "remote_pairing_handshake_failed")?;
    Ok(json!({
        "ok": true,
        "connection": "usb",
        "usb_trust_verified": true,
        "device_identity_verified": true,
        "device_class": kind.as_string(),
        "model": model,
        "os_version": version,
        "remote_pairing_service": "available",
        "remote_pairing_handshake": "responded",
        "pairing_created": false,
        "pairing_files_written": false
    }))
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.len() != 1 || !valid_udid(&args[0]) {
        eprintln!("Usage: zag-modern-pairing-probe <USB-device-UDID>");
        std::process::exit(2);
    }
    let result = tokio::time::timeout(Duration::from_secs(30), inspect(&args[0])).await;
    match result {
        Ok(Ok(value)) => println!("{value}"),
        other => {
            let stage = match other { Ok(Err(stage)) => stage, _ => "timeout" };
            println!("{}", json!({"ok": false, "stage": stage, "pairing_created": false, "pairing_files_written": false}));
            std::process::exit(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::valid_udid;
    #[test]
    fn checks_device_identifier_shape() {
        assert!(valid_udid("00008020-0000000000000000"));
        assert!(valid_udid(&"a".repeat(40)));
        assert!(!valid_udid("all"));
        assert!(!valid_udid("00008020/0000000000000000"));
        assert!(!valid_udid(&"g".repeat(40)));
    }
}
