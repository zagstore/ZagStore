//! Native Apple TV pairing records.
//!
//! One JSON record per paired device, holding this host's own Ed25519 identity
//! for that device and the device's long-term public key and identity. The
//! directory must be owned by the current user with mode 0700, records are
//! 0600 on Unix. Windows uses current-user DPAPI for every record and endpoint
//! cache. All writes use temporary files and an atomic commit. Records from other tools are never read or imported.
//!
//! Secrets (the host private key and both IRKs) live either inline in the
//! record (`zag-tvos-pairing/1`, the default) or in a `SecretVault`
//! (`zag-tvos-pairing/2`, which keeps only public identity in the file). The
//! macOS Keychain vault is opt-in through an explicit migration; an iOS
//! integration can provide its own vault behind the same trait.

use std::fs;
use std::path::{Path, PathBuf};
#[cfg(unix)]
use std::{
    fs::{DirBuilder, File, OpenOptions},
    io::{Read, Write},
    os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt},
};
#[cfg(windows)]
use std::os::windows::fs::MetadataExt;

#[cfg(windows)]
#[path = "../../windows/pairing_files.rs"]
mod pairing_files;

use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
use ed25519_dalek::{SigningKey, VerifyingKey};
use rand_core::{OsRng, RngCore};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};

use crate::Failure;

const FORMAT: &str = "zag-tvos-pairing/1";
const FORMAT_VAULT: &str = "zag-tvos-pairing/2";
const ENDPOINT_FORMAT: &str = "zag-tvos-endpoint/1";
/// A cached tunnel endpoint is a hint only: it is used for at most this long,
/// and every use is still authenticated by pair-verify and the RSD UDID.
pub const ENDPOINT_TTL_SECONDS: u64 = 6 * 3600;
const MAX_ENDPOINT_BYTES: u64 = 4096;
const MAX_SECRET_BYTES: usize = 4096;

/// Where a record's secrets are kept when they are not inline.
pub trait SecretVault: Send + Sync {
    /// Stable backend name recorded in the pairing file.
    fn name(&self) -> &'static str;
    fn put(&self, id: &str, secret: &[u8]) -> Result<(), Failure>;
    fn get(&self, id: &str) -> Result<Option<Vec<u8>>, Failure>;
    fn delete(&self, id: &str) -> Result<(), Failure>;
}

/// The login Keychain, as a non-synchronising generic password per record.
/// (The data-protection keychain needs a signed app with entitlements, which
/// the command-line helper is not.)
#[cfg(target_os = "macos")]
pub struct KeychainVault;

#[cfg(target_os = "macos")]
impl KeychainVault {
    const SERVICE: &'static str = "app.zagstore.zag-tvos.pairing";

    fn options(id: &str) -> security_framework::passwords_options::PasswordOptions {
        let mut options = security_framework::passwords_options::PasswordOptions::new_generic_password(Self::SERVICE, id);
        options.set_access_synchronized(Some(false));
        options.set_label("Zag Loader Apple TV pairing");
        options
    }
}

#[cfg(target_os = "macos")]
impl SecretVault for KeychainVault {
    fn name(&self) -> &'static str {
        "macos-keychain"
    }

    fn put(&self, id: &str, secret: &[u8]) -> Result<(), Failure> {
        security_framework::passwords::set_generic_password_options(secret, Self::options(id))
            .map_err(|e| Failure::new("vault_error", format!("Keychain write failed ({})", e.code())))
    }

    fn get(&self, id: &str) -> Result<Option<Vec<u8>>, Failure> {
        match security_framework::passwords::generic_password(Self::options(id)) {
            Ok(secret) => Ok(Some(secret)),
            // errSecItemNotFound
            Err(e) if e.code() == -25300 => Ok(None),
            Err(e) => Err(Failure::new("vault_error", format!("Keychain read failed ({})", e.code()))),
        }
    }

    fn delete(&self, id: &str) -> Result<(), Failure> {
        match security_framework::passwords::delete_generic_password_options(Self::options(id)) {
            Ok(()) => Ok(()),
            Err(e) if e.code() == -25300 => Ok(()),
            Err(e) => Err(Failure::new("vault_error", format!("Keychain delete failed ({})", e.code()))),
        }
    }
}
const MAX_RECORD_BYTES: u64 = 16 * 1024;

/// This host's identity towards one device.
pub struct HostIdentity {
    pub identifier: String,
    pub signing_key: SigningKey,
    pub alt_irk: [u8; 16],
}

