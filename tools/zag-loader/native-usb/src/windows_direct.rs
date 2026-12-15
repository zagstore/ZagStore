//! Direct IPv4 Lockdown connection using an existing system pairing record.
//! This first stage exposes only an explicit, read-only test command.
//! Bonjour names and addresses never constitute authenticated device identity.
use idevice::{
    IdeviceError, IdeviceService, lockdown::LockdownClient,
    provider::{IdeviceProvider, TcpProvider}, usbmuxd::UsbmuxdAddr,
    pairing_file::PairingFile, installation_proxy::InstallationProxyClient,
};
use serde_json::{json, Value};
use std::{io, net::{IpAddr, Ipv4Addr}, time::Duration};

pub(crate) fn valid_udid(id: &str) -> bool {
    (id.len() == 40 && id.bytes().all(|b| b.is_ascii_hexdigit())) ||
    (id.len() == 25 && id.as_bytes()[8] == b'-' &&
        id.bytes().enumerate().all(|(i,b)| i == 8 || b.is_ascii_hexdigit()))
}

fn lan_address(text: &str) -> Option<Ipv4Addr> {
    let ip: Ipv4Addr = text.parse().ok()?;
    // Explicit test scope only. Production discovery must bind a fresh
    // advertisement to a real local interface and authenticate the peer.
    if ip.is_private() && !ip.is_loopback() && !ip.is_unspecified() && !ip.is_multicast() {
        Some(ip)
    } else { None }
}

fn identity_error() -> IdeviceError {
    io::Error::new(io::ErrorKind::PermissionDenied, "Direct Wi-Fi identity mismatch").into()
}

fn id_matches(actual: Option<&str>, requested: &str, paired: Option<&str>) -> bool {
    actual.is_some_and(|id| valid_udid(id) && id.eq_ignore_ascii_case(requested) &&
        paired.is_none_or(|expected| id.eq_ignore_ascii_case(expected)))
}

async fn authenticated_lockdown(provider: &TcpProvider, expected: &str,
    pairing: &PairingFile) -> Result<LockdownClient, IdeviceError> {
    let mut lockdown = crate::windows_device_trust::open_lockdown(provider, pairing).await?;
    let identity = lockdown.get_value(Some("UniqueDeviceID"), None).await?;
    if !id_matches(identity.as_string(), expected, pairing.udid.as_deref()) {
        return Err(identity_error());
    }
    Ok(lockdown)
}

// Read-only, bounded Installation Proxy framing. The service stream has
// already passed the pairing certificate pin and handshake verification.
const MAX_INVENTORY_FRAME: usize = 4 * 1024 * 1024;
const MAX_INVENTORY_TOTAL: usize = 8 * 1024 * 1024;
const MAX_INVENTORY_APPS: usize = 2000;

fn io_category(error: &io::Error) -> &'static str {
    use io::ErrorKind::*;
    match error.kind() {
        UnexpectedEof => "eof", ConnectionReset => "reset", ConnectionAborted => "aborted",
        BrokenPipe => "broken_pipe", PermissionDenied => "permission_denied",
        InvalidData => "invalid_data", TimedOut => "timeout", _ => "io_error",
    }
}

fn response_error(value: &plist::Value) -> &'static str {
    match value.as_string() {
        Some("ApplicationLookupFailed" | "LookupFailed") => "lookup_rejected",
        Some("InvalidCommand" | "UnknownCommand" | "UnsupportedCommand") => "command_rejected",
        Some("InvalidOptions" | "InvalidArgument" | "InvalidParameter") => "options_rejected",
        Some("DeviceLocked" | "PasswordProtected") => "device_locked",
        Some("PermissionDenied" | "GetProhibited" | "NotPermitted") => "permission_denied",
        Some("APIInternalError" | "InternalError") => "device_internal_error",
        _ => "device_error_other",
    }
}

fn valid_bundle(id: &str) -> bool {
    !id.is_empty() && id.len() <= 255 && id.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_'))
}

