//! Compiles Zag Store's unmodified device core (RPPairingCore/rust-core) into
//! this research crate as `zagcore`, verbatim. The probe reuses its native
//! on-device pairing (zag_rppairing_start_scoped) and authenticated
//! RemotePairing probe (zag_gate2_probe) rather than reimplementing them.
use std::{env, fs, path::PathBuf};

fn main() {
    let core = PathBuf::from("../../../RPPairingCore/rust-core/src/lib.rs");
    println!("cargo:rerun-if-changed={}", core.display());
    let source = fs::read_to_string(&core).expect("rust-core source");
    let out = PathBuf::from(env::var("OUT_DIR").unwrap()).join("zagcore.rs");
    fs::write(out, source).unwrap();
}
