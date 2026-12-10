//! Lockdown pairing in two steps, so the complete candidate record (including its
//! private keys) can be written durably before the device is asked to trust it.
//! `LockdownClient::pair` only returns the record after the device has accepted it,
//! which leaves no record to recover if the helper stops in between.
//!
//! The record has the layout macOS itself writes: a root CA with its own key, and a
//! host certificate (own key) and device certificate both issued by that root. The
//! device accepts idevice's single-key layout, but macOS MobileDevice rejects it
//! (the device certificate does not chain to the root), then Finder or Xcode pair
//! again and replace this Mac's trust. The Pair request follows idevice's
//! `build_pair_request` (Copyright 2026 Jackson Coxson, MIT licence,
//! IDeviceKitten/LICENSE.txt).
use idevice::{IdeviceError, lockdown::LockdownClient, pairing_file::PairingFile};
use rsa::{RsaPrivateKey, RsaPublicKey, pkcs1::DecodeRsaPublicKey, pkcs1v15::SigningKey,
          pkcs8::{EncodePrivateKey, LineEnding, SubjectPublicKeyInfo},
          signature::{SignatureEncoding, Signer}};
use sha1::{Digest, Sha1};
use std::time::Duration;
use x509_cert::{Certificate, TbsCertificate, Version,
                der::{Encode, EncodePem, asn1::{AnyRef, BitString, OctetString, UtcTime}, oid::{AssociatedOid, ObjectIdentifier}},
                ext::{Extension, pkix::{BasicConstraints, KeyUsage, KeyUsages, SubjectKeyIdentifier}},
                name::Name, serial_number::SerialNumber, spki::AlgorithmIdentifierOwned, time::{Time, Validity}};

/// The record before the device answers, and the request that carries it.
pub struct Staged {
    pub record: plist::Dictionary,
    request: plist::Value,
}

