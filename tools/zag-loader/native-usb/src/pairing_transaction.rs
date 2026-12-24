//! Changing the Mac's usbmuxd pair record for one device, recoverably.
//!
//! The two operations have different semantics because only one of them changes
//! the device. iOS keeps one trusted entry per computer (SystemBUID), so Pair Device
//! replaces the device's trust for this Mac the moment the user taps Trust; the old
//! Mac record can never work again. Pair Device therefore recovers *forward*: the
//! complete candidate record is written before the Pair request is sent, and once
//! the device accepts it, it is kept. Import Mac Trust File does not touch the
//! device, so it may roll back to the previous record; a rollback is only reported
//! when the device accepts the restored record, never because bytes match.
//!
//! Journals and record captures are keyed by a device digest and kept while a
//! change is in flight. macOS uses a 0700 directory and 0600 files. Windows protects
//! both the journal and each record capture with current-user DPAPI. If the device
//! cannot answer, recovery leaves the journal intact.
//!
//! Finder, Xcode and macOS write the same usbmuxd records and cannot be locked out.
//! A live record that is neither the previous one nor the candidate was written by
//! one of them: it is never overwritten while it works or while Import is resolving,
//! and it is reported as `externally_replaced`. Each save re-reads the live record
//! first; usbmuxd has no compare-and-swap, so a write landing in the milliseconds
//! between that read and the save is only caught by the verification afterwards.
// Public builds only check for an unresolved journal before exporting.
#![cfg_attr(not(any(feature = "native-install-dev", feature = "windows-native-install")), allow(dead_code))]
use idevice::{IdeviceError, pairing_file::PairingFile};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{fs::{self, File}, path::{Path, PathBuf}};
#[cfg(unix)]
use std::{fs::OpenOptions, io::Write, os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt}};
#[cfg(windows)]
use crate::windows_pairing_store as platform;

/// What the device says about a record.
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

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Operation { Pair, Import }

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    /// Pair Device: candidate captured, Pair request possibly sent, answer unknown.
    Requested,
    /// Pair Device: the device accepted; the record now includes its escrow bag.
    Accepted,
    /// Import Mac Trust File: about to save, or saved, the candidate.
    Saving,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Journal {
    pub version: u32,
    pub operation: Operation,
    pub state: State,
    pub created: u64,
    /// Identity digest of the record being installed.
    pub candidate: String,
    /// SHA-256 of the captured candidate file (Pair Device only).
    pub candidate_sha256: Option<String>,
    /// Identity digest of the record being replaced, if usbmuxd had a readable one.
    pub previous: Option<String>,
    /// SHA-256 of the backup file bytes.
    pub previous_sha256: Option<String>,
}

/// Resolution outcomes, as reported to the app.
pub mod outcome {
    pub const COMMITTED: &str = "committed";
    /// Pair Device finished after an interruption before the device's reply was kept:
    /// host trust works, but the escrow bag (only sent in that reply) is missing.
    pub const INCOMPLETE: &str = "recovered_incomplete";
    /// The device accepts the restored previous record.
    pub const ROLLED_BACK: &str = "rolled_back";
    /// The previous record is back but the device does not accept it.
    pub const PREVIOUS_UNTRUSTED: &str = "previous_untrusted";
    /// Pair Device: the device never accepted the candidate; the Mac record is as before.
    pub const NOT_PAIRED: &str = "not_paired";
    /// Finder, Xcode or macOS wrote another record meanwhile; it was left in place.
    pub const EXTERNALLY_REPLACED: &str = "externally_replaced";
    pub const NOT_CONFIRMED: &str = "not_confirmed";
    pub const PENDING: &str = "recovery_pending";
}

/// First step, from the live Mac record.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Step {
    Pending,
    Done(&'static str),
    /// Pair Device: ask the device about the captured candidate itself.
    ExamineCandidate,
    /// Import: put the previous record back, then ask the device about it.
    RestorePrevious,
}

/// A live record this transaction did not write and did not replace.
pub fn foreign(journal: &Journal, live_identity: Option<&str>) -> bool {
    live_identity.is_some_and(|id| id != journal.candidate && Some(id) != journal.previous.as_deref())
}

