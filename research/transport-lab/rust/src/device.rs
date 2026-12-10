//! Device operations for the lab, over whichever local endpoint is chosen.
//!
//! iOS 17+ uses Zag Store's own production session (`zagcore`, compiled in
//! unchanged). iOS 16 uses a lockdown session with the imported pairing
//! record. Both stage packages exactly as Zag Store does: AFC, 128 KiB
//! chunks, remote size verification, then installation_proxy.

use std::ffi::{c_char, CString};
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use idevice::afc::opcode::AfcFopenMode;
use idevice::afc::AfcClient;
use idevice::installation_proxy::InstallationProxyClient;
use idevice::lockdown::LockdownClient;
use idevice::misagent::MisagentClient;
use idevice::pairing_file::PairingFile;
use idevice::provider::{IdeviceProvider, TcpProvider};
use idevice::{IdeviceService, RsdService};
use serde::Serialize;
use tokio::io::AsyncReadExt;
use tokio::time::timeout;

pub type Callback = extern "C" fn(i32, *const c_char);

pub fn emit(callback: Callback, code: i32, message: impl Into<String>) {
    let text = CString::new(message.into().replace('\0', " ")).unwrap_or_default();
    callback(code, text.as_ptr());
}

#[derive(Clone)]
pub enum Target {
    /// iOS 17+: RemotePairing through Zag Store's production session.
    Modern { peer: String, pairing: PathBuf },
    /// iOS 16: lockdown with the existing pairing record.
    Legacy { peer: String, pairing: PathBuf },
}

const STEP: Duration = Duration::from_secs(20);

fn legacy_provider(peer: &str, pairing: &Path) -> Result<TcpProvider, String> {
    let addr: IpAddr = peer.parse().map_err(|_| "invalid peer address".to_string())?;
    let pairing_file = PairingFile::read_from_file(pairing).map_err(|e| format!("pairing record unreadable: {e}"))?;
    Ok(TcpProvider { addr, scope_id: None, pairing_file, label: "zag-transport-lab".into() })
}

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build().expect("runtime")
}

#[derive(Serialize, Default, Clone)]
pub struct InstallTimings {
    pub connect_ms: u128,
    pub transfer_ms: u128,
    pub install_ms: u128,
    pub bytes: u64,
    pub staged_cleanup_verified: bool,
}

async fn upload(afc: &mut AfcClient, local: &Path, remote: &str, callback: Callback) -> Result<u64, String> {
    if afc.get_file_info("PublicStaging").await.is_err() {
        return Err("PublicStaging is absent; the lab does not create it".into());
    }
    let total = std::fs::metadata(local).map_err(|e| e.to_string())?.len();
    let mut input = tokio::fs::File::open(local).await.map_err(|e| e.to_string())?;
    let mut output = afc.open(remote.to_string(), AfcFopenMode::WrOnly).await.map_err(|e| format!("open staged file: {e}"))?;
    let mut buffer = vec![0u8; 128 * 1024];
    let (mut written, mut last_percent) = (0u64, 0u64);
    loop {
        let count = input.read(&mut buffer).await.map_err(|e| e.to_string())?;
        if count == 0 {
            break;
        }
        output.write_entire(&buffer[..count]).await.map_err(|e| format!("staging write: {e}"))?;
        written += count as u64;
        let percent = (written * 100 / total.max(1)).min(100);
        if percent != last_percent {
            emit(callback, 208, percent.to_string());
            last_percent = percent;
        }
    }
    output.close().await.map_err(|e| format!("closing staged file: {e}"))?;
    let size = afc.get_file_info(remote.to_string()).await.map_err(|e| format!("staged size: {e}"))?.size as u64;
    if size != total {
        return Err(format!("staged size mismatch: {size} on device, {total} local"));
    }
    emit(callback, 209, "Package fully staged and size-verified on device");
    Ok(total)
}

async fn upgrade(ip: &mut InstallationProxyClient, remote: &str, self_update: bool, callback: Callback) -> Result<(), String> {
    if self_update {
        emit(callback, 210, "Upgrade request being sent for this app");
    }
    let acknowledged = std::sync::atomic::AtomicBool::new(false);
    ip.upgrade_with_callback(
        remote.to_string(),
        None,
        |(percent, _): (u64, ())| {
            if !acknowledged.swap(true, std::sync::atomic::Ordering::Relaxed) && self_update {
                emit(callback, 211, "installation_proxy accepted the upgrade");
            }
            emit(callback, 206, percent.to_string());
            async {}
        },
        (),
    )
    .await
    .map_err(|e| format!("installation failed: {e}"))
}

async fn cleanup(afc: &mut AfcClient, remote: &str) -> bool {
    let _ = afc.remove(remote.to_string()).await;
    afc.get_file_info(remote.to_string()).await.is_err()
}

