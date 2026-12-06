//! Host-initiated RemotePairing for Apple TV.
//!
//! Framing comes from IDeviceKit's `RpPairingSocket` (host role). The pairing
//! state machines are implemented here because the dependency's client does not
//! authenticate the device: its pair-verify ignores the device's signed proof,
//! and its pair-setup discards the device's long-term key. Here:
//!
//! * pair-setup (`_remotepairing-manual-pairing._tcp`) checks the SRP server
//!   proof, then verifies the device's M6 Ed25519 signature and keeps the
//!   device's identifier, long-term key and IRK;
//! * pair-verify (`_remotepairing._tcp`) decrypts M2 and verifies the device's
//!   signature with that stored key before sending our own proof.
//!
//! Message order follows both reference clients (IDeviceKit's
//! `RemotePairingClient::connect` and pymobiledevice3's `connect`): handshake
//! with `attemptPairVerify`, a pair-verify attempt, then — only if that fails
//! and the host reports `pairVerifyFailed` — pair-setup. tvOS closes the
//! connection when pair-setup arrives without that attempt.
//!
//! Failures never fall back to pair-setup.

use std::future::Future;

use chacha20poly1305::{aead::{Aead, Payload}, ChaCha20Poly1305, KeyInit, Nonce};
use ed25519_dalek::{Signature, Signer, VerifyingKey};
use hkdf::Hkdf;
use idevice::remote_pairing::{RpPairingSocket, RpPairingSocketProvider};
use idevice::ReadWrite;
use idevice_srp::{client::SrpClient, groups::G_3072};
use plist::{Dictionary, Value};
use rand_core::{OsRng, RngCore};
use sha2::Sha512;
use x25519_dalek::{EphemeralSecret, PublicKey as XPublicKey};

use crate::store::{HostIdentity, PairingRecord, PeerIdentity};
use crate::wire::{self, SharedLog, Wire};
use crate::tlv::Refusal;
use crate::{opack, tlv, within, Failure};

const WIRE_PROTOCOL_VERSION: u64 = 19;
/// Seconds allowed for one request/response exchange.
pub const STEP_SECONDS: u64 = 15;
/// Seconds allowed for typing the PIN shown on the Apple TV.
pub const PIN_SECONDS: u64 = 180;

pub(crate) fn hkdf(salt: &[u8], ikm: &[u8], info: &[u8]) -> [u8; 32] {
    let mut out = [0u8; 32];
    Hkdf::<Sha512>::new(Some(salt), ikm).expand(info, &mut out).expect("32-byte HKDF output");
    out
}

pub(crate) fn main_ciphers(key: &[u8]) -> (ChaCha20Poly1305, ChaCha20Poly1305) {
    let expand = |info: &[u8]| {
        let mut out = [0u8; 32];
        Hkdf::<Sha512>::new(None, key).expand(info, &mut out).expect("32-byte HKDF output");
        ChaCha20Poly1305::new((&out).into())
    };
    (expand(b"ClientEncrypt-main"), expand(b"ServerEncrypt-main"))
}

pub(crate) fn nonce(label: &[u8; 8]) -> [u8; 12] {
    let mut n = [0u8; 12];
    n[4..].copy_from_slice(label);
    n
}

pub(crate) fn seal(key: &[u8; 32], label: &[u8; 8], plaintext: &[u8]) -> Vec<u8> {
    ChaCha20Poly1305::new(key.into())
        .encrypt(Nonce::from_slice(&nonce(label)), Payload { msg: plaintext, aad: b"" })
        .expect("ChaCha20-Poly1305 encryption")
}

pub(crate) fn open(key: &[u8; 32], label: &[u8; 8], ciphertext: &[u8]) -> Result<Vec<u8>, Failure> {
    ChaCha20Poly1305::new(key.into())
        .decrypt(Nonce::from_slice(&nonce(label)), Payload { msg: ciphertext, aad: b"" })
        .map_err(|_| Failure::new("peer_identity_mismatch", "could not decrypt the Apple TV's pairing proof"))
}

pub(crate) fn dict(pairs: Vec<(&str, Value)>) -> Value {
    Value::Dictionary(pairs.into_iter().map(|(k, v)| (k.to_owned(), v)).collect())
}

pub(crate) fn get<'a>(value: &'a Value, path: &[&str]) -> Option<&'a Value> {
    path.iter().try_fold(value, |node, key| node.as_dictionary()?.get(key))
}

/// Six ASCII digits, nothing else.
pub fn valid_pin(pin: &str) -> bool {
    pin.len() == 6 && pin.bytes().all(|b| b.is_ascii_digit())
}

