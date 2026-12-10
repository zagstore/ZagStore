//! Archive compression benchmark on the device's local install path.
//!
//! The disposable "Zag Bench Payload" app exports its own signed bundle; the
//! lab repackages that identical bundle at each compression level and
//! upgrades the same installed app, measuring each stage separately.

use std::fs::File;
use std::io::{Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Instant;

use serde::{Deserialize, Serialize};
use zip::write::SimpleFileOptions;
use zip::CompressionMethod;

use crate::device::{emit, stage_and_upgrade, Callback, Target};

/// Only this disposable app may be installed by the benchmark.
pub const PAYLOAD_MARKER: &str = "zagstore.research.benchpayload";

#[derive(Deserialize)]
pub struct BenchRequest {
    pub export_zip: String,
    pub work_dir: String,
    pub modern: bool,
    pub peer: String,
    pub pairing_path: String,
    #[serde(default = "default_levels")]
    pub levels: Vec<i64>,
    #[serde(default = "default_rounds")]
    pub rounds: usize,
}
fn default_levels() -> Vec<i64> { vec![6, 1, 0] }
fn default_rounds() -> usize { 3 }

#[derive(Serialize)]
pub struct BenchRun {
    round: usize,
    level: i64,
    package_ms: u128,
    archive_bytes: u64,
    connect_ms: u128,
    transfer_ms: u128,
    install_ms: u128,
    total_ms: u128,
    staged_cleanup_verified: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

#[derive(Serialize)]
pub struct BenchReport {
    payload_bundle_bytes: u64,
    payload_files: usize,
    runs: Vec<BenchRun>,
}

/// Extracts the exported bundle and returns the `.app` directory. Executable
/// bits are restored for the main executable and every Mach-O file, since
/// some zip writers do not record Unix permissions.
pub fn prepare_payload(export_zip: &Path, work: &Path) -> Result<PathBuf, String> {
    let extract = work.join("payload");
    let _ = std::fs::remove_dir_all(&extract);
    std::fs::create_dir_all(&extract).map_err(|e| e.to_string())?;
    let mut archive = zip::ZipArchive::new(File::open(export_zip).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
    archive.extract(&extract).map_err(|e| format!("extract: {e}"))?;
    let app = find_app(&extract).ok_or("no .app bundle in the export")?;
    let info: plist::Dictionary = plist::from_file(app.join("Info.plist")).map_err(|e| format!("Info.plist: {e}"))?;
    let id = info.get("CFBundleIdentifier").and_then(|v| v.as_string()).unwrap_or_default();
    if !id.contains(PAYLOAD_MARKER) {
        return Err(format!("refusing: the export is not the disposable bench payload app"));
    }
    for path in walk(&app) {
        if is_macho(&path) {
            let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755));
        }
    }
    Ok(app)
}

fn find_app(dir: &Path) -> Option<PathBuf> {
    for entry in std::fs::read_dir(dir).ok()?.flatten() {
        let path = entry.path();
        if path.is_dir() {
            if path.extension().map(|e| e == "app").unwrap_or(false) {
                return Some(path);
            }
            if let Some(found) = find_app(&path) {
                return Some(found);
            }
        }
    }
    None
}

fn walk(dir: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let mut stack = vec![dir.to_path_buf()];
    while let Some(d) = stack.pop() {
        if let Ok(entries) = std::fs::read_dir(&d) {
            let mut entries: Vec<_> = entries.flatten().map(|e| e.path()).collect();
            entries.sort();
            for p in entries {
                if p.is_dir() { stack.push(p.clone()); } else { out.push(p); }
            }
        }
    }
    out.sort();
    out
}

fn is_macho(path: &Path) -> bool {
    let mut magic = [0u8; 4];
    File::open(path).and_then(|mut f| f.read_exact(&mut magic)).is_ok()
        && matches!(magic, [0xcf, 0xfa, 0xed, 0xfe] | [0xce, 0xfa, 0xed, 0xfe] | [0xca, 0xfe, 0xba, 0xbe])
}

/// Packages `app` as `Payload/<name>.app` at `level` (0 = stored), with the
/// same zlib deflate levels Zag Store's minizip-based packaging uses.
pub fn package(app: &Path, out: &Path, level: i64) -> Result<(u128, u64), String> {
    let start = Instant::now();
    let name = app.file_name().ok_or("bad app path")?.to_string_lossy().to_string();
    let mut writer = zip::ZipWriter::new(File::create(out).map_err(|e| e.to_string())?);
    let base = if level == 0 {
        SimpleFileOptions::default().compression_method(CompressionMethod::Stored)
    } else {
        SimpleFileOptions::default().compression_method(CompressionMethod::Deflated).compression_level(Some(level))
    };
    writer.add_directory("Payload/", base).map_err(|e| e.to_string())?;
    let mut dirs = std::collections::BTreeSet::new();
    let mut buffer = Vec::new();
    for path in walk(app) {
        let rel = path.strip_prefix(app).unwrap().to_string_lossy().replace('\\', "/");
        let mut parent = std::path::Path::new(&rel).parent();
        while let Some(p) = parent.filter(|p| !p.as_os_str().is_empty()) {
            dirs.insert(p.to_string_lossy().to_string());
            parent = p.parent();
        }
    }
    writer.add_directory(format!("Payload/{name}/"), base).map_err(|e| e.to_string())?;
    for d in &dirs {
        writer.add_directory(format!("Payload/{name}/{d}/"), base).map_err(|e| e.to_string())?;
    }
    for path in walk(app) {
        let rel = path.strip_prefix(app).unwrap().to_string_lossy().to_string();
        let mode = std::fs::metadata(&path).map(|m| m.permissions().mode()).unwrap_or(0o644);
        writer.start_file(format!("Payload/{name}/{rel}"), base.unix_permissions(mode & 0o777)).map_err(|e| e.to_string())?;
        buffer.clear();
        File::open(&path).and_then(|mut f| f.read_to_end(&mut buffer)).map_err(|e| e.to_string())?;
        writer.write_all(&buffer).map_err(|e| e.to_string())?;
    }
    writer.finish().map_err(|e| e.to_string())?;
    let size = std::fs::metadata(out).map_err(|e| e.to_string())?.len();
    Ok((start.elapsed().as_millis(), size))
}

pub fn run(request: BenchRequest, callback: Callback) -> Result<BenchReport, String> {
    let work = PathBuf::from(&request.work_dir);
    let app = prepare_payload(Path::new(&request.export_zip), &work)?;
    let files = walk(&app);
    let bytes = files.iter().filter_map(|p| std::fs::metadata(p).ok()).map(|m| m.len()).sum();
    let target = if request.modern {
        Target::Modern { peer: request.peer.clone(), pairing: PathBuf::from(&request.pairing_path) }
    } else {
        Target::Legacy { peer: request.peer.clone(), pairing: PathBuf::from(&request.pairing_path) }
    };
    let mut runs = Vec::new();
    for round in 0..request.rounds {
        // Rotate the order each round so drift (thermal, battery) is shared.
        let mut levels = request.levels.clone();
        let count = levels.len().max(1);
        levels.rotate_left(round % count);
        for level in levels {
            emit(callback, 700, format!("Round {} level {level}: packaging", round + 1));
            let ipa = work.join(format!("bench-{level}.ipa"));
            let run = match package(&app, &ipa, level) {
                Err(error) => BenchRun { round: round + 1, level, package_ms: 0, archive_bytes: 0, connect_ms: 0, transfer_ms: 0, install_ms: 0, total_ms: 0, staged_cleanup_verified: false, error: Some(error) },
                Ok((package_ms, archive_bytes)) => {
                    emit(callback, 701, format!("Round {} level {level}: installing", round + 1));
                    match stage_and_upgrade(&target, &ipa, false, callback) {
                        Ok(t) => BenchRun {
                            round: round + 1, level, package_ms, archive_bytes, connect_ms: t.connect_ms, transfer_ms: t.transfer_ms, install_ms: t.install_ms,
                            total_ms: package_ms + t.connect_ms + t.transfer_ms + t.install_ms, staged_cleanup_verified: t.staged_cleanup_verified, error: None,
                        },
                        Err(error) => BenchRun { round: round + 1, level, package_ms, archive_bytes, connect_ms: 0, transfer_ms: 0, install_ms: 0, total_ms: 0, staged_cleanup_verified: false, error: Some(error) },
                    }
                }
            };
            let _ = std::fs::remove_file(&ipa);
            emit(callback, 702, serde_json::to_string(&run).unwrap_or_default());
            runs.push(run);
        }
    }
    Ok(BenchReport { payload_bundle_bytes: bytes, payload_files: files.len(), runs })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn packages_identical_content_at_every_level() {
        let dir = std::env::temp_dir().join(format!("zag-bench-test-{}", crate::device::rand_u32()));
        let app = dir.join("ZagBenchPayload.app");
        std::fs::create_dir_all(app.join("Sub")).unwrap();
        std::fs::write(app.join("Info.plist"), b"<plist/>").unwrap();
        std::fs::write(app.join("Sub/data.bin"), vec![7u8; 200_000]).unwrap();
        let mut exe = vec![0xcf, 0xfa, 0xed, 0xfe];
        exe.extend(vec![1u8; 1000]);
        std::fs::write(app.join("ZagBenchPayload"), &exe).unwrap();
        std::fs::set_permissions(app.join("ZagBenchPayload"), std::fs::Permissions::from_mode(0o755)).unwrap();
        let mut sizes = Vec::new();
        for level in [6, 1, 0] {
            let out = dir.join(format!("{level}.ipa"));
            let (_, size) = package(&app, &out, level).unwrap();
            sizes.push(size);
            let mut z = zip::ZipArchive::new(File::open(&out).unwrap()).unwrap();
            let mut data = Vec::new();
            z.by_name("Payload/ZagBenchPayload.app/Sub/data.bin").unwrap().read_to_end(&mut data).unwrap();
            assert_eq!(data, vec![7u8; 200_000]);
            let exe_entry = z.by_name("Payload/ZagBenchPayload.app/ZagBenchPayload").unwrap();
            assert_eq!(exe_entry.unix_mode().unwrap() & 0o777, 0o755);
        }
        assert!(sizes[2] > sizes[0], "stored must be larger than deflated");
        std::fs::remove_dir_all(dir).unwrap();
    }
}
