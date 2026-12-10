//! Loopback WireGuard-compatible reflector.
//!
//! The official WireGuard app (which holds the Network Extension entitlement)
//! sends its tunnel to `127.0.0.1:<port>`. This endpoint answers the
//! handshake with boringtun, and for each decrypted IPv4 packet travelling
//! exactly from the client tunnel address to the peer address it swaps the
//! source and destination and sends it back. The device's own TCP stack then
//! sees a connection arriving from the peer on a utun interface. Nothing is
//! forwarded anywhere else: other packets are counted and dropped, and only
//! loopback datagrams are accepted.

use std::net::{Ipv4Addr, SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};
use serde::{Deserialize, Serialize};

const MAX_PACKET: usize = 65_536;

#[derive(Deserialize)]
pub struct EndpointConfig {
    pub port: u16,
    pub endpoint_private: String,
    pub client_public: String,
    #[serde(default)]
    pub preshared: Option<String>,
    pub client_address: Ipv4Addr,
    pub peer_address: Ipv4Addr,
}

#[derive(Serialize)]
pub struct KeySet {
    endpoint_private: String,
    endpoint_public: String,
    client_private: String,
    client_public: String,
    preshared: String,
}

#[derive(Default)]
struct Counters {
    datagrams_in: AtomicU64,
    datagrams_rejected_non_loopback: AtomicU64,
    handshake_messages_out: AtomicU64,
    packets_reflected: AtomicU64,
    bytes_reflected: AtomicU64,
    packets_dropped_filter: AtomicU64,
    decapsulate_errors: AtomicU64,
    last_reflected_ms: AtomicU64,
}

#[derive(Serialize)]
pub struct Stats {
    running: bool,
    port: u16,
    uptime_ms: u64,
    seconds_since_handshake: Option<u64>,
    datagrams_in: u64,
    datagrams_rejected_non_loopback: u64,
    handshake_messages_out: u64,
    packets_reflected: u64,
    bytes_reflected: u64,
    packets_dropped_filter: u64,
    decapsulate_errors: u64,
    ms_since_last_reflected: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_error: Option<String>,
}

struct Running {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    counters: Arc<Counters>,
    handshake_age: Arc<Mutex<Option<Duration>>>,
    last_error: Arc<Mutex<Option<String>>>,
    started: Instant,
    port: u16,
}

static ENDPOINT: Mutex<Option<Running>> = Mutex::new(None);

fn random32() -> [u8; 32] {
    let mut bytes = [0u8; 32];
    getrandom::getrandom(&mut bytes).expect("system random generator");
    bytes
}

/// Fresh keys for one installation. Nothing here is persisted by Rust.
pub fn generate_keys() -> KeySet {
    let endpoint = StaticSecret::from(random32());
    let client = StaticSecret::from(random32());
    KeySet {
        endpoint_public: B64.encode(PublicKey::from(&endpoint).as_bytes()),
        client_public: B64.encode(PublicKey::from(&client).as_bytes()),
        endpoint_private: B64.encode(endpoint.to_bytes()),
        client_private: B64.encode(client.to_bytes()),
        preshared: B64.encode(random32()),
    }
}

fn key32(text: &str, what: &str) -> Result<[u8; 32], String> {
    let bytes = B64.decode(text.trim()).map_err(|_| format!("{what} is not base64"))?;
    bytes.try_into().map_err(|_| format!("{what} must be 32 bytes"))
}

/// Swaps source and destination of an IPv4 packet travelling exactly from
/// `client` to `peer`. Returns false (and leaves the packet alone) otherwise.
pub fn reflect(packet: &mut [u8], client: Ipv4Addr, peer: Ipv4Addr) -> bool {
    if packet.len() < 20 || packet[0] >> 4 != 4 {
        return false;
    }
    if packet[12..16] != client.octets() || packet[16..20] != peer.octets() {
        return false;
    }
    // Swapping the two addresses leaves the IPv4 header checksum and the
    // TCP/UDP pseudo-header checksum unchanged (same 16-bit words, summed).
    for i in 0..4 {
        packet.swap(12 + i, 16 + i);
    }
    true
}