struct Session {
    key: zeroizing::Bytes,
    client: ChaCha20Poly1305,
    server: ChaCha20Poly1305,
}

/// Wipes the session key on drop.
mod zeroizing {
    pub struct Bytes(pub Vec<u8>);
    impl Drop for Bytes {
        fn drop(&mut self) {
            for b in self.0.iter_mut() {
                // Volatile so the wipe is not optimised away.
                unsafe { std::ptr::write_volatile(b, 0) };
            }
        }
    }
}

pub struct Channel<S: ReadWrite> {
    socket: RpPairingSocket<Wire<S>>,
    wire: SharedLog,
    sequence: usize,
    encrypted_sequence: u64,
    session: Option<Session>,
}

impl<S: ReadWrite> Channel<S> {
    pub fn new(stream: S) -> Self {
        let wire = wire::new_log();
        let socket = RpPairingSocket::new(Wire::new(stream, wire.clone()));
        Self { socket, wire, sequence: 0, encrypted_sequence: 0, session: None }
    }

    /// Envelope-only record of the frames exchanged so far.
    pub fn wire(&self) -> serde_json::Value {
        self.wire.lock().map(|l| l.snapshot()).unwrap_or_default()
    }

    async fn send(&mut self, value: Value) -> Result<(), Failure> {
        let seq = self.sequence;
        within(STEP_SECONDS, "sending a RemotePairing message", async {
            self.socket.send_plain(value, seq).await.map_err(|e| wire::classify("RemotePairing send", &e, &self.wire))
        })
        .await?;
        self.sequence += 1;
        Ok(())
    }

    async fn receive(&mut self, stage: &str) -> Result<Value, Failure> {
        within(STEP_SECONDS, stage, async {
            self.socket.recv_plain().await.map_err(|e| wire::classify(stage, &e, &self.wire))
        })
        .await
    }

    async fn send_pairing_data(&mut self, kind: &str, data: &[u8], new_session: bool, host_name: Option<&str>) -> Result<(), Failure> {
        let mut inner = vec![
            ("data", RpPairingSocket::<S>::serialize_bytes(data)),
            ("kind", Value::String(kind.into())),
            ("startNewSession", Value::Boolean(new_session)),
        ];
        if let Some(name) = host_name {
            inner.push(("sendingHost", Value::String(name.into())));
        }
        let message = dict(vec![("event", dict(vec![("_0", dict(vec![("pairingData", dict(vec![("_0", dict(inner))]))]))]))]);
        self.send(message).await
    }

    /// The next pairing TLV from the device, or the device's rejection.
    async fn receive_pairing_tlv(&mut self, stage: &str) -> Result<Vec<(u8, Vec<u8>)>, Failure> {
        let message = self.receive(stage).await?;
        if let Some(rejection) = get(&message, &["event", "_0", "pairingRejectedWithError"]) {
            let reason = get(rejection, &["wrappedError", "userInfo", "NSLocalizedDescription"])
                .and_then(Value::as_string)
                .map(crate::diagnostics::field)
                .unwrap_or_default();
            return Err(Failure::new("device_rejected", format!("the Apple TV rejected pairing: {reason}")));
        }
        if get(&message, &["event", "_0", "awaitingUserConsent"]).is_some() {
            // The iPhone/iPad Trust-dialog flow pairs with the fixed PIN 000000.
            // tvOS answers setup M1 with pairing data directly and shows a PIN, so
            // consent from a device advertised as an Apple TV is refused rather
            // than paired without a PIN.
            return Err(Failure::new("unsupported_device", "the device asked for on-screen consent instead of showing a PIN"));
        }
        let data = get(&message, &["event", "_0", "pairingData", "_0", "data"])
            .cloned()
            .and_then(RpPairingSocket::<S>::deserialize_bytes)
            .ok_or_else(|| Failure::malformed(format!("{stage}: no pairing data in the response")))?;
        tlv::decode(&data)
    }

    /// The RemotePairing handshake both services expect first.
    pub async fn handshake(&mut self) -> Result<(), Failure> {
        let options = dict(vec![("attemptPairVerify", Value::Boolean(true))]);
        let request = dict(vec![(
            "request",
            dict(vec![(
                "_0",
                dict(vec![(
                    "handshake",
                    dict(vec![(
                        "_0",
                        dict(vec![
                            ("hostOptions", options),
                            ("wireProtocolVersion", Value::Integer(WIRE_PROTOCOL_VERSION.into())),
                        ]),
                    )]),
                )]),
            )]),
        )]);
        self.send(request).await?;
        let response = self.receive("RemotePairing handshake").await?;
        get(&response, &["response", "_1", "handshake", "_0"])
            .and_then(Value::as_dictionary)
            .map(|_| ())
            .ok_or_else(|| Failure::malformed("RemotePairing handshake response is missing"))
    }

