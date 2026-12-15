//! ZAG_UNIFIED_DISCOVERY_V2: resolve local Bonjour candidates against existing system trust.
//! TXT matching is only a discovery hint. Every row is subsequently authenticated
//! with the existing pinned TLS, UDID check and encrypted heartbeat.
use idevice::{pairing_file::PairingFile, usbmuxd::UsbmuxdAddr};
use mdns_sd::{ServiceDaemon, ServiceEvent, ScopedIp};
use serde_json::{json, Value};
use std::{collections::{BTreeMap, BTreeSet}, time::{Duration, Instant}};
const SERVICE: &str = "_apple-mobdev2._tcp.local.";

fn normalize_mac(s: &str) -> Option<String> {
    let value: String = s.chars().filter(|c| *c != ':' && *c != '-').collect();
    (value.len() == 12 && value.bytes().all(|c| c.is_ascii_hexdigit())).then(|| value.to_ascii_lowercase())
}
fn matches_record(fullname: &str, identifier: Option<&str>, tags: &[&[u8]], mac: &str, host: &str) -> bool {
    let named = fullname.split_once('@').and_then(|(part, _)| normalize_mac(part))
        .zip(normalize_mac(mac)).is_some_and(|(a,b)| a == b);
    let tagged = !host.is_empty() && identifier.is_some_and(|id|
        !id.is_empty() && id.len() <= 255 && idevice::mdns::txt_record_matches(host.as_bytes(), id.as_bytes(), tags));
    named || tagged
}

fn browse_daemon(records: &[(String, PairingFile)]) -> Result<Value, String> {
    let daemon = ServiceDaemon::new().map_err(|_| "bonjour_init".to_owned())?;
    let result = (|| {
        let receiver = daemon.browse(SERVICE).map_err(|_| "bonjour_browse".to_owned())?;
        let deadline = Instant::now() + Duration::from_secs(6);
        let mut services = BTreeMap::new();
        while let Some(left) = deadline.checked_duration_since(Instant::now()) {
            match receiver.recv_timeout(left) {
                Ok(ServiceEvent::ServiceResolved(service)) => {
                    if services.len() >= 128 && !services.contains_key(service.get_fullname()) { continue; }
                    services.insert(service.get_fullname().to_owned(), service);
                }
                Ok(ServiceEvent::ServiceRemoved(_, name)) => { services.remove(&name); }
                Err(_) => break,
                _ => {}
            }
        }
        let mut by_endpoint: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
        let mut addresses = BTreeSet::new();
        for service in services.values() {
            if !service.get_hostname().to_ascii_lowercase().ends_with(".local.") || service.get_addresses().len() > 32 { continue; }
            let identifier = service.get_properties().iter().find(|p| p.key().eq_ignore_ascii_case("identifier"))
                .and_then(|p| p.val()).and_then(|v| std::str::from_utf8(v).ok());
            let tags: Vec<&[u8]> = service.get_properties().iter().filter(|p| p.key().eq_ignore_ascii_case("authTag"))
                .filter_map(|p| p.val()).take(64).collect();
            let ids: Vec<_> = records.iter().filter(|(_,p)| matches_record(service.get_fullname(),identifier,&tags,&p.wifi_mac_address,&p.host_id)).map(|(id,_)| id.clone()).collect();
            for addr in service.get_addresses() {
                let endpoint = match addr {
                    ScopedIp::V6(v6) if v6.addr().is_unicast_link_local() => format!("{}%{}",v6.addr(),v6.scope_id().index),
                    _ => addr.to_ip_addr().to_string(),
                };
                if super::windows_direct::target_ip(&format!("direct-wifi@{endpoint}")).is_none() { continue; }
                addresses.insert(endpoint.clone());
                by_endpoint.entry(endpoint).or_default().extend(ids.iter().cloned());
            }
        }
        let mut rows = Vec::new();
        for (endpoint, ids) in by_endpoint {
            // Shared/conflicting identifiers are not trusted. A later TLS check
            // is still mandatory even for a uniquely matched advertisement.
            if ids.len() == 1 {
                rows.push(json!({"udid":ids.iter().next(),"connection":format!("direct-wifi@{endpoint}")}));
            }
        }
        Ok(json!({"devices":rows.into_iter().take(128).collect::<Vec<_>>(),"addresses":addresses.into_iter().take(64).collect::<Vec<_>>()}))
    })();
    let _ = daemon.shutdown();
    result
}

pub async fn discover(ids: &[String]) -> Value {
    let mut records = Vec::new();
    let mut seen = BTreeSet::new();
    let record_deadline = Instant::now() + Duration::from_secs(8);
    for id in ids.iter().take(64) {
        if Instant::now() >= record_deadline { break; }
        if !super::windows_direct::valid_udid(id) || !seen.insert(id.to_ascii_lowercase()) { continue; }
        if super::require_no_pending_pairing_change(id).is_err() { continue; }
        let read = async { UsbmuxdAddr::default().connect(1).await?.get_pair_record(id).await };
        if let Ok(Ok(record)) = tokio::time::timeout(Duration::from_millis(750), read).await {
            if record.udid.as_ref().is_none_or(|v| v.eq_ignore_ascii_case(id)) { records.push((id.clone(),record)); }
        }
    }
    match tokio::task::spawn_blocking(move || browse(records)).await {
        Ok(Ok(value)) => value,
        _ => json!({"devices":[],"addresses":[],"diagnostic":"native_bonjour_unavailable"}),
    }
}