async fn inventory_count(socket: &mut dyn idevice::ReadWrite, browse: bool, minimal: bool) -> Result<usize, String> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let mut options = plist::Dictionary::new();
    options.insert("ApplicationType".into(), plist::Value::String("User".into()));
    if minimal {
        options.insert("ReturnAttributes".into(), plist::Value::Array(vec![plist::Value::String("CFBundleIdentifier".into())]));
    }
    let mut command = plist::Dictionary::new();
    command.insert("Command".into(), plist::Value::String(if browse { "Browse" } else { "Lookup" }.into()));
    command.insert("ClientOptions".into(), plist::Value::Dictionary(options));
    let mut payload = Vec::new();
    plist::Value::Dictionary(command).to_writer_xml(&mut payload).map_err(|_| "request_encoding".to_owned())?;
    socket.write_u32(payload.len() as u32).await.map_err(|e| format!("request_header_{}",io_category(&e)))?;
    socket.write_all(&payload).await.map_err(|e| format!("request_body_{}",io_category(&e)))?;
    socket.flush().await.map_err(|e| format!("request_flush_{}",io_category(&e)))?;
    let mut total = 0usize;
    let mut ids = std::collections::BTreeSet::new();
    let mut lookup_count: Option<usize> = None;
    for _ in 0..64 {
        let len = socket.read_u32().await.map_err(|e| format!("response_header_{}",io_category(&e)))? as usize;
        if len == 0 || len > MAX_INVENTORY_FRAME || total.saturating_add(len) > MAX_INVENTORY_TOTAL {
            return Err("response_size_invalid".into());
        }
        total += len;
        let mut bytes = vec![0; len];
        socket.read_exact(&mut bytes).await.map_err(|e| format!("response_body_{}",io_category(&e)))?;
        let response: plist::Value = plist::from_bytes(&bytes).map_err(|_| "response_plist_invalid".to_owned())?;
        let dict = response.as_dictionary().ok_or("response_not_dictionary")?;
        if let Some(error) = dict.get("Error") { return Err(response_error(error).into()); }
        let status = dict.get("Status").and_then(plist::Value::as_string);
        if !browse {
            if let Some(value) = dict.get("LookupResult") {
                let apps = value.as_dictionary().ok_or("lookup_result_not_dictionary")?;
                if apps.len() > MAX_INVENTORY_APPS || !apps.iter().all(|(id, app)| valid_bundle(id) && app.as_dictionary().is_some()) {
                    return Err("lookup_result_invalid".into());
                }
                if lookup_count.replace(apps.len()).is_some() { return Err("duplicate_lookup_result".into()); }
                // Lookup commonly returns one complete result without a Status field.
                if status.is_none() || status == Some("Complete") { return Ok(apps.len()); }
            }
            if status == Some("Complete") { return lookup_count.ok_or("complete_without_lookup_result".into()); }
            if !matches!(status, Some("BrowsingApplications" | "Lookup" | "LookingUpApplications" | "InProgress")) {
                return Err(if status.is_some() { "lookup_unexpected_status" } else { "lookup_result_missing" }.into());
            }
        } else {
            if let Some(value) = dict.get("CurrentList") {
                let apps = value.as_array().ok_or("browse_list_not_array")?;
                for app in apps {
                    let id = app.as_dictionary().and_then(|a| a.get("CFBundleIdentifier")).and_then(plist::Value::as_string).ok_or("browse_bundle_missing")?;
                    if !valid_bundle(id) || !ids.insert(id.to_owned()) || ids.len() > MAX_INVENTORY_APPS {
                        return Err("browse_result_invalid".into());
                    }
                }
            } else if status != Some("Complete") {
                return Err("browse_list_missing".into());
            }
            if status == Some("Complete") { return Ok(ids.len()); }
            if !matches!(status, Some("BrowsingApplications" | "InProgress") | None) { return Err("browse_unexpected_status".into()); }
        }
    }
    Err("too_many_inventory_frames".into())
}

async fn encrypted_inventory_socket(provider: &TcpProvider, pairing: &PairingFile,
    lockdown: &mut LockdownClient, stage: &mut &'static str) -> Result<Box<dyn idevice::ReadWrite>, IdeviceError> {
    *stage = "start_service";
    let (port, ssl) = lockdown.start_service(InstallationProxyClient::service_name()).await?;
    if port == 0 || !ssl {
        *stage = if port == 0 { "invalid_service_port" } else { "service_ssl_not_offered" };
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "Direct Wi-Fi service requires encryption").into());
    }
    *stage = "service_tcp_connect";
    let device = provider.connect(port).await?;
    *stage = "service_tls_handshake";
    let socket = device.get_socket().ok_or(IdeviceError::NoEstablishedConnection)?;
    crate::windows_device_trust::secure_socket(socket, pairing).await
}