    /// Explicit PIN pair-setup. `pin` is asked for only once the Apple TV has
    /// started pairing (and is showing the PIN). Returns the authenticated device.
    pub async fn pair_setup<F, Fut>(&mut self, host: &HostIdentity, host_name: &str, pin: F) -> Result<PeerIdentity, Failure>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = Result<String, Failure>>,
    {
        self.decline_pair_verify(host).await?;
        self.setup_after_verify(host, host_name, pin).await
    }

    /// Attempts pair-verify with the new host identity, which the device has
    /// never seen, so it must fail; then reports `pairVerifyFailed`. This is
    /// what makes the device accept pair-setup on the same connection. A
    /// device that accepts the unknown identity is refused outright.
    async fn decline_pair_verify(&mut self, host: &HostIdentity) -> Result<(), Failure> {
        const KIND: &str = "verifyManualPairing";
        let secret = EphemeralSecret::random_from_rng(OsRng);
        let host_x = XPublicKey::from(&secret);
        let m1 = tlv::encode(&[(tlv::STATE, &[1]), (tlv::PUBLIC_KEY, host_x.as_bytes())]);
        self.send_pairing_data(KIND, &m1, true, None).await?;
        let m2 = self.receive_pairing_tlv("pair-verify attempt M2").await?;
        // Only the authentication refusal is the expected answer; backoff,
        // busy and unknown errors stop pairing.
        let declined_early = match tlv::refusal(&m2) {
            Some(Refusal::Authentication) => true,
            Some(Refusal::Other(failure)) => return Err(failure),
            None => false,
        };
        if !declined_early {
            tlv::expect_state(&m2, 2)?;
            let device_x: [u8; 32] = tlv::require(&m2, tlv::PUBLIC_KEY, "the device key exchange")?
                .try_into()
                .map_err(|_| Failure::malformed("device key exchange has the wrong size"))?;
            let shared = zeroizing::Bytes(secret.diffie_hellman(&XPublicKey::from(device_x)).as_bytes().to_vec());
            let verify_key = hkdf(b"Pair-Verify-Encrypt-Salt", &shared.0, b"Pair-Verify-Encrypt-Info");
            let mut signed = host_x.as_bytes().to_vec();
            signed.extend_from_slice(host.identifier.as_bytes());
            signed.extend_from_slice(&device_x);
            let signature = host.signing_key.sign(&signed).to_bytes();
            let proof = tlv::encode(&[(tlv::IDENTIFIER, host.identifier.as_bytes()), (tlv::SIGNATURE, &signature)]);
            let m3 = tlv::encode(&[(tlv::STATE, &[3]), (tlv::ENCRYPTED_DATA, &seal(&verify_key, b"PV-Msg03", &proof))]);
            self.send_pairing_data(KIND, &m3, false, None).await?;
            let m4 = self.receive_pairing_tlv("pair-verify attempt M4").await?;
            match tlv::refusal(&m4) {
                Some(Refusal::Authentication) => {}
                Some(Refusal::Other(failure)) => return Err(failure),
                None => {
                    return Err(Failure::new("unexpected_verify_success", "the Apple TV accepted an identity it was never paired with; refusing to pair"))
                }
            }
        }
        self.send_verify_failed().await
    }