/// What a candidate the device accepts resolves to.
pub fn kept(journal: &Journal) -> &'static str {
    if journal.operation == Operation::Pair && journal.state == State::Requested { outcome::INCOMPLETE } else { outcome::COMMITTED }
}

pub fn plan(journal: &Journal, live: Probe, live_identity: Option<&str>) -> Step {
    let previous = live_identity.is_some() && live_identity == journal.previous.as_deref();
    match live {
        Probe::Unavailable => Step::Pending,
        Probe::Verified if live_identity == Some(journal.candidate.as_str()) => Step::Done(kept(journal)),
        // Pair: the device still trusts the old host, so it never took the candidate.
        Probe::Verified if previous => Step::Done(if journal.operation == Operation::Pair { outcome::NOT_PAIRED } else { outcome::ROLLED_BACK }),
        Probe::Verified => Step::Done(outcome::EXTERNALLY_REPLACED),
        // A dead foreign record: Pair may still save a candidate the device accepts,
        // because that is the device's current trust; Import never overwrites it.
        Probe::Rejected | Probe::Missing => match (journal.operation, &journal.previous) {
            (Operation::Pair, _) => Step::ExamineCandidate,
            (Operation::Import, _) if foreign(journal, live_identity) => Step::Done(outcome::EXTERNALLY_REPLACED),
            (Operation::Import, None) => Step::Done(outcome::NOT_CONFIRMED),
            (Operation::Import, Some(_)) => Step::RestorePrevious,
        },
    }
}

/// Pair Device, when the device refuses the candidate: whether to put the previous
/// Mac record back (never over a foreign one), and the outcome.
pub fn after_refusal(journal: &Journal, live_identity: Option<&str>) -> (bool, &'static str) {
    if foreign(journal, live_identity) { return (false, outcome::EXTERNALLY_REPLACED); }
    (journal.previous.is_some() && live_identity != journal.previous.as_deref(), outcome::NOT_PAIRED)
}

/// Pair Device, after asking the device about the candidate directly.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Examined {
    /// The device trusts the candidate: save it (forward recovery).
    Forward,
    Pending,
    /// The device never accepted it: leave (or put back) the previous Mac record.
    NotAccepted,
}

pub fn examine(candidate: Probe) -> Examined {
    match candidate {
        Probe::Verified => Examined::Forward,
        Probe::Unavailable => Examined::Pending,
        Probe::Rejected | Probe::Missing => Examined::NotAccepted,
    }
}