/// Stages `ipa` and upgrades the already-installed app it contains. For
/// iOS 17+ self-update, the Swift side calls Zag Store's own
/// `zag_gate4_install` instead, so the production path is what is tested.
pub fn stage_and_upgrade(target: &Target, ipa: &Path, self_update: bool, callback: Callback) -> Result<InstallTimings, String> {
    let remote = format!("PublicStaging/zag-lab-{:08x}.ipa", rand_u32());
    let rt = runtime();
    match target {
        Target::Legacy { peer, pairing } => rt.block_on(async {
            let provider = legacy_provider(peer, pairing)?;
            let mut t = InstallTimings::default();
            let start = Instant::now();
            let mut afc = timeout(STEP, AfcClient::connect(&provider)).await.map_err(|_| "AFC timed out")?.map_err(|e| format!("AFC: {e}"))?;
            t.connect_ms = start.elapsed().as_millis();
            emit(callback, 204, "Lockdown session and AFC ready");
            let start = Instant::now();
            t.bytes = upload(&mut afc, ipa, &remote, callback).await?;
            t.transfer_ms = start.elapsed().as_millis();
            let start = Instant::now();
            let mut ip = timeout(STEP, InstallationProxyClient::connect(&provider)).await.map_err(|_| "installation_proxy timed out")?.map_err(|e| format!("installation_proxy: {e}"))?;
            let result = upgrade(&mut ip, &remote, self_update, callback).await;
            t.install_ms = start.elapsed().as_millis();
            t.staged_cleanup_verified = cleanup(&mut afc, &remote).await;
            result.map(|_| t)
        }),
        Target::Modern { peer, pairing } => rt.block_on(async {
            let session_start = Instant::now();
            let remote = remote.clone();
            let ipa = ipa.to_path_buf();
            crate::zagcore::with_zag_device_session(peer, pairing, |_, _| {}, move |mut adapter, mut handshake| async move {
                let mut t = InstallTimings { connect_ms: session_start.elapsed().as_millis(), ..Default::default() };
                emit(callback, 204, "RemotePairing session and RSD ready");
                let start = Instant::now();
                let mut afc = AfcClient::connect_rsd(&mut adapter, &mut handshake).await.map_err(|e| format!("AFC: {e}"))?;
                t.bytes = upload(&mut afc, &ipa, &remote, callback).await?;
                t.transfer_ms = start.elapsed().as_millis();
                let start = Instant::now();
                let mut ip = InstallationProxyClient::connect_rsd(&mut adapter, &mut handshake).await.map_err(|e| format!("installation_proxy: {e}"))?;
                let result = upgrade(&mut ip, &remote, self_update, callback).await;
                t.install_ms = start.elapsed().as_millis();
                t.staged_cleanup_verified = cleanup(&mut afc, &remote).await;
                result.map(|_| t)
            })
            .await
        }),
    }
}

#[derive(Serialize, Default)]
pub struct LegacyCheck {
    stages: Vec<(String, bool, u128, String)>,
}