impl HostIdentity {
    pub fn generate() -> Self {
        let mut uuid = [0u8; 16];
        OsRng.fill_bytes(&mut uuid);
        uuid[6] = (uuid[6] & 0x0f) | 0x40;
        uuid[8] = (uuid[8] & 0x3f) | 0x80;
        let hex: String = uuid.iter().map(|b| format!("{b:02X}")).collect();
        let identifier = format!("{}-{}-{}-{}-{}", &hex[0..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..32]);
        let mut alt_irk = [0u8; 16];
        OsRng.fill_bytes(&mut alt_irk);
        Self { identifier, signing_key: SigningKey::generate(&mut OsRng), alt_irk }
    }
}

/// The device as learned during an authenticated pair-setup.
#[derive(Clone, PartialEq, Eq)]
pub struct PeerIdentity {
    /// Pairing identifier the device signs with.
    pub identifier: String,
    /// Device long-term Ed25519 public key.
    pub public_key: VerifyingKey,
    /// Device identity-resolving key; validates Bonjour `authTag`s.
    pub alt_irk: [u8; 16],
    pub udid: String,
    pub model: String,
    pub name: String,
}

pub struct PairingRecord {
    pub host: HostIdentity,
    pub peer: PeerIdentity,
    pub created: u64,
}

// Never print key material, even by accident.
impl std::fmt::Debug for HostIdentity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("HostIdentity(<redacted>)")
    }
}

impl std::fmt::Debug for PeerIdentity {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PeerIdentity").field("model", &self.model).field("name", &self.name).finish_non_exhaustive()
    }
}

impl std::fmt::Debug for PairingRecord {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PairingRecord").field("id", &self.id()).field("peer", &self.peer).finish_non_exhaustive()
    }
}

impl PairingRecord {
    /// Stable, filename-safe id derived from the device pairing identifier.
    pub fn id(&self) -> String {
        record_id(&self.peer.identifier)
    }

    /// What may be shown: no keys, no IRKs.
    pub fn summary(&self) -> Value {
        json!({
            "id": self.id(),
            "name": crate::diagnostics::field(&self.peer.name),
            "model": crate::diagnostics::field(&self.peer.model),
            "created": self.created,
        })
    }

    /// The record file. With a vault name, secrets are left out of it.
    fn to_json(&self, vault: Option<&str>) -> Vec<u8> {
        let mut value = json!({
            "format": FORMAT,
            "created": self.created,
            "host": {
                "identifier": self.host.identifier,
                "public_key": B64.encode(self.host.signing_key.verifying_key().to_bytes()),
                "private_key": B64.encode(self.host.signing_key.to_bytes()),
                "alt_irk": B64.encode(self.host.alt_irk),
            },
            "device": {
                "identifier": self.peer.identifier,
                "public_key": B64.encode(self.peer.public_key.to_bytes()),
                "alt_irk": B64.encode(self.peer.alt_irk),
                "udid": self.peer.udid,
                "model": self.peer.model,
                "name": self.peer.name,
            },
        });
        if let Some(vault) = vault {
            value["format"] = json!(FORMAT_VAULT);
            value["secrets"] = json!({"vault": vault});
            for (section, key) in [("host", "private_key"), ("host", "alt_irk"), ("device", "alt_irk")] {
                value[section].as_object_mut().expect("object").remove(key);
            }
        }
        serde_json::to_vec_pretty(&value).expect("record serialises")
    }

    /// The vault entry: secrets bound to the record id and host public key.
    fn secret_blob(&self) -> Vec<u8> {
        serde_json::to_vec(&json!({
            "id": self.id(),
            "host_public_key": B64.encode(self.host.signing_key.verifying_key().to_bytes()),
            "private_key": B64.encode(self.host.signing_key.to_bytes()),
            "host_alt_irk": B64.encode(self.host.alt_irk),
            "device_alt_irk": B64.encode(self.peer.alt_irk),
        }))
        .expect("secrets serialise")
    }