/// Import, after the previous record was restored: only the device's answer counts.
pub fn after_restore(restored: Probe) -> &'static str {
    match restored {
        Probe::Verified => outcome::ROLLED_BACK,
        Probe::Unavailable => outcome::PENDING,
        Probe::Rejected | Probe::Missing => outcome::PREVIOUS_UNTRUSTED,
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
        #[cfg(unix)]
        let support = PathBuf::from(std::env::var_os("HOME").ok_or("Home directory unavailable")?)
            .join("Library/Application Support/Zag Loader");
        #[cfg(windows)]
        let support = PathBuf::from(std::env::var_os("LOCALAPPDATA").ok_or("Local application data directory unavailable")?)
            .join("Zag Loader");
        Store::open(support.join("PairingTransactions"))
    }

    pub fn open(dir: PathBuf) -> Result<Store, Box<dyn std::error::Error>> {
        if let Some(parent) = dir.parent() { fs::create_dir_all(parent)?; }
        #[cfg(unix)]
        {
            match fs::DirBuilder::new().mode(0o700).create(&dir) {
                Err(e) if e.kind() != std::io::ErrorKind::AlreadyExists => return Err(e.into()),
                _ => {}
            }
            let meta = fs::symlink_metadata(&dir)?;
            if !meta.is_dir() || meta.uid() != uid() || meta.mode() & 0o077 != 0 {
                return Err("Pairing transaction directory is not private".into());
            }
        }
        #[cfg(windows)]
        platform::create_private_dir(&dir)?;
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
        #[cfg(unix)]
        let file = OpenOptions::new().read(true).write(true).create(true).mode(0o600)
            .custom_flags(0x0100 /* O_NOFOLLOW */).open(self.path(key, "lock"))?;
        #[cfg(windows)]
        let file = platform::open_lock(&self.path(key, "lock"))?;
        file.try_lock().map_err(|_| "Another pairing operation is in progress")?;
        Ok(Lock(file))
    }

    /// The journal is written (and synced) last, so a journal always has its files.
    pub fn begin(&self, key: &str, journal: &Journal, previous: Option<&[u8]>, candidate: Option<&[u8]>) -> Result<(), Box<dyn std::error::Error>> {
        if self.pending(key)?.is_some() { return Err("An earlier pairing change has not been resolved".into()); }
        if journal.previous.is_some() != previous.is_some()
            || journal.previous_sha256.as_deref() != previous.map(|b| hex(&Sha256::digest(b))).as_deref() {
            return Err("Inconsistent pairing transaction".into());
        }
        self.clear(key);
        if let Some(bytes) = previous { write_private(&self.path(key, "previous"), bytes)?; }
        self.commit_journal(key, journal, candidate)
    }

    /// Replace the captured candidate and state in one step (the journal names the file).
    pub fn advance(&self, key: &str, journal: &Journal, candidate: &[u8]) -> Result<(), Box<dyn std::error::Error>> {
        let (old, _, _) = self.pending(key)?.ok_or("No pairing transaction to advance")?;
        self.commit_journal(key, journal, Some(candidate))?;
        if let Some(sha) = old.candidate_sha256.filter(|s| Some(s) != journal.candidate_sha256.as_ref()) {
            let _ = fs::remove_file(self.candidate_path(key, &sha));
        }
        Ok(())
    }

    fn candidate_path(&self, key: &str, sha: &str) -> PathBuf { self.path(key, &format!("candidate-{}", &sha[..16])) }

    fn commit_journal(&self, key: &str, journal: &Journal, candidate: Option<&[u8]>) -> Result<(), Box<dyn std::error::Error>> {
        if journal.candidate_sha256.as_deref() != candidate.map(|b| hex(&Sha256::digest(b))).as_deref() {
            return Err("Inconsistent pairing transaction".into());
        }
        if let (Some(bytes), Some(sha)) = (candidate, &journal.candidate_sha256) {
            let path = self.candidate_path(key, sha);
            // A prior journal can still refer to this capture. Preserve it
            // until the new journal is durable, even when the bytes are unchanged.
            if path.try_exists()? {
                if read_private(&path, 1024 * 1024)? != bytes {
                    return Err("Pairing transaction capture already differs".into());
                }
            } else {
                write_private(&path, bytes)?;
            }
        }
        let temporary = self.path(key, "journal.next");
        let _ = fs::remove_file(&temporary);
        write_private(&temporary, &serde_json::to_vec(journal)?)?;
        let destination = self.path(key, "journal");
        #[cfg(unix)]
        {
            fs::rename(&temporary, destination)?;
            File::open(&self.dir)?.sync_all()?;
        }
        #[cfg(windows)]
        platform::replace(&temporary, &destination)?;
        Ok(())
    }

    /// Stale files of a finished transaction for this device.
    fn clear(&self, key: &str) {
        let prefix = format!("{key}.");
        if let Ok(entries) = fs::read_dir(&self.dir) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().into_owned();
                if name.starts_with(&prefix) && !name.ends_with(".lock") && !name.ends_with(".journal") {
                    let _ = fs::remove_file(entry.path());
                }
            }
        }
    }

    /// A journal whose files are missing or altered is reported, never acted on.
    pub fn pending(&self, key: &str) -> Result<Option<(Journal, Option<Vec<u8>>, Option<Vec<u8>>)>, Box<dyn std::error::Error>> {
        let path = self.path(key, "journal");
        let raw = match read_private(&path, 4096) {
            Ok(raw) => raw,
            Err(e) if e.downcast_ref::<std::io::Error>().is_some_and(|e| e.kind() == std::io::ErrorKind::NotFound) => return Ok(None),
            Err(e) => return Err(e),
        };
        let journal: Journal = serde_json::from_slice(&raw).map_err(|_| "Unreadable pairing transaction journal")?;
        let pair = journal.operation == Operation::Pair;
        if journal.version != 1 || !is_digest(&journal.candidate)
            || journal.previous.as_deref().is_some_and(|p| !is_digest(p))
            || journal.previous.is_some() != journal.previous_sha256.is_some()
            || pair != journal.candidate_sha256.is_some()
            || pair == (journal.state == State::Saving)
            || journal.candidate_sha256.as_deref().is_some_and(|s| !is_digest(s)) {
            return Err("Unreadable pairing transaction journal".into());
        }
        let load = |path: PathBuf, expected: &str| -> Result<Vec<u8>, Box<dyn std::error::Error>> {
            let bytes = read_private(&path, 1024 * 1024).map_err(|_| "Pairing transaction file is missing")?;
            if hex(&Sha256::digest(&bytes)) != expected { return Err("Pairing transaction file does not match its journal".into()); }
            Ok(bytes)
        };
        let previous = journal.previous_sha256.as_deref().map(|s| load(self.path(key, "previous"), s)).transpose()?;
        let candidate = journal.candidate_sha256.as_deref().map(|s| load(self.candidate_path(key, s), s)).transpose()?;
        Ok(Some((journal, previous, candidate)))
    }

    /// Removing the journal is the commit point; the record copies go afterwards.
    pub fn finish(&self, key: &str) -> Result<(), Box<dyn std::error::Error>> {
        let journal = self.path(key, "journal");
        #[cfg(unix)]
        let retire = fs::remove_file(journal);
        #[cfg(windows)]
        let retire = platform::replace(&journal, &self.path(key, "finished"));
        match retire {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
            _ => {}
        }
        #[cfg(unix)]
        File::open(&self.dir)?.sync_all()?;
        self.clear(key);
        Ok(())
    }
}

