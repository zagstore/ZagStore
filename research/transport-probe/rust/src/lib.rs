//! Research-only transport probe. For each local address it records which
//! device-service stage succeeds: TCP, idle survival, lockdown QueryType,
//! unauthenticated GetValue, authenticated session, device identity,
//! installation_proxy inventory, misagent profile readback and AFC.
//!
//! It never pairs, unpairs, installs, removes apps or profiles, or writes
//! anywhere except one small temporary file in /PublicStaging, which it
//! deletes and verifies gone. Reports carry labels, never addresses,
//! identifiers or pairing material.

// Zag Store's unmodified device core, embedded for reuse (native pairing,
// authenticated RemotePairing probe). Exposes its #[no_mangle] FFI directly.
#[allow(dead_code, unused_imports, clippy::all)]
mod zagcore {
    include!(concat!(env!("OUT_DIR"), "/zagcore.rs"));
}

use std::ffi::{c_char, CStr, CString};
use std::net::{IpAddr, SocketAddr, SocketAddrV6};
use std::time::{Duration, Instant};

use idevice::afc::opcode::AfcFopenMode;
use idevice::afc::AfcClient;
use idevice::installation_proxy::InstallationProxyClient;
use idevice::lockdown::LockdownClient;
use idevice::misagent::MisagentClient;
use idevice::pairing_file::PairingFile;
use idevice::provider::TcpProvider;
use idevice::{Idevice, IdeviceService};
use serde::{Deserialize, Serialize};
use tokio::net::TcpStream;
use tokio::time::timeout;

const LOCKDOWN_PORT: u16 = 62078;
const STAGE_TIMEOUT: Duration = Duration::from_secs(8);
const IDLE_WINDOW: Duration = Duration::from_secs(2);

#[derive(Deserialize)]
struct Target {
    label: String,
    addr: String,
    #[serde(default)]
    scope_id: Option<u32>,
}

#[derive(Deserialize)]
struct Request {
    targets: Vec<Target>,
    pairing_path: Option<String>,
    #[serde(default)]
    afc_write: bool,
    /// Optional timed transfer of a temporary file of this many MiB (0 = off).
    #[serde(default)]
    throughput_mib: u32,
}

#[derive(Serialize)]
struct Stage {
    stage: &'static str,
    ok: bool,
    ms: u128,
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    category: Option<String>,
}

#[derive(Serialize)]
struct TargetReport {
    label: String,
    first_failing_stage: Option<&'static str>,
    stages: Vec<Stage>,
}

#[derive(Serialize)]
struct Report {
    probe_version: &'static str,
    pairing_loaded: bool,
    afc_write: bool,
    throughput_mib: u32,
    targets: Vec<TargetReport>,
}

struct Recorder {
    stages: Vec<Stage>,
}

impl Recorder {
    fn pass(&mut self, stage: &'static str, start: Instant, result: impl Into<String>) {
        self.stages.push(Stage { stage, ok: true, ms: start.elapsed().as_millis(), result: Some(result.into()), category: None });
    }

    fn fail(&mut self, stage: &'static str, start: Instant, category: impl Into<String>) {
        self.stages.push(Stage { stage, ok: false, ms: start.elapsed().as_millis(), result: None, category: Some(redact(&category.into())) });
    }
}

/// Keeps error text useful while removing anything that could identify the
/// device or network: long hex runs (UDIDs, ECIDs, keys) and IP literals.
fn redact(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut token = String::new();
    let flush = |token: &mut String, out: &mut String| {
        let hexish = token.len() >= 16 && token.chars().all(|c| c.is_ascii_hexdigit() || c == '-');
        let ip = token.parse::<IpAddr>().is_ok()
            || token.split(':').next().map(|h| h.parse::<IpAddr>().is_ok()).unwrap_or(false);
        out.push_str(if hexish { "[id]" } else if ip { "[addr]" } else { token });
        token.clear();
    };
    for c in text.chars() {
        if c.is_ascii_alphanumeric() || c == '.' || c == ':' || c == '-' {
            token.push(c);
        } else {
            flush(&mut token, &mut out);
            out.push(c);
        }
    }
    flush(&mut token, &mut out);
    out.chars().take(240).collect()
}