    fn from_json(bytes: &[u8], vault: Option<&dyn SecretVault>, id: &str) -> Result<Self, Failure> {
        // Errors name the field, never its value.
        let bad = |what: &str| Failure::new("storage_corrupt", format!("pairing record has an invalid {what}"));
        let mut value: Value = serde_json::from_slice(bytes).map_err(|_| bad("encoding"))?;
        if value["format"] == FORMAT_VAULT {
            let wanted = value["secrets"]["vault"].as_str().unwrap_or_default().to_owned();
            let vault = vault
                .filter(|v| v.name() == wanted)
                .ok_or_else(|| Failure::new("vault_unavailable", "this pairing's secrets are in a vault that is not available here"))?;
            let blob = vault.get(id)?.ok_or_else(|| Failure::new("vault_missing", "this pairing's secrets are missing from the vault"))?;
            if blob.len() > MAX_SECRET_BYTES {
                return Err(bad("vault entry"));
            }
            let secrets: Value = serde_json::from_slice(&blob).map_err(|_| bad("vault entry"))?;
            if secrets["id"] != id || secrets["host_public_key"] != value["host"]["public_key"] {
                return Err(Failure::new("storage_corrupt", "vault entry belongs to a different pairing"));
            }
            value["host"]["private_key"] = secrets["private_key"].clone();
            value["host"]["alt_irk"] = secrets["host_alt_irk"].clone();
            value["device"]["alt_irk"] = secrets["device_alt_irk"].clone();
        } else if value["format"] != FORMAT {
            return Err(bad("format"));
        }
        let text = |path: &[&str]| -> Result<String, Failure> {
            let mut node = &value;
            for key in path {
                node = &node[*key];
            }
            node.as_str().map(str::to_owned).ok_or_else(|| bad(path.join(".").as_str()))
        };
        let bytes_n = |path: &[&str]| -> Result<Vec<u8>, Failure> {
            B64.decode(text(path)?).map_err(|_| bad(path.join(".").as_str()))
        };
        let fixed = |path: &[&str]| -> Result<[u8; 32], Failure> {
            bytes_n(path)?.try_into().map_err(|_| bad(path.join(".").as_str()))
        };
        let irk = |path: &[&str]| -> Result<[u8; 16], Failure> {
            bytes_n(path)?.try_into().map_err(|_| bad(path.join(".").as_str()))
        };
        let peer_identifier = text(&["device", "identifier"])?;
        let host_identifier = text(&["host", "identifier"])?;
        if peer_identifier.is_empty() || host_identifier.is_empty() {
            return Err(bad("identifier"));
        }
        let signing_key = SigningKey::from_bytes(&fixed(&["host", "private_key"])?);
        // Records written before the public key was stored do not carry it.
        if !value["host"]["public_key"].is_null() && fixed(&["host", "public_key"])? != signing_key.verifying_key().to_bytes() {
            return Err(bad("host.public_key"));
        }
        Ok(Self {
            host: HostIdentity {
                identifier: host_identifier,
                signing_key,
                alt_irk: irk(&["host", "alt_irk"])?,
            },
            peer: PeerIdentity {
                identifier: peer_identifier,
                public_key: VerifyingKey::from_bytes(&fixed(&["device", "public_key"])?)
                    .map_err(|_| bad("device.public_key"))?,
                alt_irk: irk(&["device", "alt_irk"])?,
                udid: text(&["device", "udid"])?,
                model: text(&["device", "model"])?,
                name: text(&["device", "name"])?,
            },
            created: value["created"].as_u64().ok_or_else(|| bad("created"))?,
        })
    }
}

pub fn record_id(peer_identifier: &str) -> String {
    let digest = Sha256::digest(peer_identifier.as_bytes());
    digest[..8].iter().map(|b| format!("{b:02x}")).collect()
}

pub struct Store {
    dir: PathBuf,
    vault: Option<Box<dyn SecretVault>>,
}

impl std::fmt::Debug for Store {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Store").field("dir", &self.dir).field("vault", &self.vault.as_ref().map(|v| v.name())).finish()
    }
}

impl Store {
    pub fn default_dir() -> Result<PathBuf, Failure> {
        #[cfg(windows)]
        {
            let local = std::env::var_os("LOCALAPPDATA")
                .ok_or_else(|| Failure::new("storage_error", "LOCALAPPDATA is not set"))?;
            let local = PathBuf::from(local);
            if !local.is_absolute() {
                return Err(Failure::new("storage_error", "LOCALAPPDATA must be absolute"));
            }
            let app = local.join("Zag Loader");
            pairing_files::create_private_dir(&app).map_err(io("opening the application directory"))?;
            Ok(app.join("tvos-pairings"))
        }
        #[cfg(unix)]
        {
            let home = std::env::var_os("HOME").ok_or_else(|| Failure::new("storage_error", "HOME is not set"))?;
            Ok(PathBuf::from(home).join("Library/Application Support/app.zagstore.desktop-installer/tvos-pairings"))
        }
    }

    /// Opens (creating if needed) a private store directory.
    pub fn open(dir: impl Into<PathBuf>) -> Result<Self, Failure> {
        let dir = dir.into();
        #[cfg(windows)]
        pairing_files::create_private_dir(&dir).map_err(io("creating the store"))?;
        #[cfg(unix)]
        if fs::symlink_metadata(&dir).is_err() {
            if let Some(parent) = dir.parent() {
                DirBuilder::new().recursive(true).mode(0o700).create(parent).map_err(io("creating the store parent"))?;
            }
            match DirBuilder::new().mode(0o700).create(&dir) {
                Ok(()) => {}
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(io("creating the store")(e)),
            }
        }
        let meta = fs::symlink_metadata(&dir).map_err(io("inspecting the store"))?;
        check_private(&meta, true)?;
        Ok(Self { dir, vault: None })
    }

