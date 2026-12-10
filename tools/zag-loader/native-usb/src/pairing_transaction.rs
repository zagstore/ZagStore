//! Replacing the Mac's usbmuxd pair record as a recoverable transaction.
//!
//! Before a candidate record is saved, the previous record (if any) and a journal
//! are written privately to ~/Library/Application Support/Zag Loader/PairingTransactions
//! (0700 directory, 0600 files). Any process of this user can already read the same
//! record from usbmuxd, so the backup adds no new exposure; it exists only while a
//! change is in flight. Files are keyed by a digest of the UDID; journals hold only
//! digests, never identifiers or key material.
//!
//! After the save, or on the next pairing operation if this helper was interrupted,
//! the live record is checked against the device and `decide` either commits, keeps a
//! working record someone else saved, or restores the previous record. A transient
//! failure (locked, disconnected, timeout) never commits or rolls back.
// Public builds only check for an unresolved journal before exporting.
#![cfg_attr(not(feature = "native-install-dev"), allow(dead_code))]
use idevice::{IdeviceError, pairing_file::PairingFile};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{fs::{self, File, OpenOptions}, io::Write, os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt}, path::{Path, PathBuf}};

/// What the device says about a stored record.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Probe {
    /// A session started and the live device identity matched.
    Verified,
    /// The device definitively refused this host, or the record belongs to another device.
    Rejected,
    /// usbmuxd holds no readable record.
    Missing,
    /// Could not decide now (locked, disconnected, timeout, unknown error).
    Unavailable,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Decision {
    /// The candidate is live and verified: drop the backup.
    Commit,
    /// A different record is live and verified (for example Finder trust): keep it.
    KeepWorking,
    /// The previous record is live again (never replaced, or already restored).
    AlreadyPrevious,
    /// Restore the backed-up previous record.
    RestorePrevious,
    /// Nothing to restore; records are never deleted.
    NoPrevious,
    /// Decide later, with the device available.
    Pending,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Journal {
    pub version: u32,
    pub operation: String,
    pub created: u64,
    /// Identity digest of the record being installed.
    pub candidate: String,
    /// Identity digest of the record being replaced, if usbmuxd had a readable one.
    pub previous: Option<String>,
    /// SHA-256 of the backup file bytes.
    pub previous_sha256: Option<String>,
}

pub fn decide(live: Probe, live_identity: Option<&str>, journal: &Journal) -> Decision {
    let previous = journal.previous.as_deref();
    match live {
        Probe::Unavailable => Decision::Pending,
        Probe::Verified if live_identity == Some(journal.candidate.as_str()) => Decision::Commit,
        Probe::Verified => Decision::KeepWorking,
        Probe::Rejected | Probe::Missing => match previous {
            None => Decision::NoPrevious,
            Some(p) if live_identity == Some(p) => Decision::AlreadyPrevious,
            Some(_) => Decision::RestorePrevious,
        },
    }
}

/// Only definitive answers count as rejection; everything else is retried later.
pub fn classify(error: &(dyn std::error::Error + 'static)) -> Probe {
    match error.downcast_ref::<IdeviceError>() {
        Some(IdeviceError::InvalidHostID | IdeviceError::Rustls(_)) => Probe::Rejected,
        Some(_) => Probe::Unavailable,
        None if error.to_string() == IDENTITY_MISMATCH => Probe::Rejected,
        None => Probe::Unavailable,
    }
}

pub const IDENTITY_MISMATCH: &str = "Live device identity mismatch";

/// Stable across plist re-encoding: which host, which system, which host certificate.
pub fn identity(record: &PairingFile) -> String {
    let mut hash = Sha256::new();
    hash.update(b"zag-pair-record-identity/v1\n");
    hash.update(record.host_id.to_ascii_uppercase().as_bytes());
    hash.update(b"\n");
    hash.update(record.system_buid.to_ascii_uppercase().as_bytes());
    hash.update(b"\n");
    hash.update(record.host_certificate.as_ref());
    hex(&hash.finalize())
}

fn hex(bytes: &[u8]) -> String { bytes.iter().map(|b| format!("{b:02x}")).collect() }

pub struct Store { dir: PathBuf }

/// Held for the whole operation; released when dropped.
pub struct Lock(#[allow(dead_code)] File);

impl Store {
    pub fn open_default() -> Result<Store, Box<dyn std::error::Error>> {
        let home = std::env::var_os("HOME").ok_or("Home directory unavailable")?;
        let support = Path::new(&home).join("Library/Application Support/Zag Loader");
        Store::open(support.join("PairingTransactions"))
    }

    pub fn open(dir: PathBuf) -> Result<Store, Box<dyn std::error::Error>> {
        if let Some(parent) = dir.parent() { fs::create_dir_all(parent)?; }
        match fs::DirBuilder::new().mode(0o700).create(&dir) {
            Err(e) if e.kind() != std::io::ErrorKind::AlreadyExists => return Err(e.into()),
            _ => {}
        }
        let meta = fs::symlink_metadata(&dir)?;
        if !meta.is_dir() || meta.uid() != uid() || meta.mode() & 0o077 != 0 {
            return Err("Pairing transaction directory is not private".into());
        }
        Ok(Store { dir })
    }

    pub fn key(udid: &str) -> String {
        let mut hash = Sha256::new();
        hash.update(b"zag-pairing-transaction/v1\n");
        hash.update(udid.to_ascii_lowercase().as_bytes());
        hex(&hash.finalize())[..32].to_owned()
    }

    fn path(&self, key: &str, suffix: &str) -> PathBuf { self.dir.join(format!("{key}.{suffix}")) }

    pub fn lock(&self, key: &str) -> Result<Lock, Box<dyn std::error::Error>> {
        let file = OpenOptions::new().read(true).write(true).create(true).mode(0o600)
            .custom_flags(0x0100 /* O_NOFOLLOW */).open(self.path(key, "lock"))?;
        file.try_lock().map_err(|_| "Another pairing operation is in progress")?;
        Ok(Lock(file))
    }

    /// The journal is written (and synced) last, so a journal always has its backup.
    pub fn begin(&self, key: &str, journal: &Journal, previous: Option<&[u8]>) -> Result<(), Box<dyn std::error::Error>> {
        if self.pending(key)?.is_some() { return Err("An earlier pairing change has not been resolved".into()); }
        if journal.previous.is_some() != previous.is_some()
            || journal.previous_sha256.as_deref() != previous.map(|b| hex(&Sha256::digest(b))).as_deref() {
            return Err("Inconsistent pairing transaction".into());
        }
        let backup = self.path(key, "previous");
        let _ = fs::remove_file(&backup); // stale backup from a finished transaction
        if let Some(bytes) = previous { write_private(&backup, bytes)?; }
        let temporary = self.path(key, "journal.next");
        let _ = fs::remove_file(&temporary);
        write_private(&temporary, &serde_json::to_vec(journal)?)?;
        fs::rename(&temporary, self.path(key, "journal"))?;
        File::open(&self.dir)?.sync_all()?;
        Ok(())
    }

    /// A journal whose backup is missing or altered is reported, never acted on.
    pub fn pending(&self, key: &str) -> Result<Option<(Journal, Option<Vec<u8>>)>, Box<dyn std::error::Error>> {
        let path = self.path(key, "journal");
        let raw = match read_private(&path, 4096) {
            Ok(raw) => raw,
            Err(e) if e.downcast_ref::<std::io::Error>().is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound) => return Ok(None),
            Err(e) => return Err(e),
        };
        let journal: Journal = serde_json::from_slice(&raw).map_err(|_| "Unreadable pairing transaction journal")?;
        if journal.version != 1 || !is_digest(&journal.candidate)
            || journal.previous.as_deref().is_some_and(|p| !is_digest(p))
            || journal.previous.is_some() != journal.previous_sha256.is_some() {
            return Err("Unreadable pairing transaction journal".into());
        }
        let previous = match &journal.previous_sha256 {
            None => None,
            Some(expected) => {
                let bytes = read_private(&self.path(key, "previous"), 1024 * 1024)
                    .map_err(|_| "Pairing transaction backup is missing")?;
                if &hex(&Sha256::digest(&bytes)) != expected { return Err("Pairing transaction backup does not match its journal".into()); }
                Some(bytes)
            }
        };
        Ok(Some((journal, previous)))
    }

    /// Removing the journal is the commit point; the backup goes afterwards.
    pub fn finish(&self, key: &str) -> Result<(), Box<dyn std::error::Error>> {
        match fs::remove_file(self.path(key, "journal")) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
            _ => {}
        }
        File::open(&self.dir)?.sync_all()?;
        let _ = fs::remove_file(self.path(key, "previous"));
        Ok(())
    }
}

fn is_digest(value: &str) -> bool { value.len() == 64 && value.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) }