/// iOS 16 authenticated readiness: session, identity, inventory, profiles,
/// AFC round trip and cleanup. Counts and model only, never identifiers.
pub fn legacy_verify(peer: &str, pairing: &Path, afc_write: bool) -> LegacyCheck {
    let mut check = LegacyCheck::default();
    let rt = runtime();
    rt.block_on(async {
        let mut step = |name: &str, start: Instant, result: Result<String, String>| -> bool {
            let ok = result.is_ok();
            check.stages.push((name.into(), ok, start.elapsed().as_millis(), result.unwrap_or_else(|e| e)));
            ok
        };
        let start = Instant::now();
        let provider = match legacy_provider(peer, pairing) {
            Ok(p) => p,
            Err(e) => return step("pairing", start, Err(e)),
        };
        let start = Instant::now();
        let identity = async {
            let mut lockdown = LockdownClient::connect(&provider).await.map_err(|e| format!("tcp/lockdown: {e}"))?;
            lockdown.start_session(&provider.get_pairing_file().await.map_err(|e| e.to_string())?).await.map_err(|e| format!("session: {e}"))?;
            let udid = lockdown.get_value(Some("UniqueDeviceID"), None).await.map_err(|e| e.to_string())?;
            let model = lockdown.get_value(Some("ProductType"), None).await.ok().and_then(|v| v.as_string().map(str::to_owned)).unwrap_or_default();
            let version = lockdown.get_value(Some("ProductVersion"), None).await.ok().and_then(|v| v.as_string().map(str::to_owned)).unwrap_or_default();
            let expected = provider.pairing_file.udid.clone();
            match expected {
                Some(e) if udid.as_string() == Some(e.as_str()) => Ok(format!("{model} iOS {version}; matches pairing record")),
                Some(_) => Err(format!("{model}: device differs from pairing record")),
                None => Ok(format!("{model} iOS {version}; pairing record has no device ID")),
            }
        };
        if !step("session_identity", start, timeout(STEP, identity).await.unwrap_or(Err("timed out".into()))) {
            return false;
        }
        let start = Instant::now();
        let apps = async {
            let mut ip = InstallationProxyClient::connect(&provider).await.map_err(|e| e.to_string())?;
            ip.get_apps(Some("User"), None).await.map(|a| format!("{} user apps", a.len())).map_err(|e| e.to_string())
        };
        step("inventory", start, timeout(STEP, apps).await.unwrap_or(Err("timed out".into())));
        let start = Instant::now();
        let profiles = async {
            let mut m = MisagentClient::connect(&provider).await.map_err(|e| e.to_string())?;
            m.copy_all().await.map(|p| format!("{} profiles read back", p.len())).map_err(|e| e.to_string())
        };
        step("profiles", start, timeout(STEP, profiles).await.unwrap_or(Err("timed out".into())));
        if afc_write {
            let start = Instant::now();
            let round_trip = async {
                let mut afc = AfcClient::connect(&provider).await.map_err(|e| e.to_string())?;
                let remote = format!("PublicStaging/zag-lab-{:08x}.txt", rand_u32());
                let payload: Vec<u8> = (0..64u8).collect();
                {
                    let mut f = afc.open(remote.clone(), AfcFopenMode::WrOnly).await.map_err(|e| e.to_string())?;
                    f.write_entire(&payload).await.map_err(|e| e.to_string())?;
                    f.close().await.map_err(|e| e.to_string())?;
                }
                let back = {
                    let mut f = afc.open(remote.clone(), AfcFopenMode::RdOnly).await.map_err(|e| e.to_string())?;
                    let b = f.read_entire().await.map_err(|e| e.to_string())?;
                    f.close().await.map_err(|e| e.to_string())?;
                    b
                };
                let gone = cleanup(&mut afc, &remote).await;
                match (back == payload, gone) {
                    (true, true) => Ok("64 bytes written, read back, removed; absence verified".to_string()),
                    (false, _) => Err("read-back differs".to_string()),
                    (true, false) => Err("temporary file still present".to_string()),
                }
            };
            step("afc_round_trip", start, timeout(STEP, round_trip).await.unwrap_or(Err("timed out".into())));
        }
        true
    });
    check
}

/// Installs `profile` (the lab's own embedded profile: identical bytes, so
/// idempotent) and confirms it is present in the device's readback. This is
/// the device half of profile-only renewal. iOS 16 only; iOS 17+ uses Zag
/// Store's own `zag_install_profiles`.
pub fn legacy_profile_round_trip(peer: &str, pairing: &Path, profile: &[u8]) -> Result<String, String> {
    let rt = runtime();
    rt.block_on(async {
        let provider = legacy_provider(peer, pairing)?;
        let start = Instant::now();
        let mut m = timeout(STEP, MisagentClient::connect(&provider)).await.map_err(|_| "timed out")?.map_err(|e| e.to_string())?;
        m.install(profile.to_vec()).await.map_err(|e| format!("install: {e}"))?;
        let all = m.copy_all().await.map_err(|e| format!("readback: {e}"))?;
        let present = all.iter().any(|p| p.as_slice() == profile);
        if present {
            Ok(format!("installed and read back ({} profiles) in {} ms", all.len(), start.elapsed().as_millis()))
        } else {
            Err(format!("installed, but not found among {} read-back profiles", all.len()))
        }
    })
}

pub fn rand_u32() -> u32 {
    let mut b = [0u8; 4];
    getrandom::getrandom(&mut b).expect("random");
    u32::from_le_bytes(b)
}

/// Recovery: removes only files this lab created (`zag-lab-*`) from
/// PublicStaging and verifies they are gone. Never touches anything else.
pub fn cleanup_staging(target: &Target) -> Result<(usize, usize), String> {
    async fn sweep(afc: &mut AfcClient) -> Result<(usize, usize), String> {
        let names = afc.list_dir("PublicStaging".to_string()).await.map_err(|e| format!("list: {e}"))?;
        let ours: Vec<String> = names.into_iter().filter(|n| n.starts_with("zag-lab-")).collect();
        let mut removed = 0;
        for name in &ours {
            if cleanup(afc, &format!("PublicStaging/{name}")).await {
                removed += 1;
            }
        }
        Ok((removed, ours.len() - removed))
    }
    let rt = runtime();
    match target {
        Target::Legacy { peer, pairing } => rt.block_on(async {
            let provider = legacy_provider(peer, pairing)?;
            let mut afc = AfcClient::connect(&provider).await.map_err(|e| format!("AFC: {e}"))?;
            sweep(&mut afc).await
        }),
        Target::Modern { peer, pairing } => rt.block_on(async {
            crate::zagcore::with_zag_device_session(peer, pairing, |_, _| {}, |mut adapter, mut handshake| async move {
                let mut afc = AfcClient::connect_rsd(&mut adapter, &mut handshake).await.map_err(|e| format!("AFC: {e}"))?;
                sweep(&mut afc).await
            })
            .await
        }),
    }
}