// Explicit USB user action. Existing trusted system pairing remains intact.
#[cfg(feature = "windows-native-install")]
pub async fn enable_wifi(id: &str) -> Result<Value, Box<dyn std::error::Error>> {
    let target = Some((id,"usb"));
    let _guard = super::lock_device_transaction(target,id,true)?;
    let provider = super::usb_pairing_target(target).await?;
    use idevice::provider::IdeviceProvider;
    let pairing = provider.get_pairing_file().await?;
    let mut lockdown = super::trusted_lockdown(&provider,&pairing).await?;
    super::verify_mobile_device(&mut lockdown).await?;
    if !lockdown.get_value(Some("UniqueDeviceID"),None).await?.as_string().is_some_and(|v| v.eq_ignore_ascii_case(id)) || pairing.udid.as_ref().is_some_and(|v| !v.eq_ignore_ascii_case(id)) {
        return Err("Wi-Fi configuration device identity mismatch".into());
    }
    const DOMAIN: &str = "com.apple.mobile.wireless_lockdown";
    const KEY: &str = "EnableWifiDebugging";
    if lockdown.get_value(Some(KEY),Some(DOMAIN)).await.ok().and_then(|v| v.as_boolean()) != Some(true) {
        lockdown.set_value(KEY,plist::Value::Boolean(true),Some(DOMAIN)).await?;
    }
    if lockdown.get_value(Some(KEY),Some(DOMAIN)).await?.as_boolean() != Some(true) { return Err("Wi-Fi debugging readback failed".into()); }
    Ok(json!({"enabled":true,"udid":id}))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn legacy_mac_and_modern_tag_match_only_known_record() {
        assert!(matches_record("AA:BB:CC:DD:EE:FF@phone._apple-mobdev2._tcp.local.",None,&[],"aa-bb-cc-dd-ee-ff","host"));
        assert!(!matches_record("AA:BB:CC:DD:EE:00@phone._apple-mobdev2._tcp.local.",None,&[],"aa-bb-cc-dd-ee-ff","host"));
        use base64::{Engine as _,engine::general_purpose::STANDARD};
        let tag=STANDARD.encode(idevice::mdns::derive_auth_tag(b"host",b"identifier"));
        assert!(matches_record("opaque",Some("identifier"),&[b"bad",tag.as_bytes()],"","host"));
        assert!(!matches_record("opaque",Some("identifier"),&[tag.as_bytes()],"","different"));
        assert!(!matches_record("opaque",Some("other"),&[tag.as_bytes()],"","host"));
    }
}

// ZAG_DIRECT_QUERY_V3
// Use temporary-port IPv4 queries alongside the system mDNS daemon. Neither
// advertisement source is an authentication authority.
#[path = "direct_mdns.rs"]
mod direct_mdns;
fn browse_direct(records: &[(String, PairingFile)]) -> Result<Value, String> {
    let services = direct_mdns::browse(SERVICE, Duration::from_secs(4)).map_err(|_| "direct_query_unavailable".to_owned())?;
    let mut by_endpoint: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    for service in services {
        let endpoint=service.address.to_string();
        if super::windows_direct::target_ip(&format!("direct-wifi@{endpoint}")).is_none() { continue; }
        let identifiers=direct_mdns::txt_values(&service.txt,"identifier");
        let identifier=if identifiers.len()==1 {std::str::from_utf8(&identifiers[0]).ok()}else{None};
        let tags=direct_mdns::txt_values(&service.txt,"authTag");
        let tags:Vec<&[u8]>=tags.iter().map(Vec::as_slice).collect();
        let ids=by_endpoint.entry(endpoint).or_default();
        for (id,pairing) in records {
            if matches_record(&service.instance,identifier,&tags,&pairing.wifi_mac_address,&pairing.host_id) { ids.insert(id.clone()); }
        }
    }
    let addresses:Vec<_>=by_endpoint.keys().take(64).cloned().collect();
    let rows:Vec<_>=by_endpoint.into_iter().filter_map(|(endpoint,ids)| {
        (ids.len()==1).then(||json!({"udid":ids.iter().next(),"connection":format!("direct-wifi@{endpoint}")}))
    }).take(128).collect();
    Ok(json!({"devices":rows,"addresses":addresses,"backend":"direct_query"}))
}
fn browse(records: Vec<(String, PairingFile)>) -> Result<Value, String> {
    // Prefer the direct IPv4 path when it has matches; the older daemon may
    // still discover IPv6 devices. Run both concurrently, never extending the
    // normal discovery interval by two full browse windows.
    let (direct,native)=std::thread::scope(|scope| {
        let d=scope.spawn(||browse_direct(&records));
        let n=browse_daemon(&records);
        (d.join().unwrap_or_else(|_|Err("direct_query_failed".into())),n)
    });
    if direct.is_err() && native.is_err(){return Err("both_discovery_backends_unavailable".into());}
    let mut endpoints:BTreeMap<String,BTreeSet<String>>=BTreeMap::new();
    let mut addresses=BTreeSet::new();
    for report in [direct,native].into_iter().flatten(){
        if let Some(rows)=report["addresses"].as_array(){for addr in rows.iter().filter_map(Value::as_str){addresses.insert(addr.to_owned());}}
        if let Some(rows)=report["devices"].as_array(){for row in rows{
            if let (Some(id),Some(transport))=(row["udid"].as_str(),row["connection"].as_str()){
                endpoints.entry(transport.to_owned()).or_default().insert(id.to_owned());
            }
        }}
    }
    let devices:Vec<_>=endpoints.into_iter().filter_map(|(transport,ids)|(ids.len()==1).then(||json!({"udid":ids.iter().next(),"connection":transport}))).take(128).collect();
    Ok(json!({"devices":devices,"addresses":addresses.into_iter().take(64).collect::<Vec<_>>(),"backend":"direct_query_and_daemon"}))
}