async fn inventory_attempt(provider: &TcpProvider, pairing: &PairingFile,
    lockdown: &mut LockdownClient, browse: bool, minimal: bool) -> Result<usize, (String, bool)> {
    let mut stage = "start_service";
    let mut socket = match tokio::time::timeout(Duration::from_secs(7),
        encrypted_inventory_socket(provider, pairing, lockdown, &mut stage)).await {
        Ok(Ok(socket)) => socket,
        Ok(Err(_)) => return Err((format!("{stage}_failed"), false)),
        Err(_) => return Err((format!("{stage}_timeout"), false)),
    };
    match tokio::time::timeout(Duration::from_secs(7), inventory_count(&mut *socket, browse, minimal)).await {
        Ok(Ok(count)) => Ok(count),
        Ok(Err(reason)) => Err((reason, true)),
        Err(_) => Err(("inventory_response_timeout".into(), true)),
    }
}

// Direct network services need a single, live heartbeat for the host.
// No identity or privileged data is accepted from this liveness channel.
fn heartbeat_reply(message: &plist::Value) -> Result<Vec<u8>, String> {
    if message.as_dictionary().and_then(|d| d.get("Command")).and_then(plist::Value::as_string) != Some("Marco") {
        return Err("heartbeat_unexpected_message".into());
    }
    let mut reply = plist::Dictionary::new();
    reply.insert("Command".into(), plist::Value::String("Polo".into()));
    let mut bytes = Vec::new();
    plist::Value::Dictionary(reply).to_writer_xml(&mut bytes).map_err(|_| "heartbeat_encode".to_owned())?;
    Ok(bytes)
}

async fn heartbeat_exchange(socket: &mut dyn idevice::ReadWrite) -> Result<(), String> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let size = socket.read_u32().await.map_err(|e| format!("heartbeat_header_{}", io_category(&e)))? as usize;
    if size == 0 || size > 64 * 1024 { return Err("heartbeat_size_invalid".into()); }
    let mut bytes = vec![0; size];
    socket.read_exact(&mut bytes).await.map_err(|e| format!("heartbeat_body_{}", io_category(&e)))?;
    let message = plist::from_bytes(&bytes).map_err(|_| "heartbeat_plist_invalid".to_owned())?;
    let reply = heartbeat_reply(&message)?;
    socket.write_u32(reply.len() as u32).await.map_err(|e| format!("heartbeat_reply_{}", io_category(&e)))?;
    socket.write_all(&reply).await.map_err(|e| format!("heartbeat_reply_{}", io_category(&e)))?;
    socket.flush().await.map_err(|e| format!("heartbeat_flush_{}", io_category(&e)))?;
    Ok(())
}

async fn open_heartbeat(provider: &TcpProvider, pairing: &PairingFile,
    lockdown: &mut LockdownClient) -> Result<(Box<dyn idevice::ReadWrite>, bool), String> {
    // Service port and SSL flag are received on the already pinned Lockdown session.
    let (port, ssl) = lockdown.start_service("com.apple.mobile.heartbeat").await
        .map_err(|_| "heartbeat_start_failed".to_owned())?;
    if port == 0 { return Err("heartbeat_port_invalid".into()); }
    let device = provider.connect(port).await.map_err(|_| "heartbeat_tcp_failed".to_owned())?;
    let socket = device.get_socket().ok_or("heartbeat_socket_missing")?;
    // If Apple explicitly offers a cleartext heartbeat, only Marco/Polo is carried.
    // Installation Proxy still independently REQUIRES pinned TLS; never downgrade it.
    let mut socket = if ssl {
        crate::windows_device_trust::secure_socket(socket, pairing).await
            .map_err(|_| "heartbeat_tls_failed".to_owned())?
    } else { socket };
    heartbeat_exchange(&mut *socket).await?;
    Ok((socket, ssl))
}