    async fn setup_after_verify<F, Fut>(&mut self, host: &HostIdentity, host_name: &str, pin: F) -> Result<PeerIdentity, Failure>
    where
        F: FnOnce() -> Fut,
        Fut: Future<Output = Result<String, Failure>>,
    {
        const KIND: &str = "setupManualPairing";
        let m1 = tlv::encode(&[(tlv::METHOD, &[0]), (tlv::STATE, &[1])]);
        self.send_pairing_data(KIND, &m1, true, Some(host_name)).await?;
        let m2 = self.receive_pairing_tlv("pair-setup M2").await?;
        tlv::expect_state(&m2, 2)?;
        let salt = tlv::require(&m2, tlv::SALT, "the SRP salt")?.to_vec();
        let b_pub = tlv::require(&m2, tlv::PUBLIC_KEY, "the SRP public key")?.to_vec();
        if salt.len() != 16 || b_pub.is_empty() || b_pub.len() > 384 {
            return Err(Failure::malformed("SRP parameters have unexpected sizes"));
        }

        let pin = within(PIN_SECONDS, "PIN entry", pin()).await?;
        if !valid_pin(&pin) {
            return Err(Failure::new("invalid_pin", "the PIN must be the six digits shown on the Apple TV"));
        }

        let client = SrpClient::<Sha512>::new(&G_3072);
        let (a, a_pub) = loop {
            let mut a = [0u8; 32];
            OsRng.fill_bytes(&mut a);
            let a_pub = client.compute_public_ephemeral(&a);
            if a_pub.len() == 384 {
                break (a, a_pub);
            }
        };
        let verifier = client
            .process_reply(&a, b"Pair-Setup", pin.as_bytes(), &salt, &b_pub, false)
            .map_err(|_| Failure::malformed("the Apple TV sent invalid SRP parameters"))?;
        drop(pin);
        let m3 = tlv::encode(&[(tlv::STATE, &[3]), (tlv::PUBLIC_KEY, &a_pub), (tlv::PROOF, verifier.proof())]);
        self.send_pairing_data(KIND, &m3, false, Some(host_name)).await?;
        let m4 = self.receive_pairing_tlv("pair-setup M4").await?;
        if tlv::refusal(&m4) == Some(Refusal::Authentication) {
            return Err(Failure::new("pin_rejected", "the Apple TV did not accept the PIN"));
        }
        tlv::expect_state(&m4, 4)?;
        verifier
            .verify_server(tlv::require(&m4, tlv::PROOF, "the SRP server proof")?)
            .map_err(|_| Failure::new("peer_identity_mismatch", "the Apple TV could not prove it knows the PIN"))?;
        let shared = zeroizing::Bytes(verifier.key().to_vec());
        let setup_key = hkdf(b"Pair-Setup-Encrypt-Salt", &shared.0, b"Pair-Setup-Encrypt-Info");

        // M5: our identity, signed with the long-term key the device will remember.
        let host_ltpk = host.signing_key.verifying_key().to_bytes();
        let mut signed = hkdf(b"Pair-Setup-Controller-Sign-Salt", &shared.0, b"Pair-Setup-Controller-Sign-Info").to_vec();
        signed.extend_from_slice(host.identifier.as_bytes());
        signed.extend_from_slice(&host_ltpk);
        let signature = host.signing_key.sign(&signed).to_bytes();
        let mut info = Dictionary::new();
        info.insert("accountID".into(), Value::String(host.identifier.clone()));
        info.insert("altIRK".into(), Value::Data(host.alt_irk.to_vec()));
        info.insert("btAddr".into(), Value::String("11:22:33:44:55:66".into()));
        info.insert("mac".into(), Value::Data(vec![0x11, 0x22, 0x33, 0x44, 0x55, 0x66]));
        info.insert("model".into(), Value::String("computer-model".into()));
        info.insert("name".into(), Value::String(host_name.into()));
        info.insert("remotepairing_serial_number".into(), Value::String("AAAAAAAAAAAA".into()));
        let identity = tlv::encode(&[
            (tlv::IDENTIFIER, host.identifier.as_bytes()),
            (tlv::PUBLIC_KEY, &host_ltpk),
            (tlv::SIGNATURE, &signature),
            (tlv::INFO, &opack::encode(&info)),
        ]);
        let m5 = tlv::encode(&[(tlv::ENCRYPTED_DATA, &seal(&setup_key, b"PS-Msg05", &identity)), (tlv::STATE, &[5])]);
        self.send_pairing_data(KIND, &m5, false, Some(host_name)).await?;

        // M6: the device's identity, which must carry a valid signature.
        let m6 = self.receive_pairing_tlv("pair-setup M6").await?;
        tlv::expect_state(&m6, 6)?;
        let sealed = tlv::require(&m6, tlv::ENCRYPTED_DATA, "the device identity")?;
        let plain = tlv::decode(&open(&setup_key, b"PS-Msg06", sealed)?)?;
        let identifier = std::str::from_utf8(tlv::require(&plain, tlv::IDENTIFIER, "the device identifier")?)
            .map_err(|_| Failure::malformed("device identifier is not UTF-8"))?
            .to_owned();
        let ltpk: [u8; 32] = tlv::require(&plain, tlv::PUBLIC_KEY, "the device public key")?
            .try_into()
            .map_err(|_| Failure::malformed("device public key has the wrong size"))?;
        let device_signature = Signature::from_slice(tlv::require(&plain, tlv::SIGNATURE, "the device signature")?)
            .map_err(|_| Failure::malformed("device signature has the wrong size"))?;
        let public_key = VerifyingKey::from_bytes(&ltpk).map_err(|_| Failure::malformed("device public key is invalid"))?;
        let mut signed = hkdf(b"Pair-Setup-Accessory-Sign-Salt", &shared.0, b"Pair-Setup-Accessory-Sign-Info").to_vec();
        signed.extend_from_slice(identifier.as_bytes());
        signed.extend_from_slice(&ltpk);
        public_key
            .verify_strict(&signed, &device_signature)
            .map_err(|_| Failure::new("peer_identity_mismatch", "the Apple TV's pairing signature is invalid"))?;

        let info = opack::decode_dictionary(tlv::require(&plain, tlv::INFO, "the device information")?)?;
        let text = |key: &str| info.get(key).and_then(Value::as_string).map(str::to_owned);
        let alt_irk: [u8; 16] = info
            .get("altIRK")
            .and_then(Value::as_data)
            .and_then(|d| d.try_into().ok())
            .ok_or_else(|| Failure::malformed("device identity has no valid altIRK"))?;
        let model = text("model").unwrap_or_default();
        if !crate::is_apple_tv(None, Some(&model)) {
            return Err(Failure::new("unsupported_device", format!("paired device is not an Apple TV ({})", crate::diagnostics::field(&model))));
        }
        Ok(PeerIdentity {
            identifier,
            public_key,
            alt_irk,
            udid: text("remotepairing_udid").unwrap_or_default(),
            model,
            name: text("name").unwrap_or_default(),
        })
    }