fn io_category(error: &std::io::Error) -> String {
    use std::io::ErrorKind::*;
    let kind = match error.kind() {
        ConnectionRefused => "connection refused",
        ConnectionReset => "connection reset",
        ConnectionAborted => "connection aborted",
        TimedOut => "timed out",
        NotConnected => "not connected",
        AddrNotAvailable => "address not available",
        PermissionDenied => "permission denied",
        _ => "I/O error",
    };
    match error.raw_os_error() {
        Some(code) => format!("{kind} (errno {code})"),
        None => kind.to_string(),
    }
}

fn socket_addr(ip: IpAddr, scope_id: Option<u32>, port: u16) -> SocketAddr {
    match ip {
        IpAddr::V4(_) => SocketAddr::new(ip, port),
        IpAddr::V6(v6) => SocketAddr::V6(SocketAddrV6::new(v6, port, 0, scope_id.unwrap_or(0))),
    }
}

async fn probe_target(target: &Target, pairing: Option<&PairingFile>, afc_write: bool, throughput_mib: u32) -> TargetReport {
    let mut r = Recorder { stages: Vec::new() };
    let report = |r: Recorder| TargetReport {
        label: target.label.clone(),
        first_failing_stage: r.stages.iter().find(|s| !s.ok).map(|s| s.stage),
        stages: r.stages,
    };

    let Ok(ip) = target.addr.parse::<IpAddr>() else {
        r.fail("tcp", Instant::now(), "invalid address");
        return report(r);
    };

    // 1. TCP reachability.
    let start = Instant::now();
    let stream = match timeout(STAGE_TIMEOUT, TcpStream::connect(socket_addr(ip, target.scope_id, LOCKDOWN_PORT))).await {
        Ok(Ok(stream)) => {
            r.pass("tcp", start, "connected");
            stream
        }
        Ok(Err(error)) => {
            r.fail("tcp", start, io_category(&error));
            return report(r);
        }
        Err(_) => {
            r.fail("tcp", start, "timed out");
            return report(r);
        }
    };

    // 2. Does the service keep an idle connection, or drop it unprompted?
    let start = Instant::now();
    let mut byte = [0u8; 1];
    match timeout(IDLE_WINDOW, stream.peek(&mut byte)).await {
        Err(_) => r.pass("idle", start, "kept open with nothing sent"),
        Ok(Ok(0)) => {
            r.fail("idle", start, "closed by device with nothing sent");
            return report(r);
        }
        Ok(Ok(_)) => r.pass("idle", start, "device sent data unprompted"),
        Ok(Err(error)) => {
            r.fail("idle", start, io_category(&error));
            return report(r);
        }
    }

    // 3. Unauthenticated lockdown request.
    let mut idevice = Idevice::new(Box::new(stream), "zag-transport-probe");
    let start = Instant::now();
    match timeout(STAGE_TIMEOUT, idevice.get_type()).await {
        Ok(Ok(kind)) => r.pass("lockdown_query_type", start, kind),
        Ok(Err(error)) => {
            r.fail("lockdown_query_type", start, error.to_string());
            return report(r);
        }
        Err(_) => {
            r.fail("lockdown_query_type", start, "timed out (no reply)");
            return report(r);
        }
    }

    // 4. Unauthenticated GetValue (public version information only).
    let mut lockdown = LockdownClient::new(idevice);
    let start = Instant::now();
    match timeout(STAGE_TIMEOUT, lockdown.get_value(Some("ProductVersion"), None)).await {
        Ok(Ok(value)) => r.pass("lockdown_get_value", start, format!("iOS {}", value.as_string().unwrap_or("?"))),
        Ok(Err(error)) => {
            r.fail("lockdown_get_value", start, error.to_string());
            return report(r);
        }
        Err(_) => {
            r.fail("lockdown_get_value", start, "timed out");
            return report(r);
        }
    }

    let Some(pairing) = pairing else {
        r.fail("session", Instant::now(), "skipped: no pairing record imported");
        return report(r);
    };

    // 5. Authenticated session with the existing pairing record.
    let start = Instant::now();
    match timeout(STAGE_TIMEOUT, lockdown.start_session(pairing)).await {
        Ok(Ok(_)) => r.pass("session", start, "TLS session accepted"),
        Ok(Err(error)) => {
            r.fail("session", start, error.to_string());
            return report(r);
        }
        Err(_) => {
            r.fail("session", start, "timed out");
            return report(r);
        }
    }

    // 6. Identity: the device on the other end is the paired device.
    let start = Instant::now();
    let udid = timeout(STAGE_TIMEOUT, lockdown.get_value(Some("UniqueDeviceID"), None)).await;
    let model = timeout(STAGE_TIMEOUT, lockdown.get_value(Some("ProductType"), None)).await;
    let model = match model {
        Ok(Ok(value)) => value.as_string().unwrap_or("?").to_string(),
        _ => "?".to_string(),
    };
    match (udid, pairing.udid.as_deref()) {
        (Ok(Ok(value)), Some(expected)) if value.as_string() == Some(expected) => {
            r.pass("identity", start, format!("{model}; matches pairing record"))
        }
        (Ok(Ok(_)), Some(_)) => {
            r.fail("identity", start, format!("{model}; device differs from pairing record"));
            return report(r);
        }
        (Ok(Ok(_)), None) => r.pass("identity", start, format!("{model}; pairing record has no device ID to compare")),
        (Ok(Err(error)), _) => {
            r.fail("identity", start, error.to_string());
            return report(r);
        }
        (Err(_), _) => {
            r.fail("identity", start, "timed out");
            return report(r);
        }
    }
    drop(lockdown);

    // Services open their own lockdown session and service socket on the
    // same address, exactly as Zag Store's legacy path does.
    let provider = TcpProvider {
        addr: ip,
        scope_id: target.scope_id,
        pairing_file: pairing.clone(),
        label: "zag-transport-probe".into(),
    };

    // 7. Installed application inventory (read only).
    let start = Instant::now();
    let inventory = async {
        let mut client = InstallationProxyClient::connect(&provider).await?;
        client.get_apps(Some("User"), None).await
    };
    match timeout(STAGE_TIMEOUT * 2, inventory).await {
        Ok(Ok(apps)) => r.pass("inventory", start, format!("{} user apps", apps.len())),
        Ok(Err(error)) => r.fail("inventory", start, error.to_string()),
        Err(_) => r.fail("inventory", start, "timed out"),
    }

    // 8. Provisioning profile readback (read only).
    let start = Instant::now();
    let profiles = async {
        let mut client = MisagentClient::connect(&provider).await?;
        client.copy_all().await
    };
    match timeout(STAGE_TIMEOUT * 2, profiles).await {
        Ok(Ok(list)) => r.pass("profiles", start, format!("{} profiles read back", list.len())),
        Ok(Err(error)) => r.fail("profiles", start, error.to_string()),
        Err(_) => r.fail("profiles", start, "timed out"),
    }

    // 9. AFC: connect, then optionally a temporary staging file round trip.
    let start = Instant::now();
    let mut afc = match timeout(STAGE_TIMEOUT, AfcClient::connect(&provider)).await {
        Ok(Ok(afc)) => {
            r.pass("afc_connect", start, "connected");
            afc
        }
        Ok(Err(error)) => {
            r.fail("afc_connect", start, error.to_string());
            return report(r);
        }
        Err(_) => {
            r.fail("afc_connect", start, "timed out");
            return report(r);
        }
    };
    if !afc_write {
        return report(r);
    }
    let start = Instant::now();
    if timeout(STAGE_TIMEOUT, afc.get_file_info("/PublicStaging")).await.map(|x| x.is_ok()) != Ok(true) {
        r.fail("afc_write", start, "skipped: /PublicStaging is absent (not created by the probe)");
        return report(r);
    }
    let path = format!("/PublicStaging/zag-transport-probe-{:016x}.txt", rand::random::<u64>());
    let payload: Vec<u8> = (0..64u8).collect();
    let round_trip = async {
        {
            let mut file = afc.open(path.clone(), AfcFopenMode::WrOnly).await?;
            file.write_entire(&payload).await?;
            file.close().await?;
        }
        let mut file = afc.open(path.clone(), AfcFopenMode::RdOnly).await?;
        let back = file.read_entire().await?;
        file.close().await?;
        Ok::<bool, idevice::IdeviceError>(back == payload)
    };
    let written = timeout(STAGE_TIMEOUT, round_trip).await;
    match &written {
        Ok(Ok(true)) => r.pass("afc_write", start, "64 bytes written and read back identically"),
        Ok(Ok(false)) => r.fail("afc_write", start, "read-back differs"),
        Ok(Err(error)) => r.fail("afc_write", start, error.to_string()),
        Err(_) => r.fail("afc_write", start, "timed out"),
    }
    // Always attempt cleanup, whatever the write outcome.
    let start = Instant::now();
    let _ = timeout(STAGE_TIMEOUT, afc.remove(path.clone())).await;
    match timeout(STAGE_TIMEOUT, afc.get_file_info(path.clone())).await {
        Ok(Err(_)) => r.pass("afc_cleanup", start, "temporary file removed; absence verified"),
        Ok(Ok(_)) => r.fail("afc_cleanup", start, "temporary file still present"),
        Err(_) => r.fail("afc_cleanup", start, "timed out verifying removal"),
    }

    // 10. Optional throughput: one larger temporary file, then removal.
    if throughput_mib > 0 && written.map(|x| matches!(x, Ok(true))).unwrap_or(false) {
        let path = format!("/PublicStaging/zag-transport-probe-{:016x}.bin", rand::random::<u64>());
        let bytes = throughput_mib as usize * 1024 * 1024;
        let payload: Vec<u8> = (0..bytes).map(|i| (i.wrapping_mul(2654435761) >> 13) as u8).collect();
        let start = Instant::now();
        let transfer = async {
            let mut file = afc.open(path.clone(), AfcFopenMode::WrOnly).await?;
            file.write_entire(&payload).await?;
            file.close().await?;
            afc.get_file_info(path.clone()).await.map(|info| info.size == bytes)
        };
        match timeout(Duration::from_secs(120), transfer).await {
            Ok(Ok(true)) => {
                let secs = start.elapsed().as_secs_f64().max(0.001);
                r.pass("afc_throughput", start, format!("{throughput_mib} MiB in {secs:.2} s = {:.1} MiB/s; size verified", throughput_mib as f64 / secs))
            }
            Ok(Ok(false)) => r.fail("afc_throughput", start, "size on device differs"),
            Ok(Err(error)) => r.fail("afc_throughput", start, error.to_string()),
            Err(_) => r.fail("afc_throughput", start, "timed out"),
        }
        let start = Instant::now();
        let _ = timeout(STAGE_TIMEOUT, afc.remove(path.clone())).await;
        match timeout(STAGE_TIMEOUT, afc.get_file_info(path.clone())).await {
            Ok(Err(_)) => r.pass("afc_throughput_cleanup", start, "temporary file removed; absence verified"),
            Ok(Ok(_)) => r.fail("afc_throughput_cleanup", start, "temporary file still present"),
            Err(_) => r.fail("afc_throughput_cleanup", start, "timed out verifying removal"),
        }
    }
    report(r)
}

