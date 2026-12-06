//! A simulated Apple TV RemotePairing endpoint for tests: PIN pair-setup,
//! pair-verify and createListener, with switches for misbehaviour.
//!
//! Like tvOS, it closes the connection (the host sees EOF) when pair-setup
//! arrives on a connection that has not first attempted pair-verify and
//! reported `pairVerifyFailed`, or when a host envelope has the wrong
//! sequence number or `originatedBy`.

use chacha20poly1305::{aead::{Aead, Payload}, ChaCha20Poly1305, Nonce};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use idevice::remote_pairing::{RpPairingSocket, RpPairingSocketProvider};
use idevice_srp::{client::SrpClient, groups::G_3072, server::SrpServer};
use plist::{Dictionary, Value};
use rand_core::{OsRng, RngCore};
use sha2::Sha512;
use tokio::io::{AsyncWriteExt, DuplexStream};
use x25519_dalek::{EphemeralSecret, PublicKey as XPublicKey};

use super::{dict, get, hkdf, main_ciphers, open, seal};
use crate::store::HostIdentity;
use crate::wire::{self, Wire};
use crate::{opack, tlv};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Behaviour {
    Normal,
    ConsentPrompt,
    BadSetupSignature,
    Impostor,
    WrongIdentifier,
    NoVerifyProof,
    ForgetHost,
    RejectVerify,
    MalformedVerify,
    BadListener,
    Silent,
    BadHandshake,
    GarbageFrame,
    /// Accepts any pair-verify proof, even from an unknown host.
    AcceptAnyVerify,
    /// Answers pair-verify with kTLVError_Backoff and a retry delay.
    Backoff,
    /// Answers pair-verify with kTLVError_Busy.
    Busy,
}

pub struct MockDevice {
    pin: String,
    pub model: String,
    pub behaviour: Behaviour,
    /// Pair-setup M1 messages seen; reconnect tests require zero.
    pub setup_requests: usize,
    /// Why the simulated device dropped the last connection, if it did.
    pub violation: Option<String>,
    signing: SigningKey,
    identifier: String,
    hosts: Vec<(String, VerifyingKey)>,
}

#[derive(Default)]
struct Connection {
    handshake: bool,
    verify_attempted: bool,
    verify_declined: bool,
    srp: Option<(Vec<u8>, Vec<u8>, Vec<u8>)>, // salt, b, verifier
    setup_key: Option<[u8; 32]>,
    session: Option<Vec<u8>>,
    verify: Option<(Vec<u8>, [u8; 32], [u8; 32])>, // shared, device x, host x
    encrypted: u64,
}

type Socket = RpPairingSocket<Wire<DuplexStream>>;

fn pairing_event(data: &[u8]) -> Value {
    dict(vec![("event", dict(vec![("_0", dict(vec![("pairingData", dict(vec![("_0", dict(vec![("data", Socket::serialize_bytes(data))]))]))]))]))])
}

impl MockDevice {
    pub fn new(pin: &str) -> Self {
        Self {
            pin: pin.into(),
            model: "AppleTV11,1".into(),
            behaviour: Behaviour::Normal,
            setup_requests: 0,
            violation: None,
            signing: SigningKey::generate(&mut OsRng),
            identifier: "6F3D1C2B-0000-4000-8000-00000000A7B1".into(),
            hosts: Vec::new(),
        }
    }

    pub fn public_key(&self) -> VerifyingKey {
        self.signing.verifying_key()
    }

    pub fn knows_host(&self, host: &HostIdentity) -> bool {
        self.hosts.iter().any(|(id, key)| *id == host.identifier && *key == host.signing_key.verifying_key())
    }

    pub async fn serve(&mut self, stream: DuplexStream) {
        let log = wire::new_log();
        let mut socket = Socket::new_device(Wire::new(stream, log.clone()));
        let mut conn = Connection::default();
        let mut seq = 0usize;
        self.violation = None;
        while let Ok(message) = socket.recv_plain().await {
            if let Err(violation) = Self::check_envelopes(&log) {
                self.violation = Some(violation);
                break;
            }
            let reply = match self.handle(&mut socket, &mut conn, &message).await {
                Ok(reply) => reply,
                Err(violation) => {
                    // Dropping the socket is what the host observes as EOF.
                    self.violation = Some(violation);
                    break;
                }
            };
            match reply {
                Some(Reply::Plain(value)) => {
                    if socket.send_plain(value, seq).await.is_err() {
                        break;
                    }
                }
                Some(Reply::Encrypted(bytes)) => {
                    if socket.send_encrypted(bytes, seq).await.is_err() {
                        break;
                    }
                }
                Some(Reply::Close) => break,
                None => continue,
            }
            seq += 1;
        }
    }