    /// Authenticated reconnection with a saved record. Both sides prove their
    /// long-term identity; any failure is final (no pair-setup fallback).
    pub async fn pair_verify(&mut self, record: &PairingRecord) -> Result<(), Failure> {
        const KIND: &str = "verifyManualPairing";
        let secret = EphemeralSecret::random_from_rng(OsRng);
        let host_x = XPublicKey::from(&secret);
        let m1 = tlv::encode(&[(tlv::STATE, &[1]), (tlv::PUBLIC_KEY, host_x.as_bytes())]);
        self.send_pairing_data(KIND, &m1, true, None).await?;

        let m2 = self.receive_pairing_tlv("pair-verify M2").await?;
        if let Some(refusal) = tlv::refusal(&m2) {
            let _ = self.send_verify_failed().await;
            return Err(match refusal {
                Refusal::Authentication => Failure::new("not_paired_on_device", "the Apple TV does not recognise this pairing; pair again explicitly"),
                Refusal::Other(failure) => failure,
            });
        }
        tlv::expect_state(&m2, 2)?;
        let device_x: [u8; 32] = tlv::require(&m2, tlv::PUBLIC_KEY, "the device key exchange")?
            .try_into()
            .map_err(|_| Failure::malformed("device key exchange has the wrong size"))?;
        let shared = zeroizing::Bytes(secret.diffie_hellman(&XPublicKey::from(device_x)).as_bytes().to_vec());
        let verify_key = hkdf(b"Pair-Verify-Encrypt-Salt", &shared.0, b"Pair-Verify-Encrypt-Info");

        if let Err(failure) = self.check_device_proof(&m2, &verify_key, &device_x, host_x.as_bytes(), record) {
            let _ = self.send_verify_failed().await;
            return Err(failure);
        }

        let mut signed = host_x.as_bytes().to_vec();
        signed.extend_from_slice(record.host.identifier.as_bytes());
        signed.extend_from_slice(&device_x);
        let signature = record.host.signing_key.sign(&signed).to_bytes();
        let proof = tlv::encode(&[(tlv::IDENTIFIER, record.host.identifier.as_bytes()), (tlv::SIGNATURE, &signature)]);
        let m3 = tlv::encode(&[(tlv::STATE, &[3]), (tlv::ENCRYPTED_DATA, &seal(&verify_key, b"PV-Msg03", &proof))]);
        self.send_pairing_data(KIND, &m3, false, None).await?;

        let m4 = self.receive_pairing_tlv("pair-verify M4").await?;
        if let Some(refusal) = tlv::refusal(&m4) {
            let _ = self.send_verify_failed().await;
            return Err(match refusal {
                Refusal::Authentication => Failure::new("not_paired_on_device", "the Apple TV no longer accepts this pairing; pair again explicitly"),
                Refusal::Other(failure) => failure,
            });
        }
        tlv::expect_state(&m4, 4)?;
        let (client, server) = main_ciphers(&shared.0);
        self.session = Some(Session { key: shared, client, server });
        Ok(())
    }

