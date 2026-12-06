//! Native Apple TV transport for Zag Loader.
//!
//! Discovery uses the system Bonjour service (`dns_sd`), pairing is an explicit,
//! host-initiated PIN pair-setup over `_remotepairing-manual-pairing._tcp`, and
//! every later connection is an authenticated pair-verify over
//! `_remotepairing._tcp` followed by a userspace TLS-PSK tunnel and RSD.
//!
//! Installation exists only in development builds (`native-install-dev`) and
//! never removes or replaces apps. The module has no
//! macOS-only logic outside `discovery::dnssd`, which is also available on iOS.
//!
//! Secrets policy: PINs, private keys, session keys and pairing-record contents
//! never reach `Failure` messages or diagnostics. This crate never installs a
//! `tracing` subscriber, so the dependency's `debug!` output (which includes
//! decrypted pairing TLVs and, in its pairing-file parser, a whole pairing file
//! with the private key) is never emitted; that pairing-file type is not used.

pub mod diagnostics;
pub mod discovery;
#[cfg(feature = "native-install-dev")]
pub mod install;
pub mod ipa;
mod opack;
pub mod pairing;
pub mod session;
pub mod store;
mod tlv;
pub mod wire;

use std::fmt;

/// A failure with a stable machine-readable code and a short, secret-free message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure {
    pub code: &'static str,
    pub message: String,
}

impl Failure {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        let mut message = message.into();
        diagnostics::truncate(&mut message, diagnostics::MAX_MESSAGE);
        Self { code, message }
    }

    pub fn malformed(message: impl Into<String>) -> Self {
        Self::new("malformed_response", message)
    }

    pub fn timeout(stage: &str) -> Self {
        Self::new("timeout", format!("{stage} timed out"))
    }

    /// Wraps a dependency error. Only its display text is kept, never the
    /// payload it may have been built from.
    pub fn transport(stage: &str, error: impl fmt::Display) -> Self {
        Self::new("transport_error", format!("{stage} failed: {error}"))
    }
}

impl fmt::Display for Failure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for Failure {}

/// Runs `future` with a deadline, mapping expiry to a `timeout` failure for `stage`.
pub async fn within<T>(
    seconds: u64,
    stage: &str,
    future: impl std::future::Future<Output = Result<T, Failure>>,
) -> Result<T, Failure> {
    tokio::time::timeout(std::time::Duration::from_secs(seconds), future)
        .await
        .map_err(|_| Failure::timeout(stage))?
}

/// Apple TV identifiers are `AppleTV<major>,<minor>`. The device class must
/// agree with the product, so an iPhone claiming `AppleTV` is still rejected.
pub fn is_apple_tv(device_class: Option<&str>, product_type: Option<&str>) -> bool {
    let product_ok = product_type.is_some_and(|p| {
        p.strip_prefix("AppleTV")
            .and_then(|rest| rest.split_once(','))
            .is_some_and(|(major, minor)| {
                !major.is_empty()
                    && !minor.is_empty()
                    && major.bytes().all(|b| b.is_ascii_digit())
                    && minor.bytes().all(|b| b.is_ascii_digit())
            })
    });
    product_ok && device_class.is_none_or(|class| class == "AppleTV")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_apple_tv_classes_are_eligible() {
        assert!(is_apple_tv(Some("AppleTV"), Some("AppleTV11,1")));
        assert!(is_apple_tv(None, Some("AppleTV14,1")));
        assert!(!is_apple_tv(Some("iPhone"), Some("AppleTV11,1")));
        assert!(!is_apple_tv(Some("AppleTV"), Some("iPhone16,2")));
        assert!(!is_apple_tv(Some("AppleTV"), Some("AudioAccessory5,1")));
        assert!(!is_apple_tv(Some("AppleTV"), Some("AppleTV")));
        assert!(!is_apple_tv(Some("AppleTV"), Some("AppleTV11,")));
        assert!(!is_apple_tv(Some("AppleTV"), None));
    }

    /// The dependency logs pairing material at debug level; keep this crate
    /// from ever enabling that output or using the logging parser.
    #[test]
    fn crate_never_enables_dependency_logging() {
        let sources = [
            include_str!("lib.rs"),
            include_str!("main.rs"),
            include_str!("pairing.rs"),
            include_str!("session.rs"),
            include_str!("store.rs"),
            include_str!("discovery.rs"),
            include_str!("diagnostics.rs"),
            include_str!("wire.rs"),
            include_str!("ipa.rs"),
            include_str!("install.rs"),
        ];
        let forbidden = [
            concat!("tracing", "_subscriber"),
            concat!("set_global", "_default"),
            concat!("RpPairingFile", "::"),
            concat!("env", "_logger"),
        ];
        for source in sources {
            for needle in forbidden {
                assert!(!source.contains(needle), "{needle} must not be used");
            }
        }
        assert!(!include_str!("../Cargo.toml").contains("tracing"));
    }
}