async fn maintain_heartbeat(socket: &mut dyn idevice::ReadWrite) -> String {
    loop {
        match tokio::time::timeout(Duration::from_secs(30), heartbeat_exchange(socket)).await {
            Ok(Ok(())) => {},
            Ok(Err(reason)) => return reason,
            Err(_) => return "heartbeat_timeout".into(),
        }
    }
}

pub async fn probe(id: &str, address: &str) -> Value {
    if !valid_udid(id) { return json!({"trust_verified":false,"diagnostic":"invalid_device_id"}); }
    let Some(ip) = lan_address(address) else {
        return json!({"trust_verified":false,"diagnostic":"invalid_local_ipv4"});
    };
    let job = async {
        let pairing = match async {
            let mut mux = UsbmuxdAddr::default().connect(2).await?;
            mux.get_pair_record(id).await
        }.await {
            Ok(value) => value,
            Err(_) => return json!({"trust_verified":false,"diagnostic":"pairing_unavailable"}),
        };
        if pairing.udid.as_ref().is_some_and(|stored| !stored.eq_ignore_ascii_case(id)) {
            return json!({"trust_verified":false,"diagnostic":"pairing_identity_mismatch"});
        }
        let provider = TcpProvider { addr: IpAddr::V4(ip), scope_id: None,
            pairing_file: pairing.clone(), label: "Zag Loader direct Wi-Fi".into() };
        let mut lockdown = match authenticated_lockdown(&provider, id, &pairing).await {
            Ok(value) => value,
            Err(_) => return json!({"trust_verified":false,"diagnostic":"authenticated_lockdown_failed"}),
        };
        let mut info = serde_json::Map::new();
        for key in ["DeviceName", "ProductType", "ProductVersion", "DeviceClass"] {
            match lockdown.get_value(Some(key), None).await {
                Ok(value) => if let Some(text) = value.as_string() { info.insert(key.into(), json!(text)); }
                    else { return json!({"trust_verified":false,"diagnostic":"invalid_device_metadata"}); },
                Err(_) => return json!({"trust_verified":false,"diagnostic":"device_metadata_unavailable"}),
            }
        }
        if !crate::supported_mobile_device(info.get("DeviceClass").and_then(Value::as_str),
            info.get("ProductType").and_then(Value::as_str)) {
            return json!({"trust_verified":false,"diagnostic":"unsupported_device"});
        }
        let developer_mode = lockdown.get_value(Some("DeveloperModeStatus"), Some("com.apple.security.mac.amfi"))
            .await.ok().and_then(|v| v.as_boolean());
        let mut result = json!({"transport":"direct-wifi","connection":"network","trust_verified":true,
            "developer_mode":developer_mode,"device":info,"encrypted_inventory_verified":false});
        // Prove a second encrypted connection, not just Lockdown itself.
        // Read-only user-app count; never return individual app or credential data.
        // Establish one heartbeat before any application service, and keep it alive
        // concurrently until all inventory sockets are closed. No second heartbeat.
        let (mut heartbeat, heartbeat_ssl) = match tokio::time::timeout(Duration::from_secs(20),
            open_heartbeat(&provider, &pairing, &mut lockdown)).await {
            Ok(Ok(value)) => value,
            Ok(Err(reason)) => {
                result["inventory_diagnostic"] = json!(reason);
                return result;
            },
            Err(_) => {
                result["inventory_diagnostic"] = json!("heartbeat_setup_timeout");
                return result;
            },
        };
        result["heartbeat_verified"] = json!(true);
        result["heartbeat_encrypted"] = json!(heartbeat_ssl);
        let inventory = async {
            let mut diagnostics = Vec::new();
            let mut count = None;
            for (name, browse, minimal) in [("lookup", false, true), ("browse", true, true)] {
                match inventory_attempt(&provider, &pairing, &mut lockdown, browse, minimal).await {
                    Ok(value) => {
                        count = Some(value);
                        diagnostics.push(format!("{name}:ok"));
                        break;
                    },
                    Err((reason, retry)) => {
                        diagnostics.push(format!("{name}:{reason}"));
                        if !retry { break; }
                    },
                }
            }
            (count, diagnostics.join("; "))
        };
        let (count, diagnostic) = tokio::select! {
            biased;
            reason = maintain_heartbeat(&mut *heartbeat) => (None, reason),
            outcome = inventory => outcome,
        };
        if let Some(count) = count {
            result["encrypted_inventory_verified"] = json!(true);
            result["user_app_count"] = json!(count);
        }
        result["inventory_diagnostic"] = json!(format!("heartbeat:polo_sent ({}); {diagnostic}",
            if heartbeat_ssl { "tls" } else { "liveness_only" }));
        result
    };
    tokio::time::timeout(Duration::from_secs(75), job).await.unwrap_or_else(|_|
        json!({"trust_verified":false,"diagnostic":"direct_wifi_timeout"}))
}