    fn check_device_proof(
        &self,
        m2: &[(u8, Vec<u8>)],
        key: &[u8; 32],
        device_x: &[u8; 32],
        host_x: &[u8; 32],
        record: &PairingRecord,
    ) -> Result<(), Failure> {
        let mismatch = |why: &str| Failure::new("peer_identity_mismatch", why.to_owned());
        let sealed = tlv::find(m2, tlv::ENCRYPTED_DATA).ok_or_else(|| mismatch("the Apple TV sent no identity proof"))?;
        let plain = tlv::decode(&open(key, b"PV-Msg02", sealed)?)?;
        let identifier = tlv::find(&plain, tlv::IDENTIFIER).ok_or_else(|| mismatch("the Apple TV's proof has no identifier"))?;
        if identifier != record.peer.identifier.as_bytes() {
            return Err(mismatch("a different device answered for this Apple TV"));
        }
        let signature = tlv::find(&plain, tlv::SIGNATURE)
            .and_then(|s| Signature::from_slice(s).ok())
            .ok_or_else(|| mismatch("the Apple TV's proof has no valid signature"))?;
        let mut signed = device_x.to_vec();
        signed.extend_from_slice(identifier);
        signed.extend_from_slice(host_x);
        record
            .peer
            .public_key
            .verify_strict(&signed, &signature)
            .map_err(|_| mismatch("the Apple TV's identity signature does not match the saved pairing"))
    }

    async fn send_verify_failed(&mut self) -> Result<(), Failure> {
        let event = dict(vec![("event", dict(vec![("_0", dict(vec![("pairVerifyFailed", Value::Dictionary(Dictionary::new()))]))]))]);
        self.send(event).await
    }

    /// Session key used as the TLS-PSK for the tunnel. Only after pair-verify.
    pub fn session_key(&self) -> Option<&[u8]> {
        self.session.as_ref().map(|s| s.key.0.as_slice())
    }

    /// Asks the device to open a tunnel listener; returns its TCP port.
    pub async fn create_listener(&mut self) -> Result<u16, Failure> {
        use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
        let session = self.session.as_ref().ok_or_else(|| Failure::new("not_verified", "pair-verify has not completed"))?;
        let request = serde_json::json!({
            "request": {"_0": {"createListener": {"key": B64.encode(&session.key.0), "transportProtocolType": "tcp"}}}
        });
        let mut n = [0u8; 12];
        n[..8].copy_from_slice(&self.encrypted_sequence.to_le_bytes());
        let ciphertext = session
            .client
            .encrypt(Nonce::from_slice(&n), Payload { msg: &serde_json::to_vec(&request).expect("JSON"), aad: b"" })
            .expect("ChaCha20-Poly1305 encryption");
        let seq = self.sequence;
        within(STEP_SECONDS, "createListener", async {
            self.socket.send_encrypted(ciphertext, seq).await.map_err(|e| wire::classify("createListener", &e, &self.wire))
        })
        .await?;
        self.sequence += 1;

        let response = self.receive("createListener").await?;
        let sealed = get(&response, &["message", "streamEncrypted", "_0"])
            .cloned()
            .and_then(RpPairingSocket::<S>::deserialize_bytes)
            .ok_or_else(|| Failure::malformed("createListener response is not encrypted"))?;
        let session = self.session.as_ref().expect("checked above");
        let plain = session
            .server
            .decrypt(Nonce::from_slice(&n), Payload { msg: &sealed, aad: b"" })
            .map_err(|_| Failure::malformed("createListener response failed authentication"))?;
        self.encrypted_sequence += 1;
        let value: serde_json::Value =
            serde_json::from_slice(&plain).map_err(|_| Failure::malformed("createListener response is not JSON"))?;
        value
            .pointer("/response/_1/createListener/port")
            .and_then(serde_json::Value::as_u64)
            .and_then(|p| u16::try_from(p).ok())
            .filter(|p| *p != 0)
            .ok_or_else(|| Failure::malformed("createListener response has no valid port"))
    }
}

#[cfg(test)]
pub(crate) mod mock;

#[cfg(test)]
mod tests {
    use super::mock::{Behaviour, MockDevice};
    use super::*;

    async fn pair(device: &mut MockDevice, pin: &'static str) -> Result<PairingRecord, Failure> {
        let (host_end, device_end) = tokio::io::duplex(64 * 1024);
        let server = device.serve(device_end);
        let host = HostIdentity::generate();
        let client = async {
            let mut channel = Channel::new(host_end);
            channel.handshake().await?;
            let peer = channel.pair_setup(&host, "Zag Loader Test", || async { Ok(pin.to_string()) }).await?;
            Ok::<_, Failure>(PairingRecord { host, peer, created: 0 })
        };
        let (result, _) = tokio::join!(client, server);
        result
    }