fn uid() -> u32 {
    unsafe extern "C" { fn getuid() -> u32; }
    unsafe { getuid() }
}

fn write_private(path: &Path, bytes: &[u8]) -> Result<(), Box<dyn std::error::Error>> {
    let mut file = OpenOptions::new().write(true).create_new(true).mode(0o600).custom_flags(0x0100).open(path)?;
    if let Err(e) = file.write_all(bytes).and_then(|_| file.sync_all()) {
        drop(file);
        let _ = fs::remove_file(path);
        return Err(e.into());
    }
    Ok(())
}

fn read_private(path: &Path, limit: u64) -> Result<Vec<u8>, Box<dyn std::error::Error>> {
    use std::io::Read;
    let file = OpenOptions::new().read(true).custom_flags(0x0100).open(path)?;
    let meta = file.metadata()?;
    if !meta.is_file() || meta.uid() != uid() || meta.permissions().mode() & 0o077 != 0 || meta.len() > limit {
        return Err("Pairing transaction file is not private".into());
    }
    let mut bytes = Vec::new();
    file.take(limit + 1).read_to_end(&mut bytes)?;
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn journal(previous: Option<&str>) -> Journal {
        Journal { version: 1, operation: "pair".into(), created: 1, candidate: "c".repeat(64),
                  previous: previous.map(str::to_owned), previous_sha256: None }
    }

    #[test]
    fn decisions_commit_only_the_verified_candidate_and_never_act_while_unavailable() {
        let p = "a".repeat(64); let c = "c".repeat(64); let other = "f".repeat(64);
        let j = journal(Some(&p));
        assert_eq!(decide(Probe::Verified, Some(&c), &j), Decision::Commit);
        assert_eq!(decide(Probe::Verified, Some(&other), &j), Decision::KeepWorking);
        assert_eq!(decide(Probe::Verified, Some(&p), &j), Decision::KeepWorking);
        assert_eq!(decide(Probe::Rejected, Some(&c), &j), Decision::RestorePrevious);
        assert_eq!(decide(Probe::Missing, None, &j), Decision::RestorePrevious);
        assert_eq!(decide(Probe::Rejected, Some(&p), &j), Decision::AlreadyPrevious);
        for identity in [None, Some(c.as_str()), Some(p.as_str())] {
            assert_eq!(decide(Probe::Unavailable, identity, &j), Decision::Pending);
        }
        let none = journal(None);
        assert_eq!(decide(Probe::Rejected, Some(&c), &none), Decision::NoPrevious);
        assert_eq!(decide(Probe::Missing, None, &none), Decision::NoPrevious);
        assert_eq!(decide(Probe::Verified, Some(&c), &none), Decision::Commit);
    }

    #[test]
    fn only_definitive_device_answers_count_as_rejection() {
        let rejected: Box<dyn std::error::Error> = Box::new(IdeviceError::InvalidHostID);
        assert_eq!(classify(rejected.as_ref()), Probe::Rejected);
        let mismatch: Box<dyn std::error::Error> = IDENTITY_MISMATCH.into();
        assert_eq!(classify(mismatch.as_ref()), Probe::Rejected);
        for transient in [IdeviceError::PasswordProtected, IdeviceError::Timeout, IdeviceError::DeviceNotFound,
                          IdeviceError::NoEstablishedConnection, IdeviceError::UnknownErrorType("X".into())] {
            let error: Box<dyn std::error::Error> = Box::new(transient);
            assert_eq!(classify(error.as_ref()), Probe::Unavailable);
        }
        let other: Box<dyn std::error::Error> = "socket closed".into();
        assert_eq!(classify(other.as_ref()), Probe::Unavailable);
    }

    fn scratch() -> PathBuf {
        let dir = std::env::temp_dir().join(format!("zag-pairing-tx-{}-{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        dir.join("PairingTransactions")
    }

    #[test]
    fn journal_round_trip_backup_integrity_and_commit_point() {
        let dir = scratch();
        let store = Store::open(dir.clone()).unwrap();
        assert_eq!(fs::metadata(&dir).unwrap().permissions().mode() & 0o777, 0o700);
        let key = Store::key("00008030-001A2B3C4D5E6F70");
        assert_eq!(key, Store::key("00008030-001a2b3c4d5e6f70"));
        assert!(!key.contains("00008030"));
        assert!(store.pending(&key).unwrap().is_none());

        let previous = b"previous record".to_vec();
        let mut j = journal(Some(&"a".repeat(64)));
        assert!(store.begin(&key, &j, Some(&previous)).is_err(), "backup hash must be recorded");
        j.previous_sha256 = Some(hex(&Sha256::digest(&previous)));
        store.begin(&key, &j, Some(&previous)).unwrap();
        for suffix in ["journal", "previous"] {
            assert_eq!(fs::metadata(store.path(&key, suffix)).unwrap().permissions().mode() & 0o777, 0o600);
        }
        let journal_text = fs::read_to_string(store.path(&key, "journal")).unwrap();
        assert!(!journal_text.contains("previous record") && !journal_text.to_ascii_lowercase().contains("00008030"));
        assert_eq!(store.pending(&key).unwrap(), Some((j.clone(), Some(previous.clone()))));
        assert!(store.begin(&key, &j, Some(&previous)).is_err(), "one transaction per device");

        fs::write(store.path(&key, "previous"), b"tampered").unwrap();
        assert!(store.pending(&key).is_err(), "altered backup is never restored");
        fs::remove_file(store.path(&key, "previous")).unwrap();
        assert!(store.pending(&key).is_err(), "missing backup is reported");
        write_private(&store.path(&key, "previous"), &previous).unwrap();

        store.finish(&key).unwrap();
        assert!(store.pending(&key).unwrap().is_none());
        assert!(!store.path(&key, "previous").exists());
        store.finish(&key).unwrap();

        let fresh = journal(None);
        store.begin(&key, &fresh, None).unwrap();
        assert_eq!(store.pending(&key).unwrap(), Some((fresh, None)));
        store.finish(&key).unwrap();
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[test]
    fn concurrent_operations_on_one_device_are_refused() {
        let dir = scratch();
        let store = Store::open(dir.clone()).unwrap();
        let key = Store::key("00008030-001A2B3C4D5E6F70");
        let held = store.lock(&key).unwrap();
        assert!(store.lock(&key).is_err());
        drop(held);
        assert!(store.lock(&key).is_ok());
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[test]
    fn shared_or_linked_directories_are_refused() {
        let dir = scratch();
        fs::create_dir_all(&dir).unwrap();
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o755)).unwrap();
        assert!(Store::open(dir.clone()).is_err());
        let link = dir.with_file_name("linked");
        std::os::unix::fs::symlink(&dir, &link).unwrap();
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o700)).unwrap();
        assert!(Store::open(link).is_err());
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }
}
