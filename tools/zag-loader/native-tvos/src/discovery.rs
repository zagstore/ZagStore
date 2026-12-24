//! Bonjour discovery and target binding.
//!
//! Apple TVs publish two RemotePairing services:
//!
//! * `_remotepairing-manual-pairing._tcp`, named after the device and carrying
//!   `model`, `name` and `identifier`, used only for explicit PIN pairing;
//! * `_remotepairing._tcp`, under an opaque instance name, whose `authTag` is
//!   keyed by the device's altIRK, used for authenticated reconnection.
//!
//! The same instance appears once per interface and address family; records are
//! merged by service and instance before any target is chosen, and a target
//! must resolve to exactly one device.

use std::collections::BTreeMap;
use std::net::{IpAddr, SocketAddr, SocketAddrV6};

use serde_json::{json, Value};

use crate::{diagnostics, Failure};

pub const MANUAL_PAIRING: &str = "_remotepairing-manual-pairing._tcp";
pub const TUNNEL: &str = "_remotepairing._tcp";
const MAX_TXT_VALUE: usize = 256;

/// One resolved advertisement, merged across interfaces.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Service {
    pub service_type: String,
    pub instance: String,
    pub host: String,
    pub port: u16,
    pub txt: BTreeMap<String, String>,
    /// (address, interface index); IPv4 first.
    pub addresses: Vec<(IpAddr, u32)>,
}

impl Service {
    pub fn txt(&self, key: &str) -> Option<&str> {
        self.txt.get(key).map(String::as_str)
    }

    pub fn endpoints(&self) -> Vec<SocketAddr> {
        self.addresses
            .iter()
            .map(|(ip, interface)| match ip {
                IpAddr::V6(v6) if v6.segments()[0] & 0xffc0 == 0xfe80 => {
                    SocketAddr::V6(SocketAddrV6::new(*v6, self.port, 0, *interface))
                }
                ip => SocketAddr::new(*ip, self.port),
            })
            .collect()
    }

    /// Diagnostics view: no authTag, no raw TXT.
    pub fn summary(&self) -> Value {
        let model = self.txt("model").unwrap_or_default();
        json!({
            "service": self.service_type,
            "instance": diagnostics::field(&self.instance),
            "name": self.txt("name").map(diagnostics::field),
            "model": diagnostics::field(model),
            "identifier": self.txt("identifier").map(diagnostics::field),
            "eligible": crate::is_apple_tv(None, Some(model)) || (cfg!(windows) && self.service_type == MANUAL_PAIRING && model.is_empty()),
            "port": self.port,
            "addresses": self.addresses.len(),
        })
    }
}

/// A raw per-interface answer, before merging.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Answer {
    pub service_type: String,
    pub instance: String,
    pub interface: u32,
    pub host: String,
    pub port: u16,
    pub txt: Vec<u8>,
    pub addresses: Vec<IpAddr>,
}

/// Parses a DNS TXT record (length-prefixed `key=value` strings). Keys are
/// case-insensitive; the first occurrence wins; oversized values are dropped.
pub fn parse_txt(bytes: &[u8]) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    let mut offset = 0;
    while offset < bytes.len() {
        let len = bytes[offset] as usize;
        let Some(entry) = bytes.get(offset + 1..offset + 1 + len) else { break };
        offset += 1 + len;
        let Ok(entry) = std::str::from_utf8(entry) else { continue };
        let (key, value) = entry.split_once('=').unwrap_or((entry, ""));
        if key.is_empty() || value.len() > MAX_TXT_VALUE {
            continue;
        }
        out.entry(key.to_ascii_lowercase()).or_insert_with(|| value.to_owned());
    }
    out
}