    async fn verify(device: &mut MockDevice, record: &PairingRecord) -> Result<u16, Failure> {
        let (host_end, device_end) = tokio::io::duplex(64 * 1024);
        let server = device.serve(device_end);
        let client = async {
            let mut channel = Channel::new(host_end);
            channel.handshake().await?;
            channel.pair_verify(record).await?;
            channel.create_listener().await
        };
        let (result, _) = tokio::join!(client, server);
        result
    }

    #[tokio::test]
    async fn pin_pairing_then_authenticated_reconnect() {
        let mut device = MockDevice::new("123456");
        let record = pair(&mut device, "123456").await.unwrap();
        assert_eq!(record.peer.model, "AppleTV11,1");
        assert_eq!(record.peer.public_key, device.public_key());
        assert!(device.knows_host(&record.host));
        assert_eq!(verify(&mut device, &record).await.unwrap(), 49_999);
    }

    #[tokio::test]
    async fn wrong_pin_is_reported_and_nothing_is_learned() {
        let mut device = MockDevice::new("123456");
        assert_eq!(pair(&mut device, "654321").await.unwrap_err().code, "pin_rejected");
        assert_eq!(pair(&mut device, "12345").await.unwrap_err().code, "invalid_pin");
    }

    #[tokio::test]
    async fn non_apple_tv_identity_is_refused() {
        let mut device = MockDevice::new("123456");
        device.model = "iPhone16,2".into();
        assert_eq!(pair(&mut device, "123456").await.unwrap_err().code, "unsupported_device");
        let mut device = MockDevice::new("123456");
        device.behaviour = Behaviour::ConsentPrompt;
        assert_eq!(pair(&mut device, "123456").await.unwrap_err().code, "unsupported_device");
    }

    #[tokio::test]
    async fn forged_setup_signature_is_refused() {
        let mut device = MockDevice::new("123456");
        device.behaviour = Behaviour::BadSetupSignature;
        assert_eq!(pair(&mut device, "123456").await.unwrap_err().code, "peer_identity_mismatch");
    }

    #[tokio::test]
    async fn reconnect_failures_never_fall_back_to_pairing() {
        let mut device = MockDevice::new("123456");
        let record = pair(&mut device, "123456").await.unwrap();
        let cases = [
            (Behaviour::Impostor, "peer_identity_mismatch"),
            (Behaviour::WrongIdentifier, "peer_identity_mismatch"),
            (Behaviour::NoVerifyProof, "peer_identity_mismatch"),
            (Behaviour::RejectVerify, "not_paired_on_device"),
            (Behaviour::MalformedVerify, "malformed_response"),
            (Behaviour::BadListener, "malformed_response"),
            // Last: the device forgets this host for good.
            (Behaviour::ForgetHost, "not_paired_on_device"),
        ];
        for (behaviour, code) in cases {
            device.behaviour = behaviour;
            device.setup_requests = 0;
            let failure = verify(&mut device, &record).await.unwrap_err();
            assert_eq!(failure.code, code, "{behaviour:?}");
            assert_eq!(device.setup_requests, 0, "{behaviour:?} must not trigger pair-setup");
        }
    }

    #[tokio::test(start_paused = true)]
    async fn silent_devices_time_out() {
        let mut device = MockDevice::new("123456");
        let record = pair(&mut device, "123456").await.unwrap();
        device.behaviour = Behaviour::Silent;
        assert_eq!(verify(&mut device, &record).await.unwrap_err().code, "timeout");
    }

    #[tokio::test]
    async fn malformed_handshake_is_rejected() {
        let mut device = MockDevice::new("123456");
        device.behaviour = Behaviour::BadHandshake;
        assert_eq!(pair(&mut device, "123456").await.unwrap_err().code, "malformed_response");
        device.behaviour = Behaviour::GarbageFrame;
        assert_eq!(pair(&mut device, "123456").await.unwrap_err().code, "malformed_frame");
    }

    /// The field failure: pair-setup straight after the handshake. tvOS (and the
    /// simulator) drop the connection before any PIN is shown.
    #[tokio::test]
    async fn setup_without_a_declined_pair_verify_is_refused_by_the_device() {
        let mut device = MockDevice::new("123456");
        let (host_end, device_end) = tokio::io::duplex(64 * 1024);
        let server = device.serve(device_end);
        let asked = std::sync::atomic::AtomicBool::new(false);
        let client = async {
            let mut channel = Channel::new(host_end);
            channel.handshake().await?;
            let host = HostIdentity::generate();
            channel
                .setup_after_verify(&host, "Zag Loader Test", || async {
                    asked.store(true, std::sync::atomic::Ordering::SeqCst);
                    Ok("123456".to_string())
                })
                .await
        };
        let (result, _) = tokio::join!(client, server);
        assert_eq!(result.unwrap_err().code, "peer_closed");
        assert!(!asked.load(std::sync::atomic::Ordering::SeqCst), "no PIN prompt");
        assert_eq!(device.violation.as_deref(), Some("pair-setup before a declined pair-verify"));
    }