#[cfg(test)]
mod tests {
    use super::*;
    const ID: &str = "00000000-0000000000000001";
    #[test]
    fn heartbeat_only_answers_marco() {
        let mut message = plist::Dictionary::new();
        message.insert("Command".into(), plist::Value::String("Marco".into()));
        let reply = heartbeat_reply(&plist::Value::Dictionary(message.clone())).unwrap();
        let reply = plist::Value::from_reader(std::io::Cursor::new(reply)).unwrap();
        assert_eq!(reply.as_dictionary().unwrap().len(), 1);
        assert_eq!(reply.as_dictionary().unwrap().get("Command").unwrap().as_string(), Some("Polo"));
        message.insert("Command".into(), plist::Value::String("unexpected".into()));
        assert!(heartbeat_reply(&plist::Value::Dictionary(message)).is_err());
        assert!(heartbeat_reply(&plist::Value::Boolean(true)).is_err());
    }
    #[test]
    fn direct_path_requires_exact_authenticated_identity() {
        assert!(id_matches(Some(ID), ID, Some(ID)));
        assert!(!id_matches(None, ID, Some(ID)));
        assert!(!id_matches(Some(ID), ID, Some("00000000-0000000000000002")));
        assert!(!id_matches(Some("00000000-0000000000000002"), ID, None));
        assert!(!id_matches(Some("bad"), "bad", None));
    }
    #[test]
    fn explicit_probe_is_limited_to_private_ipv4() {
        assert!(lan_address("192.168.50.26").is_some());
        for ip in ["127.0.0.1", "0.0.0.0", "224.0.0.251", "8.8.8.8", "::1", "example.com"] {
            assert!(lan_address(ip).is_none());
        }
    }
}


// ZAG_DIRECT_WIFI_INTEGRATION_V1
// A target embeds its IPv4 address so a running operation never switches
// to USB, Apple's mux network path, or a newly advertised address.
pub(crate) fn target_ip(transport: &str) -> Option<(IpAddr, Option<u32>)> {
    let text = transport.strip_prefix("direct-wifi@")?;
    if let Some(ip) = lan_address(text) { return Some((IpAddr::V4(ip), None)); }
    let (raw, scope) = match text.split_once('%') {
        Some((raw, s)) => (raw, Some(s.parse::<u32>().ok()?)),
        None => (text,None),
    };
    let ip: std::net::Ipv6Addr = raw.parse().ok()?;
    if ip.is_unicast_link_local() && scope.is_some_and(|s| s > 0) {
        Some((IpAddr::V6(ip),scope))
    } else if ip.is_unique_local() && scope.is_none() {
        Some((IpAddr::V6(ip),None))
    } else { None }
}

#[cfg(test)]
#[test]
fn direct_target_has_exact_private_address() {
    assert_eq!(target_ip("direct-wifi@192.168.50.26"), Some((IpAddr::V4(Ipv4Addr::new(192,168,50,26)),None)));
    assert!(target_ip("direct-wifi@fe80::1234%12").is_some());
    assert!(target_ip("direct-wifi@fd00::1234").is_some());
    for invalid in ["network", "usb", "direct-wifi@8.8.8.8", "direct-wifi@127.0.0.1", "direct-wifi@192.168.50.26:62078", "direct-wifi@::1", "direct-wifi@fe80::1234", "direct-wifi@fe80::1234%0", "direct-wifi@2001:4860::1", "direct-wifi@fd00::1%12"] {
        assert!(target_ip(invalid).is_none());
    }
}