    /// Makes vault-held records readable and enables migration into the vault.
    pub fn with_vault(mut self, vault: Box<dyn SecretVault>) -> Self {
        self.vault = Some(vault);
        self
    }

    fn write_atomic(&self, target: &Path, bytes: &[u8], tag: &str, replace: bool) -> Result<(), Failure> {
        let mut nonce = [0u8; 8];
        OsRng.fill_bytes(&mut nonce);
        let temp = self.dir.join(format!(".{tag}.{}.tmp", nonce.iter().map(|b| format!("{b:02x}")).collect::<String>()));
        #[cfg(windows)]
        let result = (|| {
            let binding = windows_binding(target)?;
            pairing_files::write_private(&temp, &binding, bytes).map_err(io("protecting the pairing record"))?;
            match pairing_files::commit(&temp, target, replace) {
                Ok(()) => Ok(()),
                Err(error) if !replace && error.kind() == std::io::ErrorKind::AlreadyExists =>
                    Err(Failure::new("already_paired", "a pairing record for this Apple TV already exists")),
                Err(error) => Err(io("committing the pairing record")(error)),
            }
        })();
        #[cfg(unix)]
        let result = (|| {
            let _ = replace; // Preserve the existing Unix locking & replacement behavior.
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW)
                .open(&temp)
                .map_err(io("creating the pairing record"))?;
            file.write_all(bytes).map_err(io("writing the pairing record"))?;
            file.sync_all().map_err(io("syncing the pairing record"))?;
            fs::rename(&temp, target).map_err(io("committing the pairing record"))?;
            File::open(&self.dir).and_then(|d| d.sync_all()).map_err(io("syncing the store"))
        })();
        if result.is_err() {
            let _ = fs::remove_file(&temp);
        }
        result
    }

    /// Moves a record's secrets into the vault: vault write, read-back check,
    /// then an atomic rewrite of the file without secrets. On any failure the
    /// file record is left as it was.
    pub fn migrate_to_vault(&self, id: &str) -> Result<(), Failure> {
        let vault = self.vault.as_deref().ok_or_else(|| Failure::new("vault_unavailable", "no secret vault is configured"))?;
        let record = self.load(id)?;
        let blob = record.secret_blob();
        vault.put(id, &blob)?;
        if vault.get(id)?.as_deref() != Some(blob.as_slice()) {
            return Err(Failure::new("vault_error", "the vault did not return what was written"));
        }
        self.write_atomic(&self.path(id)?, &record.to_json(Some(vault.name())), id, true)?;
        // Prove the migrated record loads before reporting success.
        self.load(id).map(|_| ())
    }

    fn path(&self, id: &str) -> Result<PathBuf, Failure> {
        if id.len() != 16 || !id.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()) {
            return Err(Failure::new("invalid_argument", "pairing record ids are 16 lowercase hex digits"));
        }
        Ok(self.dir.join(format!("{id}.json")))
    }

    pub fn exists(&self, id: &str) -> Result<bool, Failure> {
        Ok(fs::symlink_metadata(self.path(id)?).is_ok())
    }

    /// Saves a record atomically. An existing record is only replaced when asked.
    pub fn save(&self, record: &PairingRecord, replace: bool) -> Result<(), Failure> {
        let target = self.path(&record.id())?;
        if !replace && fs::symlink_metadata(&target).is_ok() {
            return Err(Failure::new("already_paired", "a pairing record for this Apple TV already exists; pass --replace to pair again"));
        }
        self.write_atomic(&target, &record.to_json(None), &record.id(), replace)?;
        // A replaced record's old endpoint hint and vault entry would otherwise linger.
        if replace {
            self.forget_endpoints(&record.id());
            if let Some(vault) = &self.vault {
                let _ = vault.delete(&record.id());
            }
        }
        Ok(())
    }

    /// Explicitly forget one validated local Apple TV pairing, never the whole store.
    pub fn forget(&self, id: &str) -> Result<(), Failure> {
        let path = self.path(id)?;
        self.load(id)?;
        let meta = fs::symlink_metadata(&path).map_err(io("inspecting the pairing to forget"))?;
        check_private(&meta, false)?;
        // Vault access is explicit; normal GUI records are inline. A vault-backed
        // record cannot be forgotten without its configured vault.
        if let Some(vault) = &self.vault { vault.delete(id)?; }
        fs::remove_file(&path).map_err(io("forgetting the pairing"))?;
        self.forget_endpoints(id);
        #[cfg(unix)]
        File::open(&self.dir).and_then(|d| d.sync_all()).map_err(io("syncing the store"))?;
        Ok(())
    }

    pub fn load(&self, id: &str) -> Result<PairingRecord, Failure> {
        let path = self.path(id)?;
        let bytes = match read_record(&path, MAX_RECORD_BYTES) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound =>
                return Err(Failure::new("not_paired", "no pairing record for this Apple TV; pair it explicitly first")),
            Err(error) if error.kind() == std::io::ErrorKind::PermissionDenied =>
                return Err(Failure::new("storage_insecure", "pairing record is not private")),
            Err(error) if error.kind() == std::io::ErrorKind::InvalidData =>
                return Err(Failure::new("storage_corrupt", "pairing record is corrupted or does not match its file name")),
            Err(error) => return Err(io("reading the pairing record")(error)),
        };
        let record = PairingRecord::from_json(&bytes, self.vault.as_deref(), id)?;
        if record.id() != id {
            return Err(Failure::new("storage_corrupt", "pairing record does not match its file name"));
        }
        Ok(record)
    }

    fn endpoint_path(&self, id: &str) -> Result<PathBuf, Failure> {
        Ok(self.path(id)?.with_extension("endpoint"))
    }

    /// The cached tunnel endpoints for a record, if fresh. Anything stale,
    /// unreadable or not private is discarded rather than trusted.
    pub fn cached_endpoints(&self, id: &str, now: u64) -> Option<Vec<std::net::SocketAddr>> {
        let path = self.endpoint_path(id).ok()?;
        let read = (|| {
            let bytes = read_record(&path, MAX_ENDPOINT_BYTES).ok()?;
            let value: Value = serde_json::from_slice(&bytes).ok()?;
            let saved = value["saved"].as_u64()?;
            if value["format"] != ENDPOINT_FORMAT || value["id"] != id || saved > now + 60 || now.saturating_sub(saved) > ENDPOINT_TTL_SECONDS {
                return None;
            }
            let addresses: Vec<std::net::SocketAddr> =
                value["addresses"].as_array()?.iter().take(6).filter_map(|a| a.as_str()?.parse().ok()).collect();
            (!addresses.is_empty()).then_some(addresses)
        })();
        if read.is_none() {
            self.forget_endpoints(id);
        }
        read
    }

    /// Caches endpoints that just passed pair-verify and the RSD identity check.
    pub fn save_endpoints(&self, id: &str, addresses: &[std::net::SocketAddr], now: u64) -> Result<(), Failure> {
        let value = json!({
            "format": ENDPOINT_FORMAT,
            "id": id,
            "saved": now,
            "addresses": addresses.iter().take(6).map(|a| a.to_string()).collect::<Vec<_>>(),
        });
        self.write_atomic(&self.endpoint_path(id)?, &serde_json::to_vec(&value).expect("JSON"), id, true)
    }

    pub fn forget_endpoints(&self, id: &str) {
        if let Ok(path) = self.endpoint_path(id) {
            let _ = fs::remove_file(path);
        }
    }

    /// Lists records, skipping temporary files. Unreadable records are reported, not hidden.
    pub fn list(&self) -> Result<Vec<Result<PairingRecord, (String, Failure)>>, Failure> {
        let mut out = Vec::new();
        let mut names: Vec<String> = fs::read_dir(&self.dir)
            .map_err(io("listing the store"))?
            .filter_map(|e| e.ok()?.file_name().into_string().ok())
            .filter(|n| !n.starts_with('.'))
            .filter_map(|n| n.strip_suffix(".json").map(str::to_owned))
            .collect();
        names.sort();
        for id in names {
            out.push(self.load(&id).map_err(|f| (id.clone(), f)));
        }
        Ok(out)
    }
}

