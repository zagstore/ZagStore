//! Zag Transport Lab (research only). See ../README.md.

#[allow(dead_code, unused_imports, clippy::all)]
mod zagcore {
    include!(concat!(env!("OUT_DIR"), "/zagcore.rs"));
}

static SELF_BUNDLE_ID: std::sync::RwLock<String> = std::sync::RwLock::new(String::new());

/// The running research app's bundle ID (set from Swift at launch). Never
/// Zag Store's: an empty value matches nothing.
pub(crate) fn lab_self_bundle_id() -> String {
    let id = SELF_BUNDLE_ID.read().map(|v| v.clone()).unwrap_or_default();
    if id.is_empty() { "\u{0}".into() } else { id }
}

pub mod wg;
pub mod bench;
pub mod device;

use std::ffi::{c_char, CStr, CString};
use std::path::{Path, PathBuf};

use serde::Deserialize;
use serde_json::json;

fn input(ptr: *const c_char) -> String {
    if ptr.is_null() { return String::new(); }
    unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned()
}

fn output(value: serde_json::Value) -> *mut c_char {
    CString::new(value.to_string()).unwrap_or_default().into_raw()
}

fn parsed<T: for<'a> Deserialize<'a>>(ptr: *const c_char) -> Result<T, String> {
    serde_json::from_str(&input(ptr)).map_err(|e| format!("invalid request: {e}"))
}

/// # Safety
/// `value` must come from this library.
#[no_mangle]
pub unsafe extern "C" fn zag_lab_string_free(value: *mut c_char) {
    if !value.is_null() { drop(CString::from_raw(value)); }
}

#[no_mangle]
pub extern "C" fn zag_lab_set_bundle_id(bundle_id: *const c_char) {
    if let Ok(mut slot) = SELF_BUNDLE_ID.write() { *slot = input(bundle_id); }
}

#[no_mangle]
pub extern "C" fn zag_wg_generate_keys() -> *mut c_char {
    output(serde_json::to_value(wg::generate_keys()).unwrap_or_default())
}

#[no_mangle]
pub extern "C" fn zag_wg_start(config_json: *const c_char) -> *mut c_char {
    match parsed::<wg::EndpointConfig>(config_json).and_then(wg::start) {
        Ok(()) => output(json!({"ok": true})),
        Err(error) => output(json!({"ok": false, "error": error})),
    }
}

#[no_mangle]
pub extern "C" fn zag_wg_stop() { wg::stop(); }

#[no_mangle]
pub extern "C" fn zag_wg_stats() -> *mut c_char {
    output(serde_json::to_value(wg::stats()).unwrap_or_default())
}

#[derive(Deserialize)]
struct LegacyRequest { peer: String, pairing_path: String, #[serde(default)] afc_write: bool, #[serde(default)] profile_path: Option<String> }

#[no_mangle]
pub extern "C" fn zag_lab_legacy_verify(request: *const c_char) -> *mut c_char {
    match parsed::<LegacyRequest>(request) {
        Ok(r) => output(serde_json::to_value(device::legacy_verify(&r.peer, Path::new(&r.pairing_path), r.afc_write)).unwrap_or_default()),
        Err(error) => output(json!({"error": error})),
    }
}

#[no_mangle]
pub extern "C" fn zag_lab_legacy_profile(request: *const c_char) -> *mut c_char {
    let result = parsed::<LegacyRequest>(request).and_then(|r| {
        let bytes = std::fs::read(r.profile_path.as_deref().ok_or("profile_path missing")?).map_err(|e| e.to_string())?;
        device::legacy_profile_round_trip(&r.peer, Path::new(&r.pairing_path), &bytes)
    });
    match result {
        Ok(message) => output(json!({"ok": true, "result": message})),
        Err(error) => output(json!({"ok": false, "error": error})),
    }
}

#[derive(Deserialize)]
struct StageRequest { modern: bool, peer: String, pairing_path: String, ipa_path: String, #[serde(default)] self_update: bool }

/// Blocking. Self-update is only accepted for the running lab's own bundle,
/// which the Swift side guarantees by packaging `Bundle.main` itself.
#[no_mangle]
pub extern "C" fn zag_lab_stage_upgrade(request: *const c_char, callback: Option<device::Callback>) -> *mut c_char {
    let Some(callback) = callback else { return output(json!({"ok": false, "error": "no callback"})) };
    let result = parsed::<StageRequest>(request).and_then(|r| {
        let target = if r.modern {
            device::Target::Modern { peer: r.peer, pairing: PathBuf::from(r.pairing_path) }
        } else {
            device::Target::Legacy { peer: r.peer, pairing: PathBuf::from(r.pairing_path) }
        };
        device::stage_and_upgrade(&target, Path::new(&r.ipa_path), r.self_update, callback)
    });
    match result {
        Ok(t) => output(json!({"ok": true, "timings": t})),
        Err(error) => output(json!({"ok": false, "error": error})),
    }
}

#[derive(Deserialize)]
struct PackageRequest { app_dir: String, out: String, level: i64 }

#[no_mangle]
pub extern "C" fn zag_lab_package(request: *const c_char) -> *mut c_char {
    match parsed::<PackageRequest>(request).and_then(|r| bench::package(Path::new(&r.app_dir), Path::new(&r.out), r.level)) {
        Ok((ms, bytes)) => output(json!({"ok": true, "ms": ms as u64, "bytes": bytes})),
        Err(error) => output(json!({"ok": false, "error": error})),
    }
}

#[no_mangle]
pub extern "C" fn zag_lab_bench(request: *const c_char, callback: Option<device::Callback>) -> *mut c_char {
    let Some(callback) = callback else { return output(json!({"ok": false, "error": "no callback"})) };
    match parsed::<bench::BenchRequest>(request).and_then(|r| bench::run(r, callback)) {
        Ok(report) => output(json!({"ok": true, "report": report})),
        Err(error) => output(json!({"ok": false, "error": error})),
    }
}

#[derive(Deserialize)]
struct CleanupRequest { modern: bool, peer: String, pairing_path: String }

#[no_mangle]
pub extern "C" fn zag_lab_cleanup_staging(request: *const c_char) -> *mut c_char {
    let result = parsed::<CleanupRequest>(request).and_then(|r| {
        let target = if r.modern {
            device::Target::Modern { peer: r.peer, pairing: PathBuf::from(r.pairing_path) }
        } else {
            device::Target::Legacy { peer: r.peer, pairing: PathBuf::from(r.pairing_path) }
        };
        device::cleanup_staging(&target)
    });
    match result {
        Ok((removed, remaining)) => output(json!({"ok": true, "removed": removed, "remaining": remaining})),
        Err(error) => output(json!({"ok": false, "error": error})),
    }
}