fn is_digest(value: &str) -> bool { value.len() == 64 && value.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) }

#[cfg(unix)]
fn uid() -> u32 {
    unsafe extern "C" { fn getuid() -> u32; }
    unsafe { getuid() }
}

#[cfg(unix)]
fn write_private(path: &Path, bytes: &[u8]) -> Result<(), Box<dyn std::error::Error>> {
    let mut file = OpenOptions::new().write(true).create_new(true).mode(0o600).custom_flags(0x0100).open(path)?;
    if let Err(e) = file.write_all(bytes).and_then(|_| file.sync_all()) {
        drop(file);
        let _ = fs::remove_file(path);
        return Err(e.into());
    }
    Ok(())
}

#[cfg(unix)]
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

#[cfg(windows)]
fn write_private(path: &Path, bytes: &[u8]) -> Result<(), Box<dyn std::error::Error>> {
    Ok(platform::write_private(path, bytes)?)
}

#[cfg(windows)]
fn read_private(path: &Path, limit: u64) -> Result<Vec<u8>, Box<dyn std::error::Error>> {
    Ok(platform::read_private(path, limit)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn journal(operation: Operation, state: State, previous: Option<&str>) -> Journal {
        Journal { version: 1, operation, state, created: 1, candidate: "c".repeat(64),
                  candidate_sha256: (operation == Operation::Pair).then(|| "d".repeat(64)),
                  previous: previous.map(str::to_owned), previous_sha256: previous.map(|_| "e".repeat(64)) }
    }

    #[test]
    fn unavailable_devices_never_resolve_either_operation() {
        let p = "a".repeat(64); let c = "c".repeat(64);
        for j in [journal(Operation::Pair, State::Requested, Some(&p)), journal(Operation::Pair, State::Accepted, None),
                  journal(Operation::Import, State::Saving, Some(&p))] {
            for identity in [None, Some(c.as_str()), Some(p.as_str())] {
                assert_eq!(plan(&j, Probe::Unavailable, identity), Step::Pending);
            }
        }
        assert_eq!(examine(Probe::Unavailable), Examined::Pending);
        assert_eq!(after_restore(Probe::Unavailable), outcome::PENDING);
    }

    #[test]
    fn pair_device_recovers_forward_and_never_rolls_back_device_trust() {
        let p = "a".repeat(64); let c = "c".repeat(64); let other = "f".repeat(64);
        let requested = journal(Operation::Pair, State::Requested, Some(&p));
        let accepted = journal(Operation::Pair, State::Accepted, Some(&p));
        assert_eq!(plan(&accepted, Probe::Verified, Some(&c)), Step::Done(outcome::COMMITTED));
        // Without the device's reply the escrow bag is missing: never reported as complete.
        assert_eq!(plan(&requested, Probe::Verified, Some(&c)), Step::Done(outcome::INCOMPLETE));
        // A dead live record (old, candidate or foreign) always means: ask the device about the candidate.
        for j in [&requested, &accepted] {
            for (probe, identity) in [(Probe::Rejected, Some(p.as_str())), (Probe::Rejected, Some(c.as_str())),
                                      (Probe::Rejected, Some(other.as_str())), (Probe::Missing, None)] {
                assert_eq!(plan(j, probe, identity), Step::ExamineCandidate);
            }
        }
        assert_eq!(plan(&requested, Probe::Verified, Some(&p)), Step::Done(outcome::NOT_PAIRED));
        assert_eq!(plan(&requested, Probe::Verified, Some(&other)), Step::Done(outcome::EXTERNALLY_REPLACED));
        // Refused candidate: the previous record goes back, but never over a foreign record.
        assert_eq!(after_refusal(&requested, Some(&c)), (true, outcome::NOT_PAIRED));
        assert_eq!(after_refusal(&requested, None), (true, outcome::NOT_PAIRED));
        assert_eq!(after_refusal(&requested, Some(&p)), (false, outcome::NOT_PAIRED));
        assert_eq!(after_refusal(&requested, Some(&other)), (false, outcome::EXTERNALLY_REPLACED));
        assert_eq!(after_refusal(&journal(Operation::Pair, State::Requested, None), Some(&c)), (false, outcome::NOT_PAIRED));
        assert_eq!(examine(Probe::Verified), Examined::Forward);
        assert_eq!(examine(Probe::Rejected), Examined::NotAccepted);
        assert_eq!(examine(Probe::Missing), Examined::NotAccepted);
    }

    #[test]
    fn import_rolls_back_only_when_the_device_accepts_the_restored_record() {
        let p = "a".repeat(64); let c = "c".repeat(64);
        let j = journal(Operation::Import, State::Saving, Some(&p));
        assert_eq!(plan(&j, Probe::Verified, Some(&c)), Step::Done(outcome::COMMITTED));
        assert_eq!(plan(&j, Probe::Verified, Some(&p)), Step::Done(outcome::ROLLED_BACK));
        // Matching fingerprints are not enough: a dead previous record is restored and asked again.
        assert_eq!(plan(&j, Probe::Rejected, Some(&p)), Step::RestorePrevious);
        assert_eq!(plan(&j, Probe::Rejected, Some(&c)), Step::RestorePrevious);
        assert_eq!(plan(&j, Probe::Missing, None), Step::RestorePrevious);
        assert_eq!(after_restore(Probe::Verified), outcome::ROLLED_BACK);
        assert_eq!(after_restore(Probe::Rejected), outcome::PREVIOUS_UNTRUSTED);
        assert_eq!(after_restore(Probe::Missing), outcome::PREVIOUS_UNTRUSTED);
        let none = journal(Operation::Import, State::Saving, None);
        assert_eq!(plan(&none, Probe::Rejected, Some(&c)), Step::Done(outcome::NOT_CONFIRMED));
        assert_eq!(plan(&none, Probe::Missing, None), Step::Done(outcome::NOT_CONFIRMED));
    }

    #[test]
    fn records_written_by_finder_or_xcode_are_never_overwritten() {
        let p = "a".repeat(64); let c = "c".repeat(64); let other = "f".repeat(64);
        for j in [journal(Operation::Import, State::Saving, Some(&p)), journal(Operation::Import, State::Saving, None),
                  journal(Operation::Pair, State::Accepted, Some(&p))] {
            assert!(foreign(&j, Some(&other)) && !foreign(&j, Some(&c)) && !foreign(&j, None));
            assert_eq!(plan(&j, Probe::Verified, Some(&other)), Step::Done(outcome::EXTERNALLY_REPLACED));
        }
        // Import resolves a dead foreign record without writing anything.
        let import = journal(Operation::Import, State::Saving, Some(&p));
        assert_eq!(plan(&import, Probe::Rejected, Some(&other)), Step::Done(outcome::EXTERNALLY_REPLACED));
        assert!(!foreign(&import, Some(&p)));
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
        // Create each test root atomically. Timestamp-only names can collide
        // when Windows runs adjacent tests on coarse-resolution temp volumes.
        let temp = std::env::temp_dir();
        for attempt in 0..128u32 {
            let name = format!("zag-pairing-tx-{}-{}-{attempt}", std::process::id(),
                std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos());
            let root = temp.join(name);
            match fs::create_dir(&root) {
                Ok(()) => return root.join("PairingTransactions"),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(error) => panic!("could not create unique test directory: {error}"),
            }
        }
        panic!("could not allocate a unique pairing test directory")
    }

    fn sha(bytes: &[u8]) -> String { hex(&Sha256::digest(bytes)) }

    fn files(dir: &Path) -> Vec<String> {
        let mut names: Vec<_> = fs::read_dir(dir).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
        names.sort();
        names
    }

    #[test]
    fn pair_candidate_is_captured_before_the_request_and_advanced_atomically() {
        let dir = scratch();
        let store = Store::open(dir.clone()).unwrap();
        #[cfg(unix)]
        assert_eq!(fs::metadata(&dir).unwrap().permissions().mode() & 0o777, 0o700);
        let key = Store::key("00008030-001A2B3C4D5E6F70");
        assert_eq!(key, Store::key("00008030-001a2b3c4d5e6f70"));
        assert!(!key.contains("00008030"));

        let previous = b"previous record".to_vec();
        let early = b"candidate without escrow".to_vec();
        let late = b"candidate with escrow".to_vec();
        let mut j = journal(Operation::Pair, State::Requested, Some(&"a".repeat(64)));
        j.previous_sha256 = Some(sha(&previous));
        assert!(store.begin(&key, &j, Some(&previous), Some(&early)).is_err(), "candidate hash must be recorded");
        j.candidate_sha256 = Some(sha(&early));
        store.begin(&key, &j, Some(&previous), Some(&early)).unwrap();
        #[cfg(unix)]
        for name in files(&dir) {
            assert_eq!(fs::metadata(dir.join(&name)).unwrap().permissions().mode() & 0o777, 0o600, "{name}");
        }
        #[cfg(windows)]
        for (capture, secret) in [("previous", &previous), ("candidate", &early)] {
            let path = if capture == "previous" { store.path(&key, "previous") } else {
                store.candidate_path(&key, j.candidate_sha256.as_ref().unwrap())
            };
            let protected = fs::read(path).unwrap();
            assert!(!protected.windows(secret.len()).any(|part| part == secret.as_slice()),
                "{capture} record must be protected at rest");
        }
        let text = String::from_utf8(read_private(&store.path(&key, "journal"), 4096).unwrap()).unwrap();
        assert!(!text.contains("record") && !text.to_ascii_lowercase().contains("00008030"));
        assert_eq!(store.pending(&key).unwrap(), Some((j.clone(), Some(previous.clone()), Some(early.clone()))));
        assert!(store.begin(&key, &j, Some(&previous), Some(&early)).is_err(), "one transaction per device");

        let mut accepted = j.clone();
        accepted.state = State::Accepted;
        accepted.candidate_sha256 = Some(sha(&late));
        store.advance(&key, &accepted, &late).unwrap();
        assert_eq!(store.pending(&key).unwrap(), Some((accepted.clone(), Some(previous.clone()), Some(late.clone()))));
        assert_eq!(files(&dir).iter().filter(|n| n.contains(".candidate-")).count(), 1, "the early capture is replaced");

        fs::write(store.candidate_path(&key, accepted.candidate_sha256.as_ref().unwrap()), b"tampered").unwrap();
        assert!(store.pending(&key).is_err(), "an altered capture is never saved");
        fs::remove_file(store.candidate_path(&key, accepted.candidate_sha256.as_ref().unwrap())).unwrap();
        assert!(store.pending(&key).is_err(), "a missing capture is reported");

        store.finish(&key).unwrap();
        assert!(store.pending(&key).unwrap().is_none());
        assert!(files(&dir).is_empty(), "no record copies remain: {:?}", files(&dir));
        store.finish(&key).unwrap();
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[test]
    fn import_journal_keeps_only_the_previous_record_and_cleans_up() {
        let dir = scratch();
        let store = Store::open(dir.clone()).unwrap();
        let key = Store::key("0123456789abcdef0123456789abcdef01234567");
        let previous = b"previous record".to_vec();
        let mut j = journal(Operation::Import, State::Saving, Some(&"a".repeat(64)));
        j.previous_sha256 = Some(sha(&previous));
        assert!(store.begin(&key, &j, Some(&previous), Some(b"x")).is_err(), "import captures no candidate");
        store.begin(&key, &j, Some(&previous), None).unwrap();
        fs::write(store.path(&key, "previous"), b"tampered").unwrap();
        assert!(store.pending(&key).is_err(), "an altered backup is never restored");
        store.finish(&key).unwrap();
        assert!(files(&dir).is_empty());
        let fresh = journal(Operation::Import, State::Saving, None);
        store.begin(&key, &fresh, None, None).unwrap();
        assert_eq!(store.pending(&key).unwrap(), Some((fresh, None, None)));
        store.finish(&key).unwrap();
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[test]
    fn journals_with_inconsistent_semantics_are_refused() {
        let dir = scratch();
        let store = Store::open(dir.clone()).unwrap();
        let key = Store::key("0123456789abcdef0123456789abcdef01234567");
        let mut wrong = journal(Operation::Import, State::Requested, None);
        wrong.candidate_sha256 = None;
        store.begin(&key, &wrong, None, None).unwrap();
        assert!(store.pending(&key).is_err());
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

    #[cfg(windows)]
    #[test]
    fn encrypted_records_cannot_be_read_or_moved_into_another_device_scope() {
        let dir = scratch();
        let store = Store::open(dir.clone()).unwrap();
        let first = Store::key("first-device");
        let second = Store::key("other-device");
        let j = journal(Operation::Import, State::Saving, None);
        store.begin(&first, &j, None, None).unwrap();
        let encrypted = fs::read(store.path(&first, "journal")).unwrap();
        assert!(serde_json::from_slice::<Journal>(&encrypted).is_err());
        fs::write(store.path(&second, "journal"), encrypted).unwrap();
        assert!(store.pending(&second).is_err());
        assert_eq!(store.pending(&first).unwrap(), Some((j, None, None)));
        store.finish(&first).unwrap();
        store.finish(&second).unwrap();
        assert!(files(&dir).is_empty());
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[cfg(windows)]
    #[test]
    fn personal_export_cannot_replace_any_existing_file() {
        let dir = scratch();
        let _store = Store::open(dir.clone()).unwrap();
        let output = dir.join("fixture.mobiledevicepairing");
        platform::write_owner_file(&output, b"synthetic pairing export").unwrap();
        assert_eq!(platform::read_owner_input(&output, 1024).unwrap(), b"synthetic pairing export");
        assert!(platform::read_owner_input(&output, 2).is_err());
        assert!(platform::write_owner_file(&output, b"replacement").is_err());
        assert_eq!(fs::read(&output).unwrap(), b"synthetic pairing export");
        fs::remove_dir_all(dir.parent().unwrap()).unwrap();
    }

    #[cfg(unix)]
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
