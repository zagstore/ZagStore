//! Windows multicast DNS transport. Network advertisements remain untrusted:
//! the shared RemotePairing code must authenticate pairing and verify the peer.

use std::collections::{BTreeMap, HashSet};
use std::net::IpAddr;
use std::time::{Duration, Instant};

use mdns_sd::{ScopedIp, ServiceDaemon, ServiceEvent, TxtProperties};

use super::{Answer, MANUAL_PAIRING, TUNNEL};
use crate::Failure;

const MAX_ANSWERS: usize = 64;
const MAX_ADDRESSES: usize = 32;
const MAX_TXT: usize = 4096;

fn decode(
    service_type: &str, domain: &str, fullname: &str, host: &str, port: u16,
    properties: &TxtProperties, advertised: &HashSet<ScopedIp>,
) -> Vec<Answer> {
    let Some(instance) = fullname.strip_suffix(domain).and_then(|s| s.strip_suffix('.')) else {
        return Vec::new();
    };
    if instance.is_empty() || instance.len() > 255 || host.len() > 255
        || !host.to_ascii_lowercase().ends_with(".local.") || port == 0 {
        return Vec::new();
    }
    let mut txt = Vec::new();
    for property in properties.iter() {
        let key = property.key();
        let value = property.val();
        let length = key.len() + value.map_or(0, |v| v.len() + 1);
        if key.is_empty() || key.contains('=') || length > 255 || txt.len() + length + 1 > MAX_TXT {
            return Vec::new();
        }
        txt.push(length as u8);
        txt.extend_from_slice(key.as_bytes());
        if let Some(value) = value {
            txt.push(b'=');
            txt.extend_from_slice(value);
        }
    }
    let mut addresses: BTreeMap<u32, Vec<IpAddr>> = BTreeMap::new();
    if advertised.len() > MAX_ADDRESSES {
        return Vec::new();
    }
    for address in advertised {
        let ip = address.to_ip_addr();
        if ip.is_loopback() || ip.is_unspecified() || ip.is_multicast() {
            continue;
        }
        let interface = match address {
            ScopedIp::V6(v6) if v6.addr().is_unicast_link_local() => {
                if v6.scope_id().index == 0 { continue; }
                v6.scope_id().index
            }
            _ => 0,
        };
        addresses.entry(interface).or_default().push(ip);
    }
    addresses.into_iter().map(|(interface, mut addresses)| {
        addresses.sort();
        addresses.dedup();
        Answer {
            service_type: service_type.to_owned(), instance: instance.to_owned(),
            interface, host: host.to_owned(), port, txt: txt.clone(), addresses,
        }
    }).collect()
}

pub fn browse_until(
    service_type: &str, window: Duration, _enough: &dyn Fn(&Answer) -> bool,
) -> Result<Vec<Answer>, Failure> {
    if !matches!(service_type, MANUAL_PAIRING | TUNNEL) {
        return Err(Failure::new("invalid_argument", "unsupported Bonjour service"));
    }
    let error = || Failure::new("bonjour_error", "Apple TV discovery failed; check local network access");
    let domain = format!("{service_type}.local.");
    let daemon = ServiceDaemon::new().map_err(|_| error())?;
    let result = (|| {
        let receiver = daemon.browse(&domain).map_err(|_| error())?;
        let until = Instant::now() + window;
        let mut answers: Vec<Answer> = Vec::new();
        // Collect the full interval so disagreeing hosts cannot race the
        // first reply. Keep conflicting identities for the shared selector.
        loop {
            let left = until.saturating_duration_since(Instant::now());
            if left.is_zero() { break; }
            match receiver.recv_timeout(left) {
                Ok(ServiceEvent::ServiceResolved(service)) => {
                    for answer in decode(service_type, &domain, service.get_fullname(), service.get_hostname(),
                                         service.get_port(), service.get_properties(), service.get_addresses()) {
                        if !answers.contains(&answer) {
                            if answers.len() == MAX_ANSWERS {
                                return Err(Failure::new("ambiguous_target", "too many Apple TV advertisements"));
                            }
                            answers.push(answer);
                        }
                    }
                }
                Ok(ServiceEvent::ServiceRemoved(_, fullname)) => {
                    answers.retain(|entry| format!("{}.{domain}", entry.instance) != fullname);
                }
                Err(_) => break,
                _ => {}
            }
        }
        Ok(answers)
    })();
    let _ = daemon.shutdown();
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use mdns_sd::{InterfaceId, ScopedIpV4};

    #[test]
    fn local_service_binding_preserves_instance_and_txt() {
        let domain = format!("{MANUAL_PAIRING}.local.");
        let fullname = format!("Living Room.{domain}");
        let addresses = [ScopedIp::V4(ScopedIpV4::new("192.168.5.20".parse().unwrap(), InterfaceId::default()))]
            .into_iter().collect();
        let txt = TxtProperties::default();
        let answers = decode(MANUAL_PAIRING, &domain, &fullname, "appletv.local.", 49152, &txt, &addresses);
        assert_eq!(answers[0].instance, "Living Room");
        assert_eq!(answers[0].port, 49152);
        assert_eq!(answers[0].addresses, ["192.168.5.20".parse::<IpAddr>().unwrap()]);
        assert!(decode(MANUAL_PAIRING, &domain, &fullname, "outside.example.", 49152, &txt, &addresses).is_empty());
    }
}