    /// Host envelopes must be numbered 0, 1, 2, ... and originate from the host.
    fn check_envelopes(log: &wire::SharedLog) -> Result<(), String> {
        let log = log.lock().unwrap();
        let frames: Vec<&serde_json::Value> = log.entries().iter().filter(|e| e["dir"] == "recv" && e["event"] == "frame").collect();
        for (expected, frame) in frames.iter().enumerate() {
            if frame["seq"].as_u64() != Some(expected as u64) {
                return Err(format!("host sequence {:?}, expected {expected}", frame["seq"]));
            }
            if frame["origin"] != "host" {
                return Err("host envelope not originatedBy host".into());
            }
        }
        Ok(())
    }

    async fn handle(&mut self, socket: &mut Socket, conn: &mut Connection, message: &Value) -> Result<Option<Reply>, String> {
        if self.behaviour == Behaviour::Silent {
            return Ok(None);
        }
        if !conn.handshake && get(message, &["request", "_0", "handshake"]).is_none() {
            return Err("first message was not the handshake".into());
        }
        if get(message, &["event", "_0", "pairVerifyFailed"]).is_some() {
            if !conn.verify_attempted {
                return Err("pairVerifyFailed without a pair-verify attempt".into());
            }
            conn.verify_declined = true;
            return Ok(None);
        }
        Ok(self.dispatch(socket, conn, message).await)
    }

    async fn dispatch(&mut self, socket: &mut Socket, conn: &mut Connection, message: &Value) -> Option<Reply> {
        if get(message, &["request", "_0", "handshake"]).is_some() {
            conn.handshake = true;
            return match self.behaviour {
                Behaviour::BadHandshake => Some(Reply::Plain(dict(vec![("response", dict(vec![]))]))),
                Behaviour::GarbageFrame => {
                    let body = b"{not json";
                    let mut frame = b"RPPairing".to_vec();
                    frame.extend_from_slice(&(body.len() as u16).to_be_bytes());
                    frame.extend_from_slice(body);
                    socket.inner.write_all(&frame).await.ok()?;
                    None
                }
                _ => Some(Reply::Plain(dict(vec![("response", dict(vec![("_1", dict(vec![("handshake", dict(vec![("_0", dict(vec![("wireProtocolVersion", Value::Integer(19.into()))]))]))]))]))]))),
            };
        }
        if let Some(sealed) = get(message, &["message", "streamEncrypted", "_0"]).cloned() {
            return self.listener(conn, Socket::deserialize_bytes(sealed)?);
        }
        let pairing = get(message, &["event", "_0", "pairingData", "_0"])?;
        let kind = get(pairing, &["kind"])?.as_string()?.to_owned();
        let data = Socket::deserialize_bytes(get(pairing, &["data"])?.clone())?;
        let items = tlv::decode(&data).ok()?;
        let state = tlv::find(&items, tlv::STATE)?.first().copied()?;
        let reply = match (kind.as_str(), state) {
            ("setupManualPairing", 1) => {
                self.setup_requests += 1;
                if !conn.verify_declined {
                    // Signalled to `serve` through `violation`; see `handle`.
                    self.violation = Some("pair-setup before a declined pair-verify".into());
                    return Some(Reply::Close);
                }
                if self.behaviour == Behaviour::ConsentPrompt {
                    return Some(Reply::Plain(dict(vec![("event", dict(vec![("_0", dict(vec![("awaitingUserConsent", dict(vec![]))]))]))])));
                }
                self.setup_m2(conn)
            }
            ("setupManualPairing", 3) => self.setup_m4(conn, &items)?,
            ("setupManualPairing", 5) => self.setup_m6(conn, &items)?,
            ("verifyManualPairing", 1) => {
                conn.verify_attempted = true;
                conn.verify_declined = false;
                self.verify_m2(conn, &items)?
            }
            ("verifyManualPairing", 3) => self.verify_m4(conn, &items)?,
            _ => return None,
        };
        Some(Reply::Plain(pairing_event(&reply)))
    }

    fn setup_m2(&self, conn: &mut Connection) -> Vec<u8> {
        let mut salt = vec![0u8; 16];
        OsRng.fill_bytes(&mut salt);
        let verifier = SrpClient::<Sha512>::new(&G_3072).compute_verifier(b"Pair-Setup", self.pin.as_bytes(), &salt);
        let (b, b_pub) = loop {
            let mut b = vec![0u8; 32];
            OsRng.fill_bytes(&mut b);
            let b_pub = SrpServer::<Sha512>::new(&G_3072).compute_public_ephemeral(&b, &verifier);
            if b_pub.len() == 384 {
                break (b, b_pub);
            }
        };
        let m2 = tlv::encode(&[(tlv::STATE, &[2]), (tlv::SALT, &salt), (tlv::PUBLIC_KEY, &b_pub)]);
        conn.srp = Some((salt, b, verifier));
        m2
    }