    fn sent(wire: &serde_json::Value) -> Vec<String> {
        wire["frames"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|f| f["dir"] == "send")
            .map(|f| {
                let kind = f["kind"].as_str().map(|k| format!(":{k}")).unwrap_or_default();
                let state = f["state"].as_u64().map(|s| format!(":M{s}")).unwrap_or_default();
                format!("{}{kind}{state}", f["type"].as_str().unwrap())
            })
            .collect()
    }

    #[tokio::test]
    async fn pairing_follows_the_reference_message_order() {
        for behaviour in [Behaviour::Normal, Behaviour::RejectVerify] {
            let mut device = MockDevice::new("123456");
            device.behaviour = behaviour;
            let (host_end, device_end) = tokio::io::duplex(64 * 1024);
            let server = device.serve(device_end);
            let host = HostIdentity::generate();
            let client = async {
                let mut channel = Channel::new(host_end);
                channel.handshake().await?;
                let peer = channel.pair_setup(&host, "Zag Loader Test", || async { Ok("123456".to_string()) }).await?;
                Ok::<_, Failure>((peer, channel.wire()))
            };
            let (result, _) = tokio::join!(client, server);
            let (peer, wire) = result.unwrap();
            assert_eq!(device.violation, None);
            assert_eq!(peer.public_key, device.public_key());
            let verify_tail: &[&str] = if behaviour == Behaviour::Normal {
                &["plain/event/pairingData:verifyManualPairing:M1", "plain/event/pairingData:verifyManualPairing:M3"]
            } else {
                &["plain/event/pairingData:verifyManualPairing:M1"]
            };
            let mut expected = vec!["plain/request/handshake"];
            expected.extend_from_slice(verify_tail);
            expected.extend([
                "plain/event/pairVerifyFailed",
                "plain/event/pairingData:setupManualPairing:M1",
                "plain/event/pairingData:setupManualPairing:M3",
                "plain/event/pairingData:setupManualPairing:M5",
            ]);
            assert_eq!(sent(&wire), expected, "{behaviour:?}");
            let seqs: Vec<u64> = wire["frames"].as_array().unwrap().iter().filter(|f| f["dir"] == "send").map(|f| f["seq"].as_u64().unwrap()).collect();
            assert_eq!(seqs, (0..expected.len() as u64).collect::<Vec<_>>());
            assert!(wire["frames"].as_array().unwrap().iter().filter(|f| f["dir"] == "send").all(|f| f["origin"] == "host"));

            // Envelope metadata only: no PIN, host identity, keys or host name.
            let text = wire.to_string();
            use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
            for secret in [
                "123456".to_string(),
                host.identifier.clone(),
                "Zag Loader Test".to_string(),
                B64.encode(host.signing_key.to_bytes()),
                B64.encode(host.signing_key.verifying_key().to_bytes()),
            ] {
                assert!(!text.contains(&secret), "wire log leaked a secret");
            }
        }
    }

    #[tokio::test]
    async fn backoff_and_busy_are_not_mistaken_for_an_expected_decline() {
        for (behaviour, code) in [(Behaviour::Backoff, "device_backoff"), (Behaviour::Busy, "device_busy")] {
            let mut device = MockDevice::new("123456");
            device.behaviour = behaviour;
            assert_eq!(pair(&mut device, "123456").await.unwrap_err().code, code);
            assert_eq!(device.setup_requests, 0, "{behaviour:?}");
        }
        // The same refusals on reconnect keep their own codes.
        let mut device = MockDevice::new("123456");
        let record = pair(&mut device, "123456").await.unwrap();
        device.behaviour = Behaviour::Backoff;
        assert_eq!(verify(&mut device, &record).await.unwrap_err().code, "device_backoff");
    }

    #[tokio::test]
    async fn a_device_accepting_an_unknown_identity_is_not_paired() {
        let mut device = MockDevice::new("123456");
        device.behaviour = Behaviour::AcceptAnyVerify;
        assert_eq!(pair(&mut device, "123456").await.unwrap_err().code, "unexpected_verify_success");
        assert_eq!(device.setup_requests, 0);
    }
}