#[cfg(windows)]
fn windows_binding(path: &Path) -> Result<String, Failure> {
    let name = path.file_name().and_then(|name| name.to_str())
        .ok_or_else(|| Failure::new("storage_error", "invalid pairing record path"))?;
    Ok(format!("app.zagstore.loader/tvos/v1/{name}"))
}

#[cfg(windows)]
fn read_record(path: &Path, limit: u64) -> std::io::Result<Vec<u8>> {
    let binding = windows_binding(path).map_err(|_| std::io::ErrorKind::InvalidInput)?;
    pairing_files::read_private(path, &binding, limit).map_err(|error| match error.kind() {
        std::io::ErrorKind::NotFound | std::io::ErrorKind::PermissionDenied => error,
        _ => std::io::Error::new(std::io::ErrorKind::InvalidData, "could not open protected pairing record"),
    })
}

#[cfg(unix)]
fn read_record(path: &Path, limit: u64) -> std::io::Result<Vec<u8>> {
    let file = OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW).open(path)?;
    let meta = file.metadata()?;
    check_private(&meta, false).map_err(|_| std::io::ErrorKind::PermissionDenied)?;
    if meta.len() > limit {
        return Err(std::io::ErrorKind::InvalidData.into());
    }
    let mut bytes = Vec::new();
    file.take(limit + 1).read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        return Err(std::io::ErrorKind::InvalidData.into());
    }
    Ok(bytes)
}