/// Merges per-interface answers into one `Service` per (type, instance).
/// Conflicting answers for one instance (different port or TXT) are kept
/// apart so a spoofed duplicate cannot silently replace the real one.
pub fn merge(answers: Vec<Answer>) -> Vec<Service> {
    let mut services: Vec<Service> = Vec::new();
    for answer in answers {
        let txt = parse_txt(&answer.txt);
        let existing = services.iter_mut().find(|s| {
            s.service_type == answer.service_type && s.instance == answer.instance && s.port == answer.port
                && s.txt == txt && (!cfg!(windows) || s.host.eq_ignore_ascii_case(&answer.host))
        });
        let service = match existing {
            Some(service) => service,
            None => {
                services.push(Service {
                    service_type: answer.service_type.clone(),
                    instance: answer.instance.clone(),
                    host: answer.host.clone(),
                    port: answer.port,
                    txt,
                    addresses: Vec::new(),
                });
                services.last_mut().expect("just pushed")
            }
        };
        for ip in answer.addresses {
            let scoped = cfg!(windows) && matches!(ip, IpAddr::V6(v6) if v6.is_unicast_link_local());
            if !service.addresses.iter().any(|(known, interface)| *known == ip && (!scoped || *interface == answer.interface)) {
                service.addresses.push((ip, answer.interface));
            }
        }
    }
    for service in &mut services {
        service.addresses.sort_by_key(|(ip, _)| ip.is_ipv6());
    }
    services
}

/// Picks the Apple TV to pair with. `target` matches the instance name, the
/// advertised `name`, or the advertised `identifier`, exactly.
pub fn pairing_target<'a>(services: &'a [Service], target: &str) -> Result<&'a Service, Failure> {
    let matches: Vec<&Service> = services
        .iter()
        .filter(|s| s.service_type == MANUAL_PAIRING)
        .filter(|s| s.instance == target || s.txt("name") == Some(target) || s.txt("identifier") == Some(target))
        .collect();
    let service = match matches.as_slice() {
        [] => return Err(Failure::new("not_found", "no Apple TV offering PIN pairing matches the target; open Settings › Remotes and Devices › Remote App and Devices on the Apple TV")),
        [one] => *one,
        _ => return Err(Failure::new("ambiguous_target", format!("{} different devices match the target; use the advertised identifier", matches.len()))),
    };
    if !crate::is_apple_tv(None, service.txt("model")) && !(cfg!(windows) && service.txt("model").unwrap_or_default().is_empty()) {
        return Err(Failure::new("unsupported_device", format!("the target is not an Apple TV ({})", diagnostics::field(service.txt("model").unwrap_or("unknown model")))));
    }
    if service.addresses.is_empty() {
        return Err(Failure::new("not_found", "the Apple TV was found but none of its addresses resolved"));
    }
    Ok(service)
}

/// Finds the tunnel service published by the paired device: its `authTag`
/// must validate with the device's stored altIRK.
pub fn tunnel_target<'a>(services: &'a [Service], alt_irk: &[u8; 16]) -> Result<&'a Service, Failure> {
    let matches: Vec<&Service> = services
        .iter()
        .filter(|s| s.service_type == TUNNEL && !s.addresses.is_empty())
        .filter(|s| match (s.txt("identifier"), s.txt("authtag")) {
            (Some(identifier), Some(tag)) => idevice::remote_pairing::PeerDevice::validate_auth_tag(alt_irk, identifier, tag),
            _ => false,
        })
        .collect();
    let Some(first) = matches.first() else {
        return Err(Failure::new("not_found", "the paired Apple TV is not advertising RemotePairing; make sure it is awake and on this network"));
    };
    // Stale and fresh instances of one device share its host name; different
    // hosts proving the same identity mean a replay, so nothing is chosen.
    if matches.iter().any(|s| !s.host.eq_ignore_ascii_case(&first.host)) {
        return Err(Failure::new("ambiguous_target", "advertisements on different hosts claim the paired Apple TV's identity"));
    }
    Ok(matches.iter().max_by_key(|s| s.addresses.len()).copied().unwrap_or(first))
}

