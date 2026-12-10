//! Compiles Zag Store's unmodified device core (RPPairingCore/rust-core)
//! into this research crate as `zagcore`, with two asserted substitutions:
//! 1. its self-update branch recognises the running research app's bundle
//!    ID instead of Zag Store's (so the lab can test self-replacement
//!    without touching Zag Store), and
//! 2. its production session helper is visible to the benchmark.
use std::{env, fs, path::PathBuf};

fn replace_exactly(source: String, from: &str, to: &str, count: usize) -> String {
    let found = source.matches(from).count();
    assert_eq!(found, count, "expected {count} occurrence(s) of {from:?}, found {found}");
    source.replace(from, to)
}

fn main() {
    let core = PathBuf::from("../../../RPPairingCore/rust-core/src/lib.rs");
    println!("cargo:rerun-if-changed={}", core.display());
    let source = fs::read_to_string(&core).expect("rust-core source");
    let source = replace_exactly(source, "bundle_id == \"com.cwd43.gu29\"", "bundle_id == super::lab_self_bundle_id()", 2);
    let source = replace_exactly(source, "\nasync fn with_zag_device_session<", "\npub(crate) async fn with_zag_device_session<", 1);
    let out = PathBuf::from(env::var("OUT_DIR").unwrap()).join("zagcore.rs");
    fs::write(out, source).unwrap();
}