fn check_private(meta: &fs::Metadata, directory: bool) -> Result<(), Failure> {
    let insecure = |why: &str| Failure::new("storage_insecure", format!("refusing pairing storage: {why}"));
    let kind_ok = if directory { meta.file_type().is_dir() } else { meta.file_type().is_file() };
    if !kind_ok {
        return Err(insecure(if directory { "store is not a plain directory" } else { "record is not a regular file" }));
    }
    #[cfg(windows)]
    if meta.file_attributes() & pairing_files::REPARSE_POINT != 0 {
        return Err(insecure("Windows reparse point"));
    }
    #[cfg(unix)]
    if meta.uid() != unsafe { libc::geteuid() } {
        return Err(insecure("owned by another user"));
    }
    #[cfg(unix)]
    if meta.mode() & 0o077 != 0 {
        return Err(insecure("accessible to other users"));
    }
    Ok(())
}

fn io(what: &'static str) -> impl Fn(std::io::Error) -> Failure {
    move |error| Failure::new("storage_error", format!("{what}: {}", error.kind()))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    #[cfg(unix)]
    use std::os::unix::fs::PermissionsExt;

    pub fn temp_dir(tag: &str) -> PathBuf {
        let mut n = [0u8; 6];
        OsRng.fill_bytes(&mut n);
        let dir = std::env::temp_dir().join(format!("zag-tvos-{tag}-{}", n.iter().map(|b| format!("{b:02x}")).collect::<String>()));
        #[cfg(unix)]
        DirBuilder::new().mode(0o700).create(&dir).unwrap();
        #[cfg(windows)]
        pairing_files::create_private_dir(&dir).unwrap();
        dir
    }

    pub fn sample_record(identifier: &str) -> PairingRecord {
        PairingRecord {
            host: HostIdentity::generate(),
            peer: PeerIdentity {
                identifier: identifier.into(),
                public_key: SigningKey::generate(&mut OsRng).verifying_key(),
                alt_irk: [7; 16],
                udid: "00008110-000000000000001E".into(),
                model: "AppleTV11,1".into(),
                name: "Living Room".into(),
            },
            created: 1,
        }
    }

    #[test]
    fn forget_is_exact_and_clears_only_its_endpoint_cache() {
        let dir = temp_dir("forget");
        let store = Store::open(&dir).unwrap();
        let a = sample_record("device-a");
        let b = sample_record("device-b");
        store.save(&a, false).unwrap();
        store.save(&b, false).unwrap();
        let addr = "127.0.0.1:12345".parse().unwrap();
        store.save_endpoints(&a.id(), &[addr], 100).unwrap();
        store.save_endpoints(&b.id(), &[addr], 100).unwrap();
        assert!(store.forget("../device-a").is_err());
        assert!(store.forget("0000000000000000").is_err());
        store.forget(&a.id()).unwrap();
        assert!(!store.exists(&a.id()).unwrap());
        assert!(store.cached_endpoints(&a.id(), 101).is_none());
        assert!(store.exists(&b.id()).unwrap());
        assert!(store.cached_endpoints(&b.id(), 101).is_some());
        assert!(store.forget(&a.id()).is_err());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn records_round_trip_with_private_permissions() {
        let dir = temp_dir("store").join("pairings");
        let store = Store::open(&dir).unwrap();
        #[cfg(unix)]
        assert_eq!(fs::metadata(&dir).unwrap().mode() & 0o777, 0o700);
        let record = sample_record("device-a");
        store.save(&record, false).unwrap();
        let path = dir.join(format!("{}.json", record.id()));
        #[cfg(unix)]
        assert_eq!(fs::metadata(&path).unwrap().mode() & 0o777, 0o600);
        let loaded = store.load(&record.id()).unwrap();
        assert_eq!(loaded.peer, record.peer);
        assert_eq!(loaded.host.signing_key.to_bytes(), record.host.signing_key.to_bytes());
        // No temporary files are left behind.
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        // Debug output never contains key material.
        let debug = format!("{loaded:?}");
        assert!(!debug.contains(&B64.encode(record.host.signing_key.to_bytes())));
        assert!(!format!("{}", loaded.summary()).contains("private"));
    }

    #[derive(Default)]
    pub struct MemoryVault {
        pub items: std::sync::Mutex<std::collections::HashMap<String, Vec<u8>>>,
        pub fail_put: bool,
    }

    impl SecretVault for std::sync::Arc<MemoryVault> {
        fn name(&self) -> &'static str {
            "memory"
        }
        fn put(&self, id: &str, secret: &[u8]) -> Result<(), Failure> {
            if self.fail_put {
                return Err(Failure::new("vault_error", "refused"));
            }
            self.items.lock().unwrap().insert(id.into(), secret.to_vec());
            Ok(())
        }
        fn get(&self, id: &str) -> Result<Option<Vec<u8>>, Failure> {
            Ok(self.items.lock().unwrap().get(id).cloned())
        }
        fn delete(&self, id: &str) -> Result<(), Failure> {
            self.items.lock().unwrap().remove(id);
            Ok(())
        }
    }

    #[test]
    fn migration_moves_secrets_into_the_vault() {
        let dir = temp_dir("vault");
        let vault = std::sync::Arc::new(MemoryVault::default());
        let store = Store::open(&dir).unwrap().with_vault(Box::new(vault.clone()));
        let record = sample_record("device-v");
        store.save(&record, false).unwrap();
        store.migrate_to_vault(&record.id()).unwrap();

        let file = String::from_utf8(read_record(&dir.join(format!("{}.json", record.id())), MAX_RECORD_BYTES).unwrap()).unwrap();
        assert!(file.contains("zag-tvos-pairing/2"));
        assert!(!file.contains("private_key") && !file.contains("alt_irk"));
        assert!(!file.contains(&B64.encode(record.host.signing_key.to_bytes())));
        let loaded = store.load(&record.id()).unwrap();
        assert_eq!(loaded.host.signing_key.to_bytes(), record.host.signing_key.to_bytes());
        assert_eq!(loaded.peer, record.peer);

        // Without the vault the record is unreadable, not silently degraded.
        assert_eq!(Store::open(&dir).unwrap().load(&record.id()).unwrap_err().code, "vault_unavailable");
        // A vault entry from another pairing is refused.
        let other = sample_record("device-w");
        vault.items.lock().unwrap().insert(record.id(), other.secret_blob());
        assert_eq!(store.load(&record.id()).unwrap_err().code, "storage_corrupt");
        vault.items.lock().unwrap().clear();
        assert_eq!(store.load(&record.id()).unwrap_err().code, "vault_missing");
    }

    #[test]
    fn failed_migration_leaves_the_file_record_intact() {
        let dir = temp_dir("vault-fail");
        let vault = std::sync::Arc::new(MemoryVault { fail_put: true, ..Default::default() });
        let store = Store::open(&dir).unwrap().with_vault(Box::new(vault));
        let record = sample_record("device-f");
        store.save(&record, false).unwrap();
        let before = fs::read(dir.join(format!("{}.json", record.id()))).unwrap();
        assert_eq!(store.migrate_to_vault(&record.id()).unwrap_err().code, "vault_error");
        assert_eq!(fs::read(dir.join(format!("{}.json", record.id()))).unwrap(), before);
        assert!(store.load(&record.id()).is_ok());
    }

    #[cfg(unix)]
    #[test]
    fn records_without_a_stored_host_public_key_still_load() {
        let dir = temp_dir("legacy");
        let store = Store::open(&dir).unwrap();
        let record = sample_record("device-l");
        let mut value: Value = serde_json::from_slice(&record.to_json(None)).unwrap();
        value["host"].as_object_mut().unwrap().remove("public_key");
        let path = dir.join(format!("{}.json", record.id()));
        fs::write(&path, serde_json::to_vec(&value).unwrap()).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
        assert_eq!(store.load(&record.id()).unwrap().host.identifier, record.host.identifier);
        // A stored public key that does not match the private key is corruption.
        value["host"]["public_key"] = json!(B64.encode([9u8; 32]));
        fs::write(&path, serde_json::to_vec(&value).unwrap()).unwrap();
        assert_eq!(store.load(&record.id()).unwrap_err().code, "storage_corrupt");
    }

    #[test]
    fn endpoint_cache_expires_and_is_private() {
        let dir = temp_dir("endpoints");
        let store = Store::open(&dir).unwrap();
        let id = sample_record("device-e").id();
        let addresses: Vec<std::net::SocketAddr> = vec!["192.168.1.20:49152".parse().unwrap(), "[fe80::1%6]:49152".parse().unwrap()];
        store.save_endpoints(&id, &addresses, 1_000).unwrap();
        assert_eq!(store.cached_endpoints(&id, 1_000 + 60).unwrap(), addresses);
        // Endpoint files never show up as pairing records.
        assert!(store.list().unwrap().is_empty());
        // Expired: discarded and removed.
        assert!(store.cached_endpoints(&id, 1_000 + ENDPOINT_TTL_SECONDS + 1).is_none());
        assert!(!dir.join(format!("{id}.endpoint")).exists());
        // From the future, or with loose permissions: discarded.
        store.save_endpoints(&id, &addresses, 10_000).unwrap();
        assert!(store.cached_endpoints(&id, 1_000).is_none());
        store.save_endpoints(&id, &addresses, 1_000).unwrap();
        #[cfg(unix)]
        fs::set_permissions(dir.join(format!("{id}.endpoint")), fs::Permissions::from_mode(0o644)).unwrap();
        #[cfg(windows)]
        fs::write(dir.join(format!("{id}.endpoint")), b"tampered").unwrap();
        assert!(store.cached_endpoints(&id, 1_000).is_none());
    }

    #[test]
    fn existing_records_are_only_replaced_explicitly() {
        let store = Store::open(temp_dir("replace")).unwrap();
        let first = sample_record("device-b");
        store.save(&first, false).unwrap();
        let second = sample_record("device-b");
        assert_eq!(store.save(&second, false).unwrap_err().code, "already_paired");
        let kept = store.load(&first.id()).unwrap();
        assert_eq!(kept.host.identifier, first.host.identifier);
        store.save(&second, true).unwrap();
        assert_eq!(store.load(&first.id()).unwrap().host.identifier, second.host.identifier);
    }

    #[cfg(windows)]
    #[test]
    fn windows_credential_files_are_protected_and_bound_to_device() {
        let dir = temp_dir("dpapi");
        let store = Store::open(&dir).unwrap();
        let record = sample_record("first");
        let id = record.id();
        store.save(&record, false).unwrap();
        let path = store.path(&id).unwrap();
        let protected = fs::read(&path).unwrap();
        assert!(!String::from_utf8_lossy(&protected).contains("zag-tvos-pairing"));
        let renamed = sample_record("other").id();
        fs::copy(&path, store.path(&renamed).unwrap()).unwrap();
        assert_eq!(store.load(&renamed).unwrap_err().code, "storage_corrupt");
        fs::write(&path, &protected[..protected.len() / 2]).unwrap();
        assert_eq!(store.load(&id).unwrap_err().code, "storage_corrupt");
        fs::write(&path, record.to_json(None)).unwrap();
        assert_eq!(store.load(&id).unwrap_err().code, "storage_corrupt");
        fs::remove_dir_all(dir).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn insecure_or_tampered_storage_is_refused() {
        let dir = temp_dir("perm");
        let store = Store::open(&dir).unwrap();
        let record = sample_record("device-c");
        store.save(&record, false).unwrap();
        let path = dir.join(format!("{}.json", record.id()));

        fs::set_permissions(&path, fs::Permissions::from_mode(0o644)).unwrap();
        assert_eq!(store.load(&record.id()).unwrap_err().code, "storage_insecure");
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();

        fs::set_permissions(&dir, fs::Permissions::from_mode(0o755)).unwrap();
        assert_eq!(Store::open(&dir).unwrap_err().code, "storage_insecure");
        fs::set_permissions(&dir, fs::Permissions::from_mode(0o700)).unwrap();

        // A symlinked record is not followed.
        let other = sample_record("device-d");
        std::os::unix::fs::symlink(&path, dir.join(format!("{}.json", other.id()))).unwrap();
        assert!(store.load(&other.id()).is_err());

        // Renaming a record to another device's id is detected.
        let renamed = sample_record("device-e");
        fs::copy(&path, dir.join(format!("{}.json", renamed.id()))).unwrap();
        fs::set_permissions(dir.join(format!("{}.json", renamed.id())), fs::Permissions::from_mode(0o600)).unwrap();
        assert_eq!(store.load(&renamed.id()).unwrap_err().code, "storage_corrupt");

        fs::write(&path, b"{\"format\":\"zag-tvos-pairing/1\",\"host\":{\"private_key\":\"secret\"}}").unwrap();
        let failure = store.load(&record.id()).unwrap_err();
        assert_eq!(failure.code, "storage_corrupt");
        assert!(!failure.message.contains("secret"));

        assert_eq!(store.load("0000000000000000").unwrap_err().code, "not_paired");
        assert_eq!(store.load("../../etc/passwd").unwrap_err().code, "invalid_argument");
    }
}