pub(crate) struct Session {
    provider: TcpProvider,
    pairing: PairingFile,
    expected: String,
    lockdown: tokio::sync::Mutex<LockdownClient>,
}

impl Session {
    pub(crate) async fn open(id: &str, transport: &str) -> Result<(Self, Box<dyn idevice::ReadWrite>), Box<dyn std::error::Error>> {
        let (ip, scope_id) = target_ip(transport).ok_or("Invalid direct Wi-Fi endpoint")?;
        if !valid_udid(id) { return Err("Invalid direct Wi-Fi device identity".into()); }
        crate::require_no_pending_pairing_change(id)?;
        let mut mux = UsbmuxdAddr::default().connect(2).await?;
        let pairing = mux.get_pair_record(id).await?;
        if pairing.udid.as_ref().is_some_and(|stored| !stored.eq_ignore_ascii_case(id)) {
            return Err(identity_error().into());
        }
        let provider = TcpProvider { addr: ip, scope_id,
            pairing_file: pairing.clone(), label: "Zag Loader direct Wi-Fi".into() };
        let mut lockdown = authenticated_lockdown(&provider, id, &pairing).await?;
        crate::verify_mobile_device(&mut lockdown).await?;
        let (heartbeat, ssl) = open_heartbeat(&provider, &pairing, &mut lockdown).await?;
        // The physically verified route uses TLS for heartbeat as well. Do not
        // enable installation when the peer only offers unauthenticated liveness.
        if !ssl { return Err("Encrypted direct Wi-Fi heartbeat unavailable".into()); }
        Ok((Self { provider, pairing, expected: id.to_owned(),
            lockdown: tokio::sync::Mutex::new(lockdown) }, heartbeat))
    }

    pub(crate) async fn status(&self, transport: &str) -> Result<Value, Box<dyn std::error::Error>> {
        let mut lockdown = self.lockdown.lock().await;
        let mut info = serde_json::Map::new();
        for key in ["DeviceName", "ProductType", "ProductVersion", "DeviceClass"] {
            let value = lockdown.get_value(Some(key), None).await?;
            info.insert(key.into(), json!(value.as_string().ok_or("Invalid device metadata")?));
        }
        let developer_mode = lockdown.get_value(Some("DeveloperModeStatus"), Some("com.apple.security.mac.amfi"))
            .await.ok().and_then(|v| v.as_boolean());
        Ok(json!({"transport":"direct-wifi","connection":transport,"udid":self.expected,
            "trust_verified":true,"developer_mode":developer_mode,"device":info}))
    }

    pub(crate) async fn service<S: IdeviceService>(&self) -> Result<S, IdeviceError> {
        // All service requests use one authenticated lockdown session and one
        // heartbeat; never open a second session during an active operation.
        let mut lockdown = self.lockdown.lock().await;
        let id = lockdown.get_value(Some("UniqueDeviceID"), None).await?;
        if !id_matches(id.as_string(), &self.expected, self.pairing.udid.as_deref()) {
            return Err(identity_error());
        }
        let (port, ssl) = lockdown.start_service(S::service_name()).await?;
        if port == 0 || !ssl {
            return Err(io::Error::new(io::ErrorKind::PermissionDenied,
                "Direct Wi-Fi requires encrypted application services").into());
        }
        let socket = self.provider.connect(port).await?.get_socket()
            .ok_or(IdeviceError::NoEstablishedConnection)?;
        let socket = crate::windows_device_trust::secure_socket(socket, &self.pairing).await?;
        let mut device = idevice::Idevice::new(socket, self.provider.label());
        device.set_udid(self.expected.clone());
        S::from_stream(device).await
    }
}

pub(crate) async fn with_heartbeat<T>(mut heartbeat: Box<dyn idevice::ReadWrite>,
    operation: impl std::future::Future<Output=Result<T, Box<dyn std::error::Error>>>)
    -> Result<T, Box<dyn std::error::Error>> {
    tokio::select! {
        biased;
        reason = maintain_heartbeat(&mut *heartbeat) => {
            Err(format!("Direct Wi-Fi heartbeat lost ({reason}); verify device state before retrying").into())
        },
        result = operation => result,
    }
}