pub fn start(config: EndpointConfig) -> Result<(), String> {
    let mut slot = ENDPOINT.lock().map_err(|_| "endpoint state poisoned")?;
    if let Some(running) = slot.as_ref() {
        if running.thread.as_ref().map(|t| !t.is_finished()).unwrap_or(false) {
            return Ok(());
        }
    }
    let secret = StaticSecret::from(key32(&config.endpoint_private, "endpoint key")?);
    let client = PublicKey::from(key32(&config.client_public, "client public key")?);
    let preshared = match &config.preshared {
        Some(text) if !text.is_empty() => Some(key32(text, "preshared key")?),
        _ => None,
    };
    let socket = UdpSocket::bind(("127.0.0.1", config.port)).map_err(|e| format!("bind 127.0.0.1:{}: {e}", config.port))?;
    socket.set_read_timeout(Some(Duration::from_millis(100))).map_err(|e| e.to_string())?;

    let stop = Arc::new(AtomicBool::new(false));
    let counters = Arc::new(Counters::default());
    let handshake_age = Arc::new(Mutex::new(None));
    let last_error = Arc::new(Mutex::new(None));
    let started = Instant::now();
    let (thread_stop, thread_counters, thread_age, thread_error) = (stop.clone(), counters.clone(), handshake_age.clone(), last_error.clone());
    let (client_address, peer_address) = (config.client_address, config.peer_address);

    let thread = std::thread::Builder::new()
        .name("zag-wg-endpoint".into())
        .spawn(move || {
            let mut tunn = Tunn::new(secret, client, preshared, None, u32::from_le_bytes(random32()[..4].try_into().unwrap()) >> 8, None);
            let mut datagram = vec![0u8; MAX_PACKET];
            let mut out = vec![0u8; MAX_PACKET];
            let mut reply = vec![0u8; MAX_PACKET];
            let mut wg_peer: Option<SocketAddr> = None;
            let mut last_timer = Instant::now();
            while !thread_stop.load(Ordering::Relaxed) {
                match socket.recv_from(&mut datagram) {
                    Ok((len, from)) => {
                        thread_counters.datagrams_in.fetch_add(1, Ordering::Relaxed);
                        if !from.ip().is_loopback() {
                            thread_counters.datagrams_rejected_non_loopback.fetch_add(1, Ordering::Relaxed);
                            continue;
                        }
                        let mut result = tunn.decapsulate(Some(from.ip()), &datagram[..len], &mut out);
                        loop {
                            match result {
                                TunnResult::WriteToNetwork(bytes) => {
                                    wg_peer = Some(from);
                                    thread_counters.handshake_messages_out.fetch_add(1, Ordering::Relaxed);
                                    let _ = socket.send_to(bytes, from);
                                    // boringtun may hold queued packets: drain them.
                                    result = tunn.decapsulate(None, &[], &mut out);
                                    continue;
                                }
                                TunnResult::WriteToTunnelV4(packet, _) => {
                                    wg_peer = Some(from);
                                    let mut packet = packet.to_vec();
                                    if reflect(&mut packet, client_address, peer_address) {
                                        if let TunnResult::WriteToNetwork(bytes) = tunn.encapsulate(&packet, &mut reply) {
                                            let _ = socket.send_to(bytes, from);
                                            thread_counters.packets_reflected.fetch_add(1, Ordering::Relaxed);
                                            thread_counters.bytes_reflected.fetch_add(packet.len() as u64, Ordering::Relaxed);
                                            thread_counters.last_reflected_ms.store(started.elapsed().as_millis() as u64, Ordering::Relaxed);
                                        }
                                    } else {
                                        thread_counters.packets_dropped_filter.fetch_add(1, Ordering::Relaxed);
                                    }
                                }
                                TunnResult::WriteToTunnelV6(..) => {
                                    thread_counters.packets_dropped_filter.fetch_add(1, Ordering::Relaxed);
                                }
                                TunnResult::Err(error) => {
                                    thread_counters.decapsulate_errors.fetch_add(1, Ordering::Relaxed);
                                    if let Ok(mut slot) = thread_error.lock() {
                                        *slot = Some(format!("{error:?}"));
                                    }
                                }
                                TunnResult::Done => {}
                            }
                            break;
                        }
                    }
                    Err(error) if matches!(error.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
                    Err(error) => {
                        if let Ok(mut slot) = thread_error.lock() {
                            *slot = Some(format!("socket: {error}"));
                        }
                        std::thread::sleep(Duration::from_millis(100));
                    }
                }
                if last_timer.elapsed() >= Duration::from_millis(250) {
                    last_timer = Instant::now();
                    if let (TunnResult::WriteToNetwork(bytes), Some(to)) = (tunn.update_timers(&mut out), wg_peer) {
                        let _ = socket.send_to(bytes, to);
                    }
                    if let Ok(mut age) = thread_age.lock() {
                        *age = tunn.stats().0;
                    }
                }
            }
        })
        .map_err(|e| e.to_string())?;

    *slot = Some(Running { stop, thread: Some(thread), counters, handshake_age, last_error, started, port: config.port });
    Ok(())
}

pub fn stop() {
    if let Ok(mut slot) = ENDPOINT.lock() {
        if let Some(mut running) = slot.take() {
            running.stop.store(true, Ordering::Relaxed);
            if let Some(thread) = running.thread.take() {
                let _ = thread.join();
            }
        }
    }
}

pub fn stats() -> Stats {
    let slot = ENDPOINT.lock().ok();
    let Some(running) = slot.as_ref().and_then(|s| s.as_ref()) else {
        return Stats {
            running: false, port: 0, uptime_ms: 0, seconds_since_handshake: None, datagrams_in: 0,
            datagrams_rejected_non_loopback: 0, handshake_messages_out: 0, packets_reflected: 0,
            bytes_reflected: 0, packets_dropped_filter: 0, decapsulate_errors: 0, ms_since_last_reflected: None, last_error: None,
        };
    };
    let c = &running.counters;
    let uptime = running.started.elapsed().as_millis() as u64;
    let last = c.last_reflected_ms.load(Ordering::Relaxed);
    Stats {
        running: running.thread.as_ref().map(|t| !t.is_finished()).unwrap_or(false),
        port: running.port,
        uptime_ms: uptime,
        seconds_since_handshake: running.handshake_age.lock().ok().and_then(|a| a.map(|d| d.as_secs())),
        datagrams_in: c.datagrams_in.load(Ordering::Relaxed),
        datagrams_rejected_non_loopback: c.datagrams_rejected_non_loopback.load(Ordering::Relaxed),
        handshake_messages_out: c.handshake_messages_out.load(Ordering::Relaxed),
        packets_reflected: c.packets_reflected.load(Ordering::Relaxed),
        bytes_reflected: c.bytes_reflected.load(Ordering::Relaxed),
        packets_dropped_filter: c.packets_dropped_filter.load(Ordering::Relaxed),
        decapsulate_errors: c.decapsulate_errors.load(Ordering::Relaxed),
        ms_since_last_reflected: (last > 0).then(|| uptime.saturating_sub(last)),
        last_error: running.last_error.lock().ok().and_then(|e| e.clone()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn packet(src: [u8; 4], dst: [u8; 4]) -> Vec<u8> {
        let mut p = vec![0u8; 40];
        p[0] = 0x45;
        p[2..4].copy_from_slice(&40u16.to_be_bytes()); // IPv4 total length
        p[12..16].copy_from_slice(&src);
        p[16..20].copy_from_slice(&dst);
        p
    }

    #[test]
    fn reflects_only_client_to_peer() {
        let (client, peer) = (Ipv4Addr::new(10, 7, 1, 1), Ipv4Addr::new(10, 7, 0, 1));
        let mut ok = packet([10, 7, 1, 1], [10, 7, 0, 1]);
        assert!(reflect(&mut ok, client, peer));
        assert_eq!(&ok[12..16], &[10, 7, 0, 1]);
        assert_eq!(&ok[16..20], &[10, 7, 1, 1]);
        // Anything else is refused untouched: other destinations, reverse
        // direction, IPv6, truncated packets.
        for mut p in [packet([10, 7, 1, 1], [8, 8, 8, 8]), packet([10, 7, 0, 1], [10, 7, 1, 1]), packet([192, 0, 2, 1], [10, 7, 0, 1])] {
            let before = p.clone();
            assert!(!reflect(&mut p, client, peer));
            assert_eq!(p, before);
        }
        let mut v6 = packet([10, 7, 1, 1], [10, 7, 0, 1]);
        v6[0] = 0x60;
        assert!(!reflect(&mut v6, client, peer));
        assert!(!reflect(&mut [0x45u8; 10], client, peer));
    }

    #[test]
    fn keys_are_unique_and_consistent() {
        let a = generate_keys();
        let b = generate_keys();
        assert_ne!(a.endpoint_private, b.endpoint_private);
        assert_ne!(a.client_private, a.endpoint_private);
        let derived = PublicKey::from(&StaticSecret::from(key32(&a.client_private, "k").unwrap()));
        assert_eq!(B64.encode(derived.as_bytes()), a.client_public);
    }

    /// Full handshake and data path against an independent boringtun
    /// initiator standing in for the WireGuard app, over real loopback UDP.
    #[test]
    fn handshake_and_reflection_over_loopback() {
        let keys = generate_keys();
        let port = {
            let probe = UdpSocket::bind("127.0.0.1:0").unwrap();
            probe.local_addr().unwrap().port()
        };
        start(EndpointConfig {
            port,
            endpoint_private: keys.endpoint_private.clone(),
            client_public: keys.client_public.clone(),
            preshared: Some(keys.preshared.clone()),
            client_address: Ipv4Addr::new(10, 7, 1, 1),
            peer_address: Ipv4Addr::new(10, 7, 0, 1),
        })
        .unwrap();

        let client_secret = StaticSecret::from(key32(&keys.client_private, "c").unwrap());
        let endpoint_public = PublicKey::from(key32(&keys.endpoint_public, "e").unwrap());
        let mut initiator = Tunn::new(client_secret, endpoint_public, Some(key32(&keys.preshared, "p").unwrap()), None, 7, None);
        let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
        socket.set_read_timeout(Some(Duration::from_secs(2))).unwrap();
        let to: SocketAddr = format!("127.0.0.1:{port}").parse().unwrap();
        let (mut out, mut buf, mut plain) = (vec![0u8; MAX_PACKET], vec![0u8; MAX_PACKET], vec![0u8; MAX_PACKET]);

        // A SYN-sized packet from the client tunnel address to the peer.
        let sent = packet([10, 7, 1, 1], [10, 7, 0, 1]);
        // First encapsulate queues the packet and emits a handshake initiation.
        if let TunnResult::WriteToNetwork(b) = initiator.encapsulate(&sent, &mut out) {
            socket.send_to(b, to).unwrap();
        }
        let mut reflected = None;
        for _ in 0..10 {
            let Ok((n, _)) = socket.recv_from(&mut buf) else { break };
            let mut r = initiator.decapsulate(None, &buf[..n], &mut plain);
            loop {
                match r {
                    TunnResult::WriteToNetwork(b) => {
                        socket.send_to(b, to).unwrap();
                        r = initiator.decapsulate(None, &[], &mut plain);
                        continue;
                    }
                    TunnResult::WriteToTunnelV4(p, _) => reflected = Some(p.to_vec()),
                    _ => {}
                }
                break;
            }
            if reflected.is_some() {
                break;
            }
        }
        let reflected = reflected.expect("reflected packet");
        assert_eq!(&reflected[12..16], &[10, 7, 0, 1]);
        assert_eq!(&reflected[16..20], &[10, 7, 1, 1]);

        // A packet to any other destination is dropped, not forwarded.
        let stray = packet([10, 7, 1, 1], [1, 1, 1, 1]);
        if let TunnResult::WriteToNetwork(b) = initiator.encapsulate(&stray, &mut out) {
            socket.send_to(b, to).unwrap();
        }
        std::thread::sleep(Duration::from_millis(300));
        let s = stats();
        stop();
        assert_eq!(s.packets_reflected, 1);
        assert!(s.packets_dropped_filter >= 1);
        assert!(!stats().running);
    }
}