/// How a Pair request ended. Only `Accepted` and `Uncertain` may have changed device trust.
pub enum Answer {
    Accepted(plist::Dictionary),
    /// The device answered and did not store the pairing.
    Refused(&'static str),
    /// The connection failed or the Trust prompt was not answered in time.
    Uncertain(&'static str),
}

const SHA1_WITH_RSA: ObjectIdentifier = ObjectIdentifier::new_unwrap("1.2.840.113549.1.1.5");
/// macOS issues pairing certificates for ten years.
const LIFETIME: Duration = Duration::from_secs(3650 * 24 * 60 * 60);

fn extension<T: AssociatedOid + Encode>(value: &T, critical: bool) -> Result<Extension, Box<dyn std::error::Error>> {
    Ok(Extension { extn_id: T::OID, critical, extn_value: OctetString::new(value.to_der()?)? })
}

/// One certificate as macOS makes them: serial 0, empty names, SHA-1 with RSA, signed
/// by the root key. `ca` is the root itself; the host and device leaves may sign and
/// encipher but not issue.
fn certificate(root: &RsaPrivateKey, subject: &RsaPublicKey, ca: bool, now: Duration) -> Result<Certificate, Box<dyn std::error::Error>> {
    let spki = SubjectPublicKeyInfo::from_key(subject.clone())?;
    let key_id = SubjectKeyIdentifier(OctetString::new(Sha1::digest(spki.subject_public_key.raw_bytes()).to_vec())?);
    let mut extensions = vec![extension(&BasicConstraints { ca, path_len_constraint: None }, true)?, extension(&key_id, false)?];
    if !ca {
        extensions.push(extension(&KeyUsage(KeyUsages::DigitalSignature | KeyUsages::KeyEncipherment), true)?);
    }
    let algorithm = AlgorithmIdentifierOwned { oid: SHA1_WITH_RSA, parameters: Some(AnyRef::NULL.into()) };
    let tbs = TbsCertificate {
        version: Version::V3,
        serial_number: SerialNumber::new(&[0])?,
        signature: algorithm.clone(),
        issuer: Name::default(),
        validity: Validity {
            not_before: Time::UtcTime(UtcTime::from_unix_duration(now)?),
            not_after: Time::UtcTime(UtcTime::from_unix_duration(now + LIFETIME)?),
        },
        subject: Name::default(),
        subject_public_key_info: spki,
        issuer_unique_id: None,
        subject_unique_id: None,
        extensions: Some(extensions),
    };
    let signature = SigningKey::<Sha1>::new(root.clone()).sign(&tbs.to_der()?);
    Ok(Certificate { tbs_certificate: tbs, signature_algorithm: algorithm, signature: BitString::from_bytes(&signature.to_bytes())? })
}

/// Root, host and device certificates and the two private keys, all PEM.
struct Credentials { root: Vec<u8>, host: Vec<u8>, device: Vec<u8>, root_key: Vec<u8>, host_key: Vec<u8> }

fn credentials(device_public: &RsaPublicKey) -> Result<Credentials, Box<dyn std::error::Error>> {
    let root_key = RsaPrivateKey::new(&mut rsa::rand_core::OsRng, 2048)?;
    let host_key = RsaPrivateKey::new(&mut rsa::rand_core::OsRng, 2048)?;
    let now = Duration::from_secs(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?.as_secs());
    let pem = |c: Certificate| -> Result<Vec<u8>, Box<dyn std::error::Error>> { Ok(c.to_pem(LineEnding::LF)?.into_bytes()) };
    Ok(Credentials {
        root: pem(certificate(&root_key, &RsaPublicKey::from(&root_key), true, now)?)?,
        host: pem(certificate(&root_key, &RsaPublicKey::from(&host_key), false, now)?)?,
        device: pem(certificate(&root_key, device_public, false, now)?)?,
        root_key: root_key.to_pkcs8_pem(LineEnding::LF)?.as_bytes().to_vec(),
        host_key: host_key.to_pkcs8_pem(LineEnding::LF)?.as_bytes().to_vec(),
    })
}

pub async fn stage(lockdown: &mut LockdownClient, host_id: &str, buid: &str, label: &str, host_name: &str)
    -> Result<Staged, Box<dyn std::error::Error>> {
    let device_key = lockdown.get_value(Some("DevicePublicKey"), None).await?;
    let device_key = device_key.as_data().ok_or("Device public key unavailable")?.to_vec();
    let wifi = lockdown.get_value(Some("WiFiAddress"), None).await?;
    let wifi = wifi.as_string().ok_or("Device Wi-Fi address unavailable")?.to_owned();
    let made = credentials(&RsaPublicKey::from_pkcs1_pem(std::str::from_utf8(&device_key)?)?)?;
    let mut pair = plist::Dictionary::new();
    for (k, v) in [("DevicePublicKey", plist::Value::Data(device_key)), ("DeviceCertificate", plist::Value::Data(made.device)),
                   ("HostCertificate", plist::Value::Data(made.host)), ("HostID", host_id.into()),
                   ("RootCertificate", plist::Value::Data(made.root)),
                   ("WiFiMACAddress", wifi.into()), ("SystemBUID", buid.into())] {
        pair.insert(k.into(), v);
    }
    let mut options = plist::Dictionary::new();
    options.insert("ExtendedPairingErrors".into(), true.into());
    let mut request = plist::Dictionary::new();
    for (k, v) in [("Label", plist::Value::from(label)), ("Request", "Pair".into()), ("HostName", host_name.into()),
                   ("PairRecord", plist::Value::Dictionary(pair.clone())), ("ProtocolVersion", "2".into()),
                   ("PairingOptions", plist::Value::Dictionary(options))] {
        request.insert(k.into(), v);
    }
    // The request never carries private keys.
    pair.insert("RootPrivateKey".into(), plist::Value::Data(made.root_key));
    pair.insert("HostPrivateKey".into(), plist::Value::Data(made.host_key));
    Ok(Staged { record: pair, request: plist::Value::Dictionary(request) })
}

/// The pairing file a staged record becomes, with the device's escrow bag when known.
pub fn record(staged: &plist::Dictionary, escrow: Option<&[u8]>, udid: &str) -> Result<PairingFile, IdeviceError> {
    let mut record = staged.clone();
    record.remove("DevicePublicKey");
    if let Some(bag) = escrow { record.insert("EscrowBag".into(), plist::Value::Data(bag.to_vec())); }
    let mut file = PairingFile::from_value(&plist::Value::Dictionary(record))?;
    file.udid = Some(udid.to_owned());
    Ok(file)
}

async fn exchange(lockdown: &mut LockdownClient, request: &plist::Value) -> Result<plist::Dictionary, IdeviceError> {
    let mut xml = Vec::new();
    request.to_writer_xml(&mut xml)?;
    let mut framed = (xml.len() as u32).to_be_bytes().to_vec();
    framed.extend(xml);
    lockdown.idevice.send_raw(&framed).await?;
    let length = u32::from_be_bytes(lockdown.idevice.read_raw(4).await?.try_into().map_err(|_| IdeviceError::NotEnoughBytes(0, 4))?);
    if length == 0 || length > 1024 * 1024 { return Err(IdeviceError::UnexpectedResponse("invalid Pair reply size".into())); }
    Ok(plist::from_bytes(&lockdown.idevice.read_raw(length as usize).await?)?)
}

/// Send the staged Pair request, waiting up to `patience` for the Trust prompt.
pub async fn send(lockdown: &mut LockdownClient, staged: &Staged, patience: Duration) -> Answer {
    let deadline = tokio::time::Instant::now() + patience;
    loop {
        let reply = match exchange(lockdown, &staged.request).await {
            Ok(reply) => reply,
            Err(_) => return Answer::Uncertain("device-unavailable"),
        };
        match reply.get("Error").and_then(plist::Value::as_string) {
            None => return Answer::Accepted(reply),
            Some("PairingDialogResponsePending") if tokio::time::Instant::now() < deadline => {
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
            Some("PairingDialogResponsePending") => return Answer::Uncertain("trust-pending"),
            Some("PasswordProtected") => return Answer::Refused("device-locked"),
            Some("UserDeniedPairing") => return Answer::Refused("device-refused"),
            Some(_) => return Answer::Refused("device-refused"),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rsa::{pkcs1v15::{Signature, VerifyingKey}, pkcs8::DecodePrivateKey, signature::Verifier};
    use x509_cert::der::{Decode, DecodePem};

    fn sample() -> (Credentials, RsaPublicKey) {
        let device = RsaPublicKey::from(&RsaPrivateKey::new(&mut rsa::rand_core::OsRng, 2048).unwrap());
        (credentials(&device).unwrap(), device)
    }

    fn signed_by(cert: &Certificate, key: &RsaPublicKey) -> bool {
        let signature = Signature::try_from(cert.signature.raw_bytes()).unwrap();
        VerifyingKey::<Sha1>::new(key.clone()).verify(&cert.tbs_certificate.to_der().unwrap(), &signature).is_ok()
    }

    fn public(cert: &Certificate) -> RsaPublicKey {
        use rsa::pkcs1::DecodeRsaPublicKey;
        RsaPublicKey::from_pkcs1_der(cert.tbs_certificate.subject_public_key_info.subject_public_key.raw_bytes()).unwrap()
    }

    /// Extension OIDs with criticality, in order.
    fn extensions(cert: &Certificate) -> Vec<(String, bool)> {
        cert.tbs_certificate.extensions.iter().flatten().map(|e| (e.extn_id.to_string(), e.critical)).collect()
    }

    #[test]
    fn records_have_the_macos_layout_that_mobiledevice_accepts() {
        let (made, device) = sample();
        let [root, host, dev] = [&made.root, &made.host, &made.device].map(|pem| Certificate::from_pem(pem).unwrap());
        let root_key = RsaPrivateKey::from_pkcs8_pem(std::str::from_utf8(&made.root_key).unwrap()).unwrap();
        let host_key = RsaPrivateKey::from_pkcs8_pem(std::str::from_utf8(&made.host_key).unwrap()).unwrap();
        // Independent keys; each certificate carries the matching public key.
        assert_ne!(root_key, host_key);
        assert_eq!(public(&root), RsaPublicKey::from(&root_key));
        assert_eq!(public(&host), RsaPublicKey::from(&host_key));
        assert_eq!(public(&dev), device);
        // Root is self-signed; host and device chain to it (the check macOS failed on).
        for cert in [&root, &host, &dev] {
            assert!(signed_by(cert, &RsaPublicKey::from(&root_key)));
            assert_eq!(cert.signature_algorithm.oid, SHA1_WITH_RSA);
            assert_eq!(cert.tbs_certificate.version, Version::V3);
            assert_eq!(cert.tbs_certificate.serial_number.as_bytes(), &[0u8][..]);
            assert_eq!(cert.tbs_certificate.issuer, Name::default());
            assert_eq!(cert.tbs_certificate.subject, Name::default());
            let validity = cert.tbs_certificate.validity;
            assert!(matches!(validity.not_before, Time::UtcTime(_)) && matches!(validity.not_after, Time::UtcTime(_)));
            assert_eq!(validity.not_after.to_unix_duration() - validity.not_before.to_unix_duration(), LIFETIME);
        }
        assert!(!signed_by(&dev, &device), "the device certificate must not look self-signed");
        let (bc, ski, ku) = ("2.5.29.19".to_owned(), "2.5.29.14".to_owned(), "2.5.29.15".to_owned());
        assert_eq!(extensions(&root), vec![(bc.clone(), true), (ski.clone(), false)]);
        for leaf in [&host, &dev] {
            assert_eq!(extensions(leaf), vec![(bc.clone(), true), (ski.clone(), false), (ku.clone(), true)]);
            let usage = leaf.tbs_certificate.get::<KeyUsage>().unwrap().unwrap().1;
            assert_eq!(usage.0, KeyUsages::DigitalSignature | KeyUsages::KeyEncipherment);
            assert!(!leaf.tbs_certificate.get::<BasicConstraints>().unwrap().unwrap().1.ca);
        }
        assert!(root.tbs_certificate.get::<BasicConstraints>().unwrap().unwrap().1.ca);
        let key_id = root.tbs_certificate.get::<SubjectKeyIdentifier>().unwrap().unwrap().1;
        assert_eq!(key_id.0.as_bytes(), Sha1::digest(root.tbs_certificate.subject_public_key_info.subject_public_key.raw_bytes()).as_slice());
        for (pem, header) in [(&made.root, "CERTIFICATE"), (&made.host, "CERTIFICATE"), (&made.device, "CERTIFICATE"),
                              (&made.root_key, "PRIVATE KEY"), (&made.host_key, "PRIVATE KEY")] {
            assert!(pem.starts_with(format!("-----BEGIN {header}-----\n").as_bytes()));
        }
        // DER re-encodes identically (no builder-added extensions or reordering).
        assert_eq!(Certificate::from_der(&host.to_der().unwrap()).unwrap(), host);
    }

    #[test]
    fn staged_record_round_trips_into_a_complete_pairing_file_before_any_device_answer() {
        let (made, _) = sample();
        let mut staged = plist::Dictionary::new();
        for (k, v) in [("DevicePublicKey", plist::Value::Data(b"pem".to_vec())), ("DeviceCertificate", plist::Value::Data(made.device)),
                       ("HostCertificate", plist::Value::Data(made.host)), ("HostID", "5D2C2E8A-0000-4000-8000-000000000001".into()),
                       ("RootCertificate", plist::Value::Data(made.root)), ("RootPrivateKey", plist::Value::Data(made.root_key)),
                       ("HostPrivateKey", plist::Value::Data(made.host_key)),
                       ("WiFiMACAddress", "00:00:00:00:00:01".into()), ("SystemBUID", "5D2C2E8A-0000-4000-8000-000000000002".into())] {
            staged.insert(k.into(), v);
        }
        let early = record(&staged, None, "00008030-001A2B3C4D5E6F70").unwrap();
        let late = record(&staged, Some(b"escrow"), "00008030-001A2B3C4D5E6F70").unwrap();
        assert_eq!(crate::pairing_transaction::identity(&early), crate::pairing_transaction::identity(&late));
        assert!(early.escrow_bag.is_none() && late.escrow_bag.as_deref() == Some(&b"escrow"[..]));
        assert_ne!(late.host_private_key, late.root_private_key);
        let bytes = late.clone().serialize().unwrap();
        let reread = PairingFile::from_bytes(&bytes).unwrap();
        assert_eq!(reread.host_id, "5D2C2E8A-0000-4000-8000-000000000001");
        assert_eq!(crate::pairing_transaction::identity(&reread), crate::pairing_transaction::identity(&late));
        let saved: plist::Dictionary = plist::from_bytes(&bytes).unwrap();
        assert!(!saved.contains_key("DevicePublicKey"));
    }

    #[test]
    fn records_missing_the_escrow_bag_or_using_one_key_need_repair() {
        let (made, _) = sample();
        let mut staged = plist::Dictionary::new();
        for (k, v) in [("DeviceCertificate", plist::Value::Data(made.device)), ("HostCertificate", plist::Value::Data(made.host)),
                       ("HostID", "5D2C2E8A-0000-4000-8000-000000000001".into()), ("RootCertificate", plist::Value::Data(made.root)),
                       ("RootPrivateKey", plist::Value::Data(made.root_key)), ("HostPrivateKey", plist::Value::Data(made.host_key.clone())),
                       ("WiFiMACAddress", "00:00:00:00:00:01".into()), ("SystemBUID", "5D2C2E8A-0000-4000-8000-000000000002".into())] {
            staged.insert(k.into(), v);
        }
        let complete = record(&staged, Some(&[7u8; 32]), "UDID").unwrap();
        assert!(!crate::incomplete(Some(&complete)));
        assert!(crate::incomplete(Some(&record(&staged, None, "UDID").unwrap())));
        assert!(crate::incomplete(Some(&record(&staged, Some(&[]), "UDID").unwrap())));
        // The earlier zLoader layout: one key for root and host, which macOS rejects.
        staged.insert("RootPrivateKey".into(), plist::Value::Data(made.host_key));
        assert!(crate::incomplete(Some(&record(&staged, Some(&[7u8; 32]), "UDID").unwrap())));
        assert!(!crate::incomplete(None));
    }
}
