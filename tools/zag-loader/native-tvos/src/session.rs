//! End-to-end operations: discover, pair, and authenticated device sessions.

use std::future::Future;
use std::net::{IpAddr, SocketAddr};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use idevice::rsd::RsdHandshake;
use idevice::services::installation_proxy::InstallationProxyClient;
use idevice::tcp::handle::AdapterHandle;
use idevice::RsdService;
use serde_json::{json, Value};
use tokio::net::TcpStream;

use crate::diagnostics::{self, Report};
use crate::discovery::{self, Service, MANUAL_PAIRING, TUNNEL};
use crate::pairing::{Channel, STEP_SECONDS};
use crate::store::{HostIdentity, PairingRecord, Store};
use crate::{within, Failure};

const CONNECT_SECONDS: u64 = 5;
const MAX_ENDPOINTS: usize = 6;

/// Browses one service type on a blocking thread for the whole window.
pub async fn discover(service_type: &'static str, window: Duration) -> Result<Vec<Service>, Failure> {
    discover_until(service_type, window, |_| false).await
}

/// Browses until an answer satisfies `enough` or the window ends.
pub async fn discover_until(
    service_type: &'static str,
    window: Duration,
    enough: impl Fn(&discovery::Answer) -> bool + Send + 'static,
) -> Result<Vec<Service>, Failure> {
    #[cfg(any(target_vendor = "apple", windows))]
    {
        let answers = tokio::task::spawn_blocking(move || discovery::browse_until(service_type, window, &enough))
            .await
            .map_err(|_| Failure::new("bonjour_error", "Bonjour worker stopped"))??;
        Ok(discovery::merge(answers))
    }
    #[cfg(not(any(target_vendor = "apple", windows)))]
    {
        let _ = (service_type, window, enough);
        Err(Failure::new("unsupported_platform", "native Bonjour discovery needs macOS, iOS or Windows"))
    }
}