/// True when a tunnel answer proves, through its `authTag`, that it comes from
/// the device whose altIRK is given. Used to end browsing early; selection
/// still goes through [`tunnel_target`].
pub fn proves_identity(answer: &Answer, alt_irk: &[u8; 16]) -> bool {
    let txt = parse_txt(&answer.txt);
    answer.service_type == TUNNEL
        && !answer.addresses.is_empty()
        && match (txt.get("identifier"), txt.get("authtag")) {
            (Some(identifier), Some(tag)) => idevice::remote_pairing::PeerDevice::validate_auth_tag(alt_irk, identifier, tag),
            _ => false,
        }
}

#[cfg(target_vendor = "apple")]
pub use dnssd::{browse, browse_until};

#[cfg(any(windows, test))]
#[cfg_attr(not(windows), allow(dead_code))]
#[path = "windows_discovery.rs"]
mod windows;
#[cfg(windows)]
pub use windows::browse_until;

/// The system Bonjour client (`dns_sd.h`, part of libSystem on macOS and iOS).
#[cfg(target_vendor = "apple")]
mod dnssd {
    use std::collections::HashSet;
    use std::ffi::{c_char, c_void, CStr, CString};
    use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
    use std::time::{Duration, Instant};

    use super::Answer;
    use crate::Failure;

    type Ref = *mut c_void;
    const FLAG_MORE_COMING: u32 = 0x1;
    const FLAG_ADD: u32 = 0x2;
    const PROTOCOL_IPV4_IPV6: u32 = 0x1 | 0x2;
    const MAX_INSTANCES: usize = 64;

    type BrowseReply = extern "C" fn(Ref, u32, u32, i32, *const c_char, *const c_char, *const c_char, *mut c_void);
    type ResolveReply = extern "C" fn(Ref, u32, u32, i32, *const c_char, *const c_char, u16, u16, *const u8, *mut c_void);
    type AddrReply = extern "C" fn(Ref, u32, u32, i32, *const c_char, *const libc::sockaddr, u32, *mut c_void);

    extern "C" {
        fn DNSServiceBrowse(r: *mut Ref, flags: u32, interface: u32, regtype: *const c_char, domain: *const c_char, cb: BrowseReply, ctx: *mut c_void) -> i32;
        fn DNSServiceResolve(r: *mut Ref, flags: u32, interface: u32, name: *const c_char, regtype: *const c_char, domain: *const c_char, cb: ResolveReply, ctx: *mut c_void) -> i32;
        fn DNSServiceGetAddrInfo(r: *mut Ref, flags: u32, interface: u32, protocol: u32, host: *const c_char, cb: AddrReply, ctx: *mut c_void) -> i32;
        fn DNSServiceRefSockFD(r: Ref) -> i32;
        fn DNSServiceProcessResult(r: Ref) -> i32;
        fn DNSServiceRefDeallocate(r: Ref);
    }

    /// Owns one DNS-SD operation and its callback state.
    struct Operation<T> {
        handle: Ref,
        state: Box<T>,
    }

    impl<T> Drop for Operation<T> {
        fn drop(&mut self) {
            if !self.handle.is_null() {
                unsafe { DNSServiceRefDeallocate(self.handle) };
            }
        }
    }