    fn setup_m4(&self, conn: &mut Connection, items: &[(u8, Vec<u8>)]) -> Option<Vec<u8>> {
        let (salt, b, verifier) = conn.srp.as_ref()?;
        let a_pub = tlv::find(items, tlv::PUBLIC_KEY)?;
        let server = SrpServer::<Sha512>::new(&G_3072).process_reply(b, verifier, a_pub, b"Pair-Setup", salt).ok()?;
        if server.verify_client(tlv::find(items, tlv::PROOF)?).is_err() {
            return Some(tlv::encode(&[(tlv::STATE, &[4]), (tlv::ERROR, &[2])]));
        }
        conn.session = Some(server.key().to_vec());
        conn.setup_key = Some(hkdf(b"Pair-Setup-Encrypt-Salt", server.key(), b"Pair-Setup-Encrypt-Info"));
        Some(tlv::encode(&[(tlv::STATE, &[4]), (tlv::PROOF, server.proof())]))
    }

    fn setup_m6(&mut self, conn: &mut Connection, items: &[(u8, Vec<u8>)]) -> Option<Vec<u8>> {
        let key = conn.setup_key?;
        let session = conn.session.clone()?;
        let host = tlv::decode(&open(&key, b"PS-Msg05", tlv::find(items, tlv::ENCRYPTED_DATA)?).ok()?).ok()?;
        let host_id = tlv::find(&host, tlv::IDENTIFIER)?.to_vec();
        let host_ltpk = VerifyingKey::from_bytes(tlv::find(&host, tlv::PUBLIC_KEY)?.try_into().ok()?).ok()?;
        let mut signed = hkdf(b"Pair-Setup-Controller-Sign-Salt", &session, b"Pair-Setup-Controller-Sign-Info").to_vec();
        signed.extend_from_slice(&host_id);
        signed.extend_from_slice(host_ltpk.as_bytes());
        host_ltpk.verify(&signed, &Signature::from_slice(tlv::find(&host, tlv::SIGNATURE)?).ok()?).ok()?;
        opack::decode_dictionary(tlv::find(&host, tlv::INFO)?).ok()?;
        self.hosts.push((String::from_utf8(host_id).ok()?, host_ltpk));

        let ltpk = self.signing.verifying_key().to_bytes();
        let mut signed = hkdf(b"Pair-Setup-Accessory-Sign-Salt", &session, b"Pair-Setup-Accessory-Sign-Info").to_vec();
        signed.extend_from_slice(self.identifier.as_bytes());
        signed.extend_from_slice(&ltpk);
        if self.behaviour == Behaviour::BadSetupSignature {
            signed.push(0);
        }
        let signature = self.signing.sign(&signed).to_bytes();
        let mut info = Dictionary::new();
        info.insert("accountID".into(), Value::String(self.identifier.clone()));
        info.insert("altIRK".into(), Value::Data(vec![5; 16]));
        info.insert("model".into(), Value::String(self.model.clone()));
        info.insert("name".into(), Value::String("Living Room".into()));
        info.insert("remotepairing_udid".into(), Value::String("00008110-000000000000001E".into()));
        let identity = tlv::encode(&[
            (tlv::IDENTIFIER, self.identifier.as_bytes()),
            (tlv::PUBLIC_KEY, &ltpk),
            (tlv::SIGNATURE, &signature),
            (tlv::INFO, &opack::encode(&info)),
        ]);
        Some(tlv::encode(&[(tlv::STATE, &[6]), (tlv::ENCRYPTED_DATA, &seal(&key, b"PS-Msg06", &identity))]))
    }