/// Connects to the first reachable endpoint, each attempt bounded.
pub async fn connect_any(endpoints: &[SocketAddr]) -> Result<(TcpStream, SocketAddr), Failure> {
    let mut last = Failure::new("not_found", "no address to connect to");
    for endpoint in endpoints.iter().take(MAX_ENDPOINTS) {
        match within(CONNECT_SECONDS, "connecting to the Apple TV", async {
            TcpStream::connect(endpoint).await.map_err(|e| Failure::new("unreachable", format!("connection refused or unreachable ({})", e.kind())))
        })
        .await
        {
            Ok(stream) => {
                let _ = stream.set_nodelay(true);
                return Ok((stream, *endpoint));
            }
            Err(failure) => last = failure,
        }
    }
    Err(last)
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

/// Explicit PIN pairing with the Apple TV that `target` names.
pub async fn pair<F, Fut>(
    report: &mut Report,
    store: &Store,
    target: &str,
    host_name: &str,
    replace: bool,
    window: Duration,
    pin: F,
) -> Result<PairingRecord, Failure>
where
    F: FnOnce() -> Fut,
    Fut: Future<Output = Result<String, Failure>>,
{
    let services = report.stage("discovery", discover(MANUAL_PAIRING, window)).await?;
    report.set("candidates", json!(services.iter().take(diagnostics::MAX_DEVICES).map(Service::summary).collect::<Vec<_>>()));
    let service = discovery::pairing_target(&services, target)?;
    report.set("target", service.summary());

    // Refuse before touching the device if we already hold a pairing for it.
    if !replace {
        for record in store.list()?.into_iter().flatten() {
            let proves = match (service.txt("identifier"), service.txt("authtag")) {
                (Some(id), Some(tag)) => idevice::remote_pairing::PeerDevice::validate_auth_tag(&record.peer.alt_irk, id, tag),
                _ => false,
            };
            if proves {
                return Err(Failure::new("already_paired", format!("already paired as record {}; pass --replace to pair again", record.id())));
            }
        }
    }

    let (stream, _) = report.stage("connect", connect_any(&service.endpoints())).await?;
    let mut channel = Channel::new(stream);
    let host = HostIdentity::generate();
    let outcome = async {
        report.stage("handshake", channel.handshake()).await?;
        report.stage("pair_setup", channel.pair_setup(&host, host_name, pin)).await
    }
    .await;
    report.set("wire", channel.wire());
    let peer = outcome?;
    drop(channel);
    let record = PairingRecord { host, peer, created: now() };
    report.stage("store", async { store.save(&record, replace) }).await?;
    report.set("record", record.summary());
    Ok(record)
}

/// Picks a stored record by id or by device name; must be unique.
pub fn find_record(store: &Store, selector: Option<&str>) -> Result<PairingRecord, Failure> {
    let records: Vec<PairingRecord> = store.list()?.into_iter().flatten().collect();
    let mut matching: Vec<PairingRecord> = match selector {
        Some(s) => records.into_iter().filter(|r| r.id() == s || r.peer.name == s).collect(),
        None => records,
    };
    match matching.len() {
        0 => Err(Failure::new("not_paired", "no saved Apple TV pairing matches; pair explicitly first")),
        1 => Ok(matching.remove(0)),
        n => Err(Failure::new("ambiguous_target", format!("{n} saved pairings match; pass --device with a record id"))),
    }
}

fn property(handshake: &RsdHandshake, key: &str) -> Option<String> {
    handshake.properties.get(key).and_then(plist::Value::as_string).map(diagnostics::field)
}

/// UDIDs are 40 hex digits (older devices) or `XXXXXXXX-XXXXXXXXXXXXXXXX`.
pub fn valid_udid(udid: &str) -> bool {
    let hex = |s: &str| !s.is_empty() && s.bytes().all(|b| b.is_ascii_hexdigit());
    match udid.split_once('-') {
        Some((a, b)) => a.len() == 8 && b.len() == 16 && hex(a) && hex(b),
        None => udid.len() == 40 && hex(udid),
    }
}

/// Checks the identity RSD reports over the authenticated tunnel against the
/// paired device. Device class, product and UDID are mandatory, and the UDID
/// must equal the one the device gave at pairing (hex case is not significant).
pub fn device_summary(handshake: &RsdHandshake, record: &PairingRecord) -> Result<Value, Failure> {
    let missing = |key: &str| Failure::new("peer_identity_incomplete", format!("RSD did not report {key}"));
    let class = property(handshake, "DeviceClass").ok_or_else(|| missing("DeviceClass"))?;
    let product = property(handshake, "ProductType").ok_or_else(|| missing("ProductType"))?;
    if class != "AppleTV" || !crate::is_apple_tv(Some(&class), Some(&product)) {
        return Err(Failure::new("unsupported_device", "the tunnel reached a device that is not an Apple TV"));
    }
    let udid = handshake
        .properties
        .get("UniqueDeviceID")
        .and_then(plist::Value::as_string)
        .ok_or_else(|| missing("UniqueDeviceID"))?;
    if !valid_udid(udid) {
        return Err(Failure::new("peer_identity_incomplete", "RSD reported a malformed UniqueDeviceID"));
    }
    if !valid_udid(&record.peer.udid) {
        return Err(Failure::new("storage_incomplete", "the saved pairing has no device UDID; pair again with --replace"));
    }
    if !udid.eq_ignore_ascii_case(&record.peer.udid) {
        return Err(Failure::new("peer_identity_mismatch", "RSD reports a different device than the one paired"));
    }
    // OSVersion and HWModel are what tvOS RSD publishes; the lockdown names
    // are accepted as fallbacks.
    let first = |keys: &[&str]| keys.iter().find_map(|k| property(handshake, k));
    Ok(json!({
        "name": diagnostics::field(&record.peer.name),
        "name_source": "saved_pairing",
        "device_class": class,
        "product_type": product,
        "product_name": first(&["ProductName"]),
        "tvos_version": first(&["OSVersion", "ProductVersion"]),
        "build": first(&["BuildVersion"]),
        "hardware_model": first(&["HWModel", "HardwareModel"]),
        "udid": diagnostics::field(udid),
        "rsd_services": handshake.services.len(),
    }))
}

/// An authenticated session with a paired Apple TV. The control connection
/// stays open for as long as the tunnel is used.
pub struct Device {
    _control: Channel<TcpStream>,
    pub adapter: AdapterHandle,
    pub handshake: RsdHandshake,
    pub summary: Value,
}

/// Reconnects with a saved pairing (never pairs) and opens the tunnel and RSD.
/// A fresh cached endpoint is tried first; if it fails for any reason it is
/// dropped and the device is rediscovered. Either way the peer must pass
/// pair-verify and the RSD identity check, and only then is the endpoint cached.
pub async fn open(report: &mut Report, store: &Store, record: &PairingRecord, window: Duration) -> Result<Device, Failure> {
    report.set("record", record.summary());
    let id = record.id();
    if let Some(cached) = store.cached_endpoints(&id, now()) {
        match establish(report, record, &cached).await {
            Ok((device, endpoint)) => {
                report.set("endpoint", json!({"source": "cache", "port": endpoint.port()}));
                let _ = store.save_endpoints(&id, &reorder(&cached, endpoint), now());
                return Ok(device);
            }
            Err(failure) => {
                store.forget_endpoints(&id);
                report.set("endpoint_cache", json!({"discarded": failure.code}));
            }
        }
    }
    let alt_irk = record.peer.alt_irk;
    let services = report.stage("discovery", discover_until(TUNNEL, window, move |a| discovery::proves_identity(a, &alt_irk))).await?;
    let service = discovery::tunnel_target(&services, &record.peer.alt_irk)?;
    let endpoints = service.endpoints();
    let (device, endpoint) = establish(report, record, &endpoints).await?;
    report.set("endpoint", json!({"source": "discovery", "port": service.port, "addresses": service.addresses.len()}));
    let _ = store.save_endpoints(&id, &reorder(&endpoints, endpoint), now());
    Ok(device)
}

fn reorder(endpoints: &[SocketAddr], first: SocketAddr) -> Vec<SocketAddr> {
    std::iter::once(first).chain(endpoints.iter().copied().filter(|e| *e != first)).collect()
}

async fn establish(report: &mut Report, record: &PairingRecord, endpoints: &[SocketAddr]) -> Result<(Device, SocketAddr), Failure> {
    let (stream, endpoint) = report.stage("connect", connect_any(endpoints)).await?;
    let mut channel = Channel::new(stream);
    let outcome = async {
        report.stage("handshake", channel.handshake()).await?;
        report.stage("pair_verify", channel.pair_verify(record)).await?;
        report.stage("create_listener", channel.create_listener()).await
    }
    .await;
    report.set("wire", channel.wire());
    let port = outcome?;
    let key = channel.session_key().expect("verified").to_vec();

    let mut tunnel_endpoint = endpoint;
    tunnel_endpoint.set_port(port);
    let tunnel = report
        .stage("tunnel", async {
            let stream = within(CONNECT_SECONDS, "connecting to the tunnel", async {
                TcpStream::connect(tunnel_endpoint).await.map_err(|e| Failure::new("unreachable", format!("tunnel port unreachable ({})", e.kind())))
            })
            .await?;
            within(STEP_SECONDS, "TLS-PSK tunnel", async {
                idevice::remote_pairing::connect_tls_psk_tunnel_native(stream, &key)
                    .await
                    .map_err(|e| Failure::transport("TLS-PSK tunnel", e))
            })
            .await
        })
        .await?;
    drop(key);

    let parse = |text: &str| text.parse::<IpAddr>().map_err(|_| Failure::malformed("tunnel address is invalid"));
    let client_ip = parse(&tunnel.info.client_address)?;
    let server_ip = parse(&tunnel.info.server_address)?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;
    if rsd_port == 0 {
        return Err(Failure::malformed("tunnel did not announce an RSD port"));
    }
    let mut adapter = idevice::tcp::adapter::Adapter::new(Box::new(tunnel.into_inner()), client_ip, server_ip);
    adapter.set_mss(mtu.saturating_sub(60).max(536));
    let mut adapter = adapter.to_async_handle();

    let handshake = report
        .stage("rsd", within(STEP_SECONDS, "RSD handshake", async {
            let stream = adapter.connect(rsd_port).await.map_err(|e| Failure::transport("RSD connection", e))?;
            RsdHandshake::new(stream).await.map_err(|e| Failure::transport("RSD handshake", e))
        }))
        .await?;
    let summary = device_summary(&handshake, record)?;
    Ok((Device { _control: channel, adapter, handshake, summary }, endpoint))
}

/// Reads the application inventory, optionally for specific bundle ids.
pub async fn lookup(device: &mut Device, bundle_ids: Option<Vec<String>>) -> Result<std::collections::HashMap<String, plist::Value>, Failure> {
    within(60, "application inventory", async {
        let mut proxy = InstallationProxyClient::connect_rsd(&mut device.adapter, &mut device.handshake)
            .await
            .map_err(|e| Failure::transport("Installation Proxy", e))?;
        proxy.get_apps(Some("Any"), bundle_ids).await.map_err(|e| Failure::transport("Installation Proxy lookup", e))
    })
    .await
}

/// Reconnects, reports device information and the application inventory.
// Presentation metadata only. A failed optional lookup cannot invalidate
// an authenticated connection, nor change a pairing record or device ID.
async fn refresh_live_display_name(device: &mut Device) {
    use idevice::{lockdown::LockdownClient, RsdService};

    fn safe_name(raw: &str) -> Option<String> {
        let raw = raw.trim();
        if raw.is_empty() || raw.chars().any(char::is_control) {
            return None;
        }
        let name = diagnostics::field(raw);
        if name.trim().is_empty() { None } else { Some(name) }
    }

    // GetValue is read-only and travels inside the already verified tunnel.
    // The deadline covers both service connection and the actual request.
    let live = tokio::time::timeout(Duration::from_millis(1500), async {
        let mut client = LockdownClient::connect_rsd(
            &mut device.adapter, &mut device.handshake,
        ).await.ok()?;
        let value = client.get_value(Some("DeviceName"), None).await.ok()?;
        value.as_string().and_then(safe_name)
    }).await.ok().flatten();

    let candidate = live.map(|name| (name, "remote_lockdown"))
        .or_else(|| device.handshake.properties.get("DeviceName")
            .and_then(plist::Value::as_string).and_then(safe_name)
            .map(|name| (name, "rsd")));
    if let Some((name, source)) = candidate {
        device.summary["name"] = json!(name);
        device.summary["name_source"] = json!(source);
    }
}

pub async fn inspect(report: &mut Report, store: &Store, record: &PairingRecord, window: Duration) -> Result<(), Failure> {
    let mut device = open(report, store, record, window).await?;
    refresh_live_display_name(&mut device).await;
    report.set("device", device.summary.clone());
    let apps = report.stage("inventory", lookup(&mut device, None)).await?;
    report.set("inventory", diagnostics::inventory(&apps));
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::tests::sample_record;
    use std::collections::HashMap;

    fn handshake(pairs: &[(&str, &str)]) -> RsdHandshake {
        RsdHandshake {
            services: HashMap::new(),
            protocol_version: 7,
            properties: pairs.iter().map(|(k, v)| (k.to_string(), plist::Value::String(v.to_string()))).collect(),
            uuid: String::new(),
        }
    }

    #[test]
    fn rsd_identity_must_match_the_paired_apple_tv() {
        let record = sample_record("device-z");
        let good = [("DeviceClass", "AppleTV"), ("ProductType", "AppleTV11,1"), ("OSVersion", "26.1"), ("HWModel", "J305AP"), ("UniqueDeviceID", "00008110-000000000000001e")];
        let summary = device_summary(&handshake(&good), &record).unwrap();
        assert_eq!(summary["tvos_version"], json!("26.1"));
        assert_eq!(summary["hardware_model"], json!("J305AP"));
        assert_eq!(summary["product_type"], json!("AppleTV11,1"));
        let mut other = good;
        other[4] = ("UniqueDeviceID", "00008110-00000000000000FF");
        assert_eq!(device_summary(&handshake(&other), &record).unwrap_err().code, "peer_identity_mismatch");
        // Every identity field is mandatory.
        for skip in ["DeviceClass", "ProductType", "UniqueDeviceID"] {
            let partial: Vec<(&str, &str)> = good.iter().copied().filter(|(k, _)| *k != skip).collect();
            assert_eq!(device_summary(&handshake(&partial), &record).unwrap_err().code, "peer_identity_incomplete", "{skip}");
        }
        let mut malformed = good;
        malformed[4] = ("UniqueDeviceID", "not-a-udid");
        assert_eq!(device_summary(&handshake(&malformed), &record).unwrap_err().code, "peer_identity_incomplete");
        let mut no_udid = sample_record("device-y");
        no_udid.peer.udid.clear();
        assert_eq!(device_summary(&handshake(&good), &no_udid).unwrap_err().code, "storage_incomplete");
        let mut wrong_class = good;
        wrong_class[0] = ("DeviceClass", "AudioAccessory");
        assert_eq!(device_summary(&handshake(&wrong_class), &record).unwrap_err().code, "unsupported_device");

        let iphone = [("DeviceClass", "iPhone"), ("ProductType", "iPhone16,2")];
        assert_eq!(device_summary(&handshake(&iphone), &record).unwrap_err().code, "unsupported_device");
        assert_eq!(device_summary(&handshake(&[]), &record).unwrap_err().code, "peer_identity_incomplete");
    }

    #[tokio::test]
    async fn unreachable_endpoints_fail_quickly() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let closed = listener.local_addr().unwrap();
        drop(listener);
        let failure = connect_any(&[closed]).await.unwrap_err();
        assert_eq!(failure.code, "unreachable");
        assert_eq!(connect_any(&[]).await.unwrap_err().code, "not_found");
    }

    #[test]
    fn record_selection_is_unique() {
        let dir = crate::store::tests::temp_dir("select");
        let store = Store::open(&dir).unwrap();
        assert_eq!(find_record(&store, None).unwrap_err().code, "not_paired");
        let a = sample_record("device-1");
        let b = sample_record("device-2");
        store.save(&a, false).unwrap();
        assert_eq!(find_record(&store, None).unwrap().id(), a.id());
        store.save(&b, false).unwrap();
        assert_eq!(find_record(&store, None).unwrap_err().code, "ambiguous_target");
        assert_eq!(find_record(&store, Some("Living Room")).unwrap_err().code, "ambiguous_target");
        assert_eq!(find_record(&store, Some(&b.id())).unwrap().id(), b.id());
    }
}
