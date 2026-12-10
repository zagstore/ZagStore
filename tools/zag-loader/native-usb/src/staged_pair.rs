//! Lockdown pairing in two steps, so the complete candidate record (including its
//! private key) can be written durably before the device is asked to trust it.
//! `LockdownClient::pair` only returns the record after the device has accepted it,
//! which leaves no record to recover if the helper stops in between.
//!
//! Certificate construction follows idevice's `ca.rs` and `build_pair_request`
//! (Copyright 2026 Jackson Coxson, MIT licence, IDeviceKitten/LICENSE.txt); the
//! request and record have the same fields, so the device sees the same Pair.
use idevice::{IdeviceError, lockdown::LockdownClient, pairing_file::PairingFile};
use rsa::{RsaPrivateKey, RsaPublicKey, pkcs1::DecodeRsaPublicKey, pkcs1v15::SigningKey,
          pkcs8::{EncodePrivateKey, LineEnding, SubjectPublicKeyInfo}};
use sha2::Sha256;
use std::{str::FromStr, time::Duration};
use x509_cert::{Certificate, builder::{Builder, CertificateBuilder, Profile}, der::{EncodePem, asn1::GeneralizedTime},
                name::Name, serial_number::SerialNumber, time::{Time, Validity}};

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

fn certificate(signing: &RsaPrivateKey, subject: &RsaPublicKey, name: Option<&str>) -> Result<Certificate, Box<dyn std::error::Error>> {
    let name = match name { Some(n) => Name::from_str(&format!("CN={n}"))?, None => Name::default() };
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH)?;
    let validity = Validity {
        not_before: Time::GeneralTime(GeneralizedTime::from_unix_duration(now)?),
        not_after: Time::GeneralTime(GeneralizedTime::from_unix_duration(now + Duration::from_secs(365 * 9 * 12 * 31 * 24 * 60 * 60))?),
    };
    let signer = SigningKey::<Sha256>::new(signing.clone());
    let builder = CertificateBuilder::new(Profile::Root, SerialNumber::new(&[1])?, validity, name,
        SubjectPublicKeyInfo::from_key(subject.clone())?, &signer)?;
    Ok(builder.build()?)
}

pub async fn stage(lockdown: &mut LockdownClient, host_id: &str, buid: &str, label: &str, host_name: &str)
    -> Result<Staged, Box<dyn std::error::Error>> {
    let device_key = lockdown.get_value(Some("DevicePublicKey"), None).await?;
    let device_key = device_key.as_data().ok_or("Device public key unavailable")?.to_vec();
    let wifi = lockdown.get_value(Some("WiFiAddress"), None).await?;
    let wifi = wifi.as_string().ok_or("Device Wi-Fi address unavailable")?.to_owned();
    let device_public = RsaPublicKey::from_pkcs1_pem(std::str::from_utf8(&device_key)?)?;
    let private = RsaPrivateKey::new(&mut rsa::rand_core::OsRng, 2048)?;
    let host = certificate(&private, &RsaPublicKey::from(&private), None)?.to_pem(LineEnding::LF)?.into_bytes();
    let device = certificate(&private, &device_public, Some("Device"))?.to_pem(LineEnding::LF)?.into_bytes();
    let private = private.to_pkcs8_pem(LineEnding::LF)?.as_bytes().to_vec();
    let mut pair = plist::Dictionary::new();
    for (k, v) in [("DevicePublicKey", plist::Value::Data(device_key)), ("DeviceCertificate", plist::Value::Data(device)),
                   ("HostCertificate", plist::Value::Data(host.clone())), ("HostID", host_id.into()),
                   ("RootCertificate", plist::Value::Data(host)), ("RootPrivateKey", plist::Value::Data(private.clone())),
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
    // The host key is the root key, as in idevice; the request never carries it.
    pair.insert("HostPrivateKey".into(), plist::Value::Data(private));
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

    #[test]
    fn staged_record_round_trips_into_a_complete_pairing_file_before_any_device_answer() {
        let private = RsaPrivateKey::new(&mut rsa::rand_core::OsRng, 2048).unwrap();
        let device_public = RsaPublicKey::from(&RsaPrivateKey::new(&mut rsa::rand_core::OsRng, 2048).unwrap());
        let host = certificate(&private, &RsaPublicKey::from(&private), None).unwrap().to_pem(LineEnding::LF).unwrap().into_bytes();
        let device = certificate(&private, &device_public, Some("Device")).unwrap().to_pem(LineEnding::LF).unwrap().into_bytes();
        let key = private.to_pkcs8_pem(LineEnding::LF).unwrap().as_bytes().to_vec();
        let mut staged = plist::Dictionary::new();
        for (k, v) in [("DevicePublicKey", plist::Value::Data(b"pem".to_vec())), ("DeviceCertificate", plist::Value::Data(device)),
                       ("HostCertificate", plist::Value::Data(host.clone())), ("HostID", "5D2C2E8A-0000-4000-8000-000000000001".into()),
                       ("RootCertificate", plist::Value::Data(host)), ("RootPrivateKey", plist::Value::Data(key.clone())),
                       ("HostPrivateKey", plist::Value::Data(key)),
                       ("WiFiMACAddress", "00:00:00:00:00:01".into()), ("SystemBUID", "5D2C2E8A-0000-4000-8000-000000000002".into())] {
            staged.insert(k.into(), v);
        }
        let early = record(&staged, None, "00008030-001A2B3C4D5E6F70").unwrap();
        let late = record(&staged, Some(b"escrow"), "00008030-001A2B3C4D5E6F70").unwrap();
        assert_eq!(crate::pairing_transaction::identity(&early), crate::pairing_transaction::identity(&late));
        assert!(early.escrow_bag.is_none() && late.escrow_bag.as_deref() == Some(&b"escrow"[..]));
        let bytes = late.clone().serialize().unwrap();
        let reread = PairingFile::from_bytes(&bytes).unwrap();
        assert_eq!(reread.host_id, "5D2C2E8A-0000-4000-8000-000000000001");
        assert_eq!(crate::pairing_transaction::identity(&reread), crate::pairing_transaction::identity(&late));
    }
}