fn run(request: Request) -> Report {
    let pairing = request
        .pairing_path
        .as_deref()
        .and_then(|path| PairingFile::read_from_file(path).ok());
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime");
    let mut targets = Vec::new();
    for target in &request.targets {
        targets.push(runtime.block_on(probe_target(target, pairing.as_ref(), request.afc_write, request.throughput_mib)));
    }
    Report { probe_version: env!("CARGO_PKG_VERSION"), pairing_loaded: pairing.is_some(), afc_write: request.afc_write, throughput_mib: request.throughput_mib, targets }
}

/// Runs the probe synchronously. `request_json` is a `Request`; the result is
/// a JSON `Report` to free with `zag_probe_string_free`.
///
/// # Safety
/// `request_json` must be a valid NUL-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn zag_probe_run(request_json: *const c_char) -> *mut c_char {
    let text = if request_json.is_null() { "" } else { CStr::from_ptr(request_json).to_str().unwrap_or("") };
    let output = match serde_json::from_str::<Request>(text) {
        Ok(request) => serde_json::to_string_pretty(&run(request)).unwrap_or_default(),
        Err(error) => format!("{{\"error\":\"invalid request: {}\"}}", redact(&error.to_string())),
    };
    CString::new(output).unwrap_or_default().into_raw()
}

/// # Safety
/// `value` must come from `zag_probe_run`.
#[no_mangle]
pub unsafe extern "C" fn zag_probe_string_free(value: *mut c_char) {
    if !value.is_null() {
        drop(CString::from_raw(value));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redacts_identifiers_and_addresses() {
        let out = redact("device 0000FFFF-AAAABBBBCCCCDDDD at 203.0.113.20:62078 refused");
        assert!(!out.contains("AAAABBBBCCCCDDDD"));
        assert!(!out.contains("203.0.113"));
        assert!(out.contains("refused"));
    }
}