    impl<T: Pending> Operation<T> {
        /// Processes results until `deadline` or until the state says it is done.
        fn run(&mut self, deadline: Instant) -> Result<(), Failure> {
            let fd = unsafe { DNSServiceRefSockFD(self.handle) };
            if fd < 0 {
                return Err(Failure::new("bonjour_error", "Bonjour returned no socket"));
            }
            while !self.state.done() {
                let left = deadline.saturating_duration_since(Instant::now());
                if left.is_zero() {
                    break;
                }
                let mut poll = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
                let ready = unsafe { libc::poll(&mut poll, 1, left.as_millis().min(i32::MAX as u128) as i32) };
                if ready < 0 {
                    if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                        continue;
                    }
                    return Err(Failure::new("bonjour_error", "waiting for Bonjour failed"));
                }
                if ready == 0 {
                    break;
                }
                let status = unsafe { DNSServiceProcessResult(self.handle) };
                if status != 0 {
                    return Err(Failure::new("bonjour_error", format!("Bonjour error {status}")));
                }
            }
            Ok(())
        }
    }

    trait Pending {
        fn done(&self) -> bool;
    }

    fn start<T>(state: T, begin: impl FnOnce(*mut Ref, *mut c_void) -> i32) -> Result<Operation<T>, Failure> {
        let mut op = Operation { handle: std::ptr::null_mut(), state: Box::new(state) };
        let ctx = &mut *op.state as *mut T as *mut c_void;
        let status = begin(&mut op.handle, ctx);
        if status != 0 || op.handle.is_null() {
            op.handle = std::ptr::null_mut();
            return Err(Failure::new("bonjour_error", format!("Bonjour request failed ({status}); is Local Network access allowed?")));
        }
        Ok(op)
    }

    unsafe fn text(ptr: *const c_char) -> Option<String> {
        (!ptr.is_null()).then(|| CStr::from_ptr(ptr).to_string_lossy().into_owned())
    }

    // Browse: (instance, interface, domain) adds; removals drop the entry.
    #[derive(Default)]
    struct Browse {
        found: Vec<(String, u32, String)>,
        failed: Option<i32>,
    }
    impl Pending for Browse {
        fn done(&self) -> bool {
            self.failed.is_some() || self.found.len() >= MAX_INSTANCES
        }
    }
    extern "C" fn on_browse(_: Ref, flags: u32, interface: u32, error: i32, name: *const c_char, _: *const c_char, domain: *const c_char, ctx: *mut c_void) {
        let state = unsafe { &mut *(ctx as *mut Browse) };
        if error != 0 {
            state.failed = Some(error);
            return;
        }
        let (Some(name), Some(domain)) = (unsafe { text(name) }, unsafe { text(domain) }) else { return };
        let key = (name, interface, domain);
        if flags & FLAG_ADD != 0 {
            if !state.found.contains(&key) {
                state.found.push(key);
            }
        } else {
            state.found.retain(|k| *k != key);
        }
    }

    #[derive(Default)]
    struct Resolve {
        result: Option<(String, u16, Vec<u8>)>,
        failed: bool,
    }
    impl Pending for Resolve {
        fn done(&self) -> bool {
            self.failed || self.result.is_some()
        }
    }
    extern "C" fn on_resolve(_: Ref, _: u32, _: u32, error: i32, _: *const c_char, host: *const c_char, port: u16, txt_len: u16, txt: *const u8, ctx: *mut c_void) {
        let state = unsafe { &mut *(ctx as *mut Resolve) };
        if error != 0 {
            state.failed = true;
            return;
        }
        let Some(host) = (unsafe { text(host) }) else { return };
        let txt = if txt.is_null() { Vec::new() } else { unsafe { std::slice::from_raw_parts(txt, txt_len as usize) }.to_vec() };
        state.result = Some((host, u16::from_be(port), txt));
    }

    #[derive(Default)]
    struct Addresses {
        found: Vec<IpAddr>,
        complete: bool,
    }
    impl Pending for Addresses {
        fn done(&self) -> bool {
            self.complete
        }
    }
    extern "C" fn on_address(_: Ref, flags: u32, _: u32, error: i32, _: *const c_char, address: *const libc::sockaddr, _: u32, ctx: *mut c_void) {
        let state = unsafe { &mut *(ctx as *mut Addresses) };
        if error == 0 && flags & FLAG_ADD != 0 && !address.is_null() {
            let ip = unsafe {
                match (*address).sa_family as i32 {
                    libc::AF_INET => Some(IpAddr::V4(Ipv4Addr::from(u32::from_be((*(address as *const libc::sockaddr_in)).sin_addr.s_addr)))),
                    libc::AF_INET6 => Some(IpAddr::V6(Ipv6Addr::from((*(address as *const libc::sockaddr_in6)).sin6_addr.s6_addr))),
                    _ => None,
                }
            };
            if let Some(ip) = ip.filter(|ip| !state.found.contains(ip)) {
                state.found.push(ip);
            }
        }
        // Stop once both families have answered and nothing more is queued.
        let families = state.found.iter().any(IpAddr::is_ipv4) as u8 + state.found.iter().any(IpAddr::is_ipv6) as u8;
        if flags & FLAG_MORE_COMING == 0 && families == 2 {
            state.complete = true;
        }
    }

    /// Browses `service_type` for the whole `window`, resolving every instance.
    pub fn browse(service_type: &str, window: Duration) -> Result<Vec<Answer>, Failure> {
        browse_until(service_type, window, &|_| false)
    }

    /// Browses `service_type` for up to `window`, resolving instances as they
    /// appear on every interface they were seen on, and returns as soon as a
    /// resolved answer satisfies `enough`. All waits are bounded.
    pub fn browse_until(service_type: &str, window: Duration, enough: &dyn Fn(&Answer) -> bool) -> Result<Vec<Answer>, Failure> {
        let regtype = CString::new(service_type).map_err(|_| Failure::new("invalid_argument", "bad service type"))?;
        let mut op = start(Browse::default(), |r, ctx| unsafe {
            DNSServiceBrowse(r, 0, 0, regtype.as_ptr(), std::ptr::null(), on_browse, ctx)
        })?;
        let deadline = Instant::now() + window;
        let mut resolved: HashSet<(String, u32, String)> = HashSet::new();
        let mut host_addresses: Vec<((String, u32), Vec<IpAddr>)> = Vec::new();
        let mut answers = Vec::new();
        loop {
            op.run((Instant::now() + Duration::from_millis(250)).min(deadline))?;
            if let Some(error) = op.state.failed {
                return Err(Failure::new("bonjour_error", format!("Bonjour browse failed ({error})")));
            }
            let fresh: Vec<_> = op.state.found.iter().filter(|k| !resolved.contains(*k)).cloned().collect();
            let mut satisfied = false;
            for key in fresh {
                resolved.insert(key.clone());
                if let Some(answer) = resolve(&regtype, service_type, key, &mut host_addresses) {
                    satisfied |= enough(&answer);
                    answers.push(answer);
                }
            }
            if satisfied || op.state.done() || Instant::now() >= deadline {
                return Ok(answers);
            }
        }
    }

    fn resolve(
        regtype: &CString,
        service_type: &str,
        (instance, interface, domain): (String, u32, String),
        host_addresses: &mut Vec<((String, u32), Vec<IpAddr>)>,
    ) -> Option<Answer> {
        let (Ok(name), Ok(domain_c)) = (CString::new(instance.as_str()), CString::new(domain)) else { return None };
        let mut op = start(Resolve::default(), |r, ctx| unsafe {
            DNSServiceResolve(r, 0, interface, name.as_ptr(), regtype.as_ptr(), domain_c.as_ptr(), on_resolve, ctx)
        })
        .ok()?;
        op.run(Instant::now() + Duration::from_secs(3)).ok()?;
        let (host, port, txt) = op.state.result.take()?;
        drop(op);

        let key = (host.clone(), interface);
        if !host_addresses.iter().any(|(k, _)| *k == key) {
            let mut addresses = Vec::new();
            if let Ok(host_c) = CString::new(host.as_str()) {
                if let Ok(mut op) = start(Addresses::default(), |r, ctx| unsafe {
                    DNSServiceGetAddrInfo(r, 0, interface, PROTOCOL_IPV4_IPV6, host_c.as_ptr(), on_address, ctx)
                }) {
                    let _ = op.run(Instant::now() + Duration::from_millis(2500));
                    addresses = std::mem::take(&mut op.state.found);
                }
            }
            host_addresses.push((key.clone(), addresses));
        }
        let addresses = host_addresses.iter().find(|(k, _)| *k == key).map(|(_, a)| a.clone()).unwrap_or_default();
        Some(Answer { service_type: service_type.to_owned(), instance, interface, host, port, txt, addresses })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn txt(pairs: &[(&str, &str)]) -> Vec<u8> {
        let mut out = Vec::new();
        for (k, v) in pairs {
            let entry = format!("{k}={v}");
            out.push(entry.len() as u8);
            out.extend_from_slice(entry.as_bytes());
        }
        out
    }

    fn answer(service: &str, instance: &str, interface: u32, port: u16, pairs: &[(&str, &str)], ip: &str) -> Answer {
        Answer {
            service_type: service.into(),
            instance: instance.into(),
            interface,
            host: format!("{instance}.local."),
            port,
            txt: txt(pairs),
            addresses: vec![ip.parse().unwrap()],
        }
    }

    const ATV: &[(&str, &str)] = &[("identifier", "ID-1"), ("model", "AppleTV11,1"), ("name", "Living Room"), ("authTag", "x")];

    #[test]
    fn txt_parsing_is_defensive() {
        let mut bytes = txt(&[("Model", "AppleTV11,1"), ("model", "iPhone16,2"), ("flag", "")]);
        bytes.extend_from_slice(&[200, b'a']); // truncated entry
        let parsed = parse_txt(&bytes);
        assert_eq!(parsed.get("model").map(String::as_str), Some("AppleTV11,1"));
        assert_eq!(parsed.get("flag").map(String::as_str), Some(""));
        assert_eq!(parsed.len(), 2);
        assert!(parse_txt(&[3, 0xff, 0xfe, b'=']).is_empty());
    }

    #[test]
    fn duplicate_answers_merge_per_instance() {
        let services = merge(vec![
            answer(MANUAL_PAIRING, "Living Room", 6, 62565, ATV, "fe80::1"),
            answer(MANUAL_PAIRING, "Living Room", 6, 62565, ATV, "192.168.1.20"),
            answer(MANUAL_PAIRING, "Living Room", 22, 62565, ATV, "192.168.1.20"),
            answer(MANUAL_PAIRING, "Living Room", 23, 62565, ATV, "fe80::1"),
            // An identical scoped answer must not be added twice.
            answer(MANUAL_PAIRING, "Living Room", 23, 62565, ATV, "fe80::1"),
        ]);
        assert_eq!(services.len(), 1);
        assert_eq!(services[0].addresses.len(), if cfg!(windows) { 3 } else { 2 });
        assert!(services[0].addresses[0].0.is_ipv4(), "IPv4 is tried first");
        let endpoints = services[0].endpoints();
        assert_eq!(endpoints[0], "192.168.1.20:62565".parse::<SocketAddr>().unwrap());
        let link_local = "fe80::1".parse().unwrap();
        assert_eq!(endpoints[1], SocketAddr::V6(SocketAddrV6::new(link_local, 62565, 0, 6)));
        // Windows retains both link-local scopes: identical IPv6 addresses
        // on different interfaces are distinct routable endpoints.
        #[cfg(windows)]
        assert_eq!(endpoints[2], SocketAddr::V6(SocketAddrV6::new(link_local, 62565, 0, 23)));
        assert_eq!(pairing_target(&services, "Living Room").unwrap().port, 62565);
    }

    #[test]
    fn pairing_target_binding() {
        let services = merge(vec![
            answer(MANUAL_PAIRING, "Living Room", 6, 1, ATV, "192.168.1.20"),
            answer(MANUAL_PAIRING, "Bedroom", 6, 2, &[("identifier", "ID-2"), ("model", "AppleTV14,1"), ("name", "Bedroom")], "192.168.1.21"),
            answer(MANUAL_PAIRING, "Kitchen", 6, 3, &[("identifier", "ID-3"), ("model", "iPhone16,2"), ("name", "Kitchen")], "192.168.1.22"),
            answer(MANUAL_PAIRING, "NoModel", 6, 4, &[("identifier", "ID-4")], "192.168.1.23"),
            answer(TUNNEL, "Office", 6, 5, ATV, "192.168.1.24"),
        ]);
        assert_eq!(pairing_target(&services, "ID-2").unwrap().instance, "Bedroom");
        assert_eq!(pairing_target(&services, "Living Room").unwrap().port, 1);
        assert_eq!(pairing_target(&services, "Kitchen").unwrap_err().code, "unsupported_device");
        #[cfg(windows)]
        assert_eq!(pairing_target(&services, "NoModel").unwrap().instance, "NoModel");
        #[cfg(not(windows))]
        assert_eq!(pairing_target(&services, "NoModel").unwrap_err().code, "unsupported_device");
        // Only the manual-pairing service is a pairing target.
        assert_eq!(pairing_target(&services, "Office").unwrap_err().code, "not_found");
        assert_eq!(pairing_target(&services, "living room").unwrap_err().code, "not_found");
    }

    #[test]
    fn conflicting_duplicates_are_ambiguous_not_merged() {
        let mut spoof = ATV.to_vec();
        spoof[1] = ("model", "AppleTV14,1");
        let services = merge(vec![
            answer(MANUAL_PAIRING, "Living Room", 6, 62565, ATV, "192.168.1.20"),
            answer(MANUAL_PAIRING, "Living Room", 6, 62566, &spoof, "192.168.1.66"),
        ]);
        assert_eq!(services.len(), 2);
        assert_eq!(pairing_target(&services, "Living Room").unwrap_err().code, "ambiguous_target");
    }

    #[test]
    fn tunnel_target_requires_a_valid_auth_tag() {
        use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
        let irk = [3u8; 16];
        let tag = B64.encode(idevice::remote_pairing::compute_auth_tag(&irk, "opaque-1"));
        let other = B64.encode(idevice::remote_pairing::compute_auth_tag(&[4u8; 16], "opaque-2"));
        let good = [("identifier", "opaque-1"), ("authTag", tag.as_str())];
        let services = merge(vec![
            answer(TUNNEL, "A", 6, 49152, &good, "192.168.1.20"),
            answer(TUNNEL, "A", 22, 49152, &good, "192.168.1.20"),
            answer(TUNNEL, "B", 6, 49152, &[("identifier", "opaque-2"), ("authTag", other.as_str())], "192.168.1.30"),
            answer(TUNNEL, "C", 6, 49152, &[("identifier", "opaque-1")], "192.168.1.40"),
        ]);
        assert_eq!(tunnel_target(&services, &irk).unwrap().instance, "A");
        assert_eq!(tunnel_target(&services, &[9u8; 16]).unwrap_err().code, "not_found");
        // A replayed advertisement at another address makes the target ambiguous.
        let mut replayed = services.clone();
        replayed.push(Service { instance: "Replay".into(), host: "Mallory.local.".into(), addresses: vec![("192.168.1.99".parse().unwrap(), 6)], ..services[0].clone() });
        assert_eq!(tunnel_target(&replayed, &irk).unwrap_err().code, "ambiguous_target");
        // A second instance from the same host (re-advertised identifier) is the same device.
        let mut rotated = services.clone();
        rotated.push(Service { instance: "A2".into(), addresses: vec![], ..services[0].clone() });
        rotated.push(Service { instance: "A3".into(), ..services[0].clone() });
        assert_eq!(tunnel_target(&rotated, &irk).unwrap().host, "A.local.");
    }

    #[test]
    fn early_exit_needs_a_validated_auth_tag_and_an_address() {
        use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
        let irk = [3u8; 16];
        let tag = B64.encode(idevice::remote_pairing::compute_auth_tag(&irk, "opaque-1"));
        let good = answer(TUNNEL, "A", 6, 49152, &[("identifier", "opaque-1"), ("authTag", tag.as_str())], "192.168.1.20");
        assert!(proves_identity(&good, &irk));
        assert!(!proves_identity(&good, &[4u8; 16]));
        assert!(!proves_identity(&Answer { addresses: vec![], ..good.clone() }, &irk));
        assert!(!proves_identity(&Answer { service_type: MANUAL_PAIRING.into(), ..good.clone() }, &irk));
        assert!(!proves_identity(&answer(TUNNEL, "A", 6, 49152, &[("identifier", "opaque-1")], "192.168.1.20"), &irk));
    }
}