    fn verify_m2(&self, conn: &mut Connection, items: &[(u8, Vec<u8>)]) -> Option<Vec<u8>> {
        match self.behaviour {
            Behaviour::RejectVerify => return Some(tlv::encode(&[(tlv::STATE, &[2]), (tlv::ERROR, &[2])])),
            Behaviour::Backoff => return Some(tlv::encode(&[(tlv::STATE, &[2]), (tlv::ERROR, &[3]), (tlv::RETRY_DELAY, &[30])])),
            Behaviour::Busy => return Some(tlv::encode(&[(tlv::STATE, &[2]), (tlv::ERROR, &[7])])),
            Behaviour::MalformedVerify => return Some(tlv::encode(&[(tlv::STATE, &[2]), (tlv::PUBLIC_KEY, &[1, 2, 3])])),
            _ => {}
        }
        let host_x: [u8; 32] = tlv::find(items, tlv::PUBLIC_KEY)?.try_into().ok()?;
        let secret = EphemeralSecret::random_from_rng(OsRng);
        let device_x = XPublicKey::from(&secret).to_bytes();
        let shared = secret.diffie_hellman(&XPublicKey::from(host_x)).as_bytes().to_vec();
        let key = hkdf(b"Pair-Verify-Encrypt-Salt", &shared, b"Pair-Verify-Encrypt-Info");
        let identifier = if self.behaviour == Behaviour::WrongIdentifier { "someone-else" } else { self.identifier.as_str() };
        let signer = if self.behaviour == Behaviour::Impostor { SigningKey::generate(&mut OsRng) } else { self.signing.clone() };
        let mut signed = device_x.to_vec();
        signed.extend_from_slice(identifier.as_bytes());
        signed.extend_from_slice(&host_x);
        let proof = tlv::encode(&[(tlv::IDENTIFIER, identifier.as_bytes()), (tlv::SIGNATURE, &signer.sign(&signed).to_bytes())]);
        conn.verify = Some((shared, device_x, host_x));
        if self.behaviour == Behaviour::NoVerifyProof {
            return Some(tlv::encode(&[(tlv::STATE, &[2]), (tlv::PUBLIC_KEY, &device_x)]));
        }
        Some(tlv::encode(&[(tlv::STATE, &[2]), (tlv::PUBLIC_KEY, &device_x), (tlv::ENCRYPTED_DATA, &seal(&key, b"PV-Msg02", &proof))]))
    }

    fn verify_m4(&mut self, conn: &mut Connection, items: &[(u8, Vec<u8>)]) -> Option<Vec<u8>> {
        let (shared, device_x, host_x) = conn.verify.clone()?;
        let key = hkdf(b"Pair-Verify-Encrypt-Salt", &shared, b"Pair-Verify-Encrypt-Info");
        let proof = tlv::decode(&open(&key, b"PV-Msg03", tlv::find(items, tlv::ENCRYPTED_DATA)?).ok()?).ok()?;
        let host_id = tlv::find(&proof, tlv::IDENTIFIER)?;
        if self.behaviour == Behaviour::ForgetHost {
            self.hosts.clear();
        }
        let known = self.hosts.iter().find(|(id, _)| id.as_bytes() == host_id).map(|(_, key)| *key);
        let mut signed = host_x.to_vec();
        signed.extend_from_slice(host_id);
        signed.extend_from_slice(&device_x);
        let signature = Signature::from_slice(tlv::find(&proof, tlv::SIGNATURE)?).ok()?;
        let accepted = self.behaviour == Behaviour::AcceptAnyVerify || known.is_some_and(|key| key.verify(&signed, &signature).is_ok());
        if !accepted {
            return Some(tlv::encode(&[(tlv::STATE, &[4]), (tlv::ERROR, &[2])]));
        }
        conn.session = Some(shared);
        Some(tlv::encode(&[(tlv::STATE, &[4])]))
    }

    fn listener(&self, conn: &mut Connection, sealed: Vec<u8>) -> Option<Reply> {
        let (client, server): (ChaCha20Poly1305, ChaCha20Poly1305) = main_ciphers(conn.session.as_ref()?);
        let mut n = [0u8; 12];
        n[..8].copy_from_slice(&conn.encrypted.to_le_bytes());
        let request: serde_json::Value =
            serde_json::from_slice(&client.decrypt(Nonce::from_slice(&n), Payload { msg: &sealed, aad: b"" }).ok()?).ok()?;
        let key = request.pointer("/request/_0/createListener/key")?.as_str()?;
        use base64::{engine::general_purpose::STANDARD as B64, Engine as _};
        if B64.decode(key).ok()? != *conn.session.as_ref()? {
            return None;
        }
        let response = if self.behaviour == Behaviour::BadListener {
            serde_json::json!({"response": {"_1": {"createListener": {}}}})
        } else {
            serde_json::json!({"response": {"_1": {"createListener": {"port": 49_999}}}})
        };
        let reply = server.encrypt(Nonce::from_slice(&n), Payload { msg: &serde_json::to_vec(&response).ok()?, aad: b"" }).ok()?;
        conn.encrypted += 1;
        Some(Reply::Encrypted(reply))
    }
}

enum Reply {
    Plain(Value),
    Encrypted(Vec<u8>),
    Close,
}
