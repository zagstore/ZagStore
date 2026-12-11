//! Host/device mutual TLS for Windows UsbMux connections. The pinned upstream
//! pairing protocol can supply the credentials, but its generic TLS verifier
//! intentionally skips device authentication. Match the captured device cert
//! and verify the handshake's proof of private-key possession here.

use idevice::{Idevice, IdeviceError, IdeviceService, ReadWrite, lockdown::LockdownClient,
              pairing_file::PairingFile, provider::{IdeviceProvider, UsbmuxdProvider}, usbmuxd::Connection};
use rustls::{
    ClientConfig, DigitallySignedStruct, SignatureScheme,
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    crypto::{CryptoProvider, verify_tls12_signature, verify_tls13_signature},
    pki_types::{CertificateDer, PrivateKeyDer, ServerName, UnixTime, pem::PemObject},
};
use std::{io::{self, Cursor}, sync::Arc};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

const MAX_LOCKDOWN_FRAME: usize = 64 * 1024;

#[derive(Debug)]
struct PairingPin {
    certificate: CertificateDer<'static>,
    crypto: Arc<CryptoProvider>,
}

impl ServerCertVerifier for PairingPin {
    fn verify_server_cert(&self, presented: &CertificateDer<'_>, _: &[CertificateDer<'_>],
                          _: &ServerName<'_>, _: &[u8], _: UnixTime) -> Result<ServerCertVerified, rustls::Error> {
        if presented.as_ref() != self.certificate.as_ref() {
            return Err(rustls::Error::InvalidCertificate(rustls::CertificateError::ApplicationVerificationFailure));
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(&self, message: &[u8], cert: &CertificateDer<'_>,
                              signature: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls12_signature(message, cert, signature, &self.crypto.signature_verification_algorithms)
    }

    fn verify_tls13_signature(&self, message: &[u8], cert: &CertificateDer<'_>,
                              signature: &DigitallySignedStruct) -> Result<HandshakeSignatureValid, rustls::Error> {
        verify_tls13_signature(message, cert, signature, &self.crypto.signature_verification_algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.crypto.signature_verification_algorithms.supported_schemes()
    }
}

async fn secure_socket(socket: Box<dyn ReadWrite>, pairing: &PairingFile) -> Result<Box<dyn ReadWrite>, IdeviceError> {
    let crypto = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let pin = Arc::new(PairingPin { certificate: pairing.device_certificate.clone(), crypto: crypto.clone() });
    let private = PrivateKeyDer::from_pem_slice(&pairing.host_private_key)?;
    let config = ClientConfig::builder_with_provider(crypto).with_safe_default_protocol_versions()?
        .dangerous().with_custom_certificate_verifier(pin)
        .with_client_auth_cert(vec![pairing.host_certificate.clone()], private)?;
    let name = ServerName::try_from("Device").expect("constant DNS name");
    let stream = tokio_rustls::TlsConnector::from(Arc::new(config)).connect(name, socket).await?;
    Ok(Box::new(stream))
}

pub async fn open_lockdown(provider: &dyn IdeviceProvider, pairing: &PairingFile) -> Result<LockdownClient, IdeviceError> {
    let mut socket = provider.connect(LockdownClient::LOCKDOWND_PORT).await?.get_socket()
        .ok_or(IdeviceError::NoEstablishedConnection)?;
    let fields = [
        ("Label", provider.label()),
        ("Request", "StartSession"),
        ("HostID", pairing.host_id.as_str()),
        ("SystemBUID", pairing.system_buid.as_str()),
    ];
    let request_fields = fields.into_iter().map(|(key, value)| {
        (key.to_owned(), plist::Value::String(value.to_owned()))
    }).collect::<plist::Dictionary>();
    let mut request = Vec::new();
    plist::Value::Dictionary(request_fields).to_writer_xml(&mut request)?;
    socket.write_u32(request.len() as u32).await?;
    socket.write_all(&request).await?;
    socket.flush().await?;
    let length = socket.read_u32().await? as usize;
    if length == 0 || length > MAX_LOCKDOWN_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "Invalid lockdown frame size").into());
    }
    let mut response = vec![0; length];
    socket.read_exact(&mut response).await?;
    let response = plist::Value::from_reader(Cursor::new(response))?;
    let fields = response.as_dictionary().ok_or_else(|| IdeviceError::UnexpectedResponse("Invalid lockdown session response".into()))?;
    if fields.get("Error").and_then(plist::Value::as_string) == Some("InvalidHostID") {
        return Err(IdeviceError::InvalidHostID);
    }
    if fields.contains_key("Error") || fields.get("EnableSessionSSL").and_then(plist::Value::as_boolean) != Some(true) {
        return Err(IdeviceError::UnexpectedResponse("Authenticated lockdown session unavailable".into()));
    }
    let mut lockdown = LockdownClient::new(Idevice::new(secure_socket(socket, pairing).await?, provider.label()));
    lockdown.session_id = fields.get("SessionID").and_then(plist::Value::as_string).map(str::to_owned);
    Ok(lockdown)
}

pub async fn connect_service<S: IdeviceService>(provider: &UsbmuxdProvider) -> Result<S, IdeviceError> {
    let pairing = provider.get_pairing_file().await?;
    let mut lockdown = open_lockdown(provider, &pairing).await?;
    let id = lockdown.get_value(Some("UniqueDeviceID"), None).await?;
    let id = id.as_string().ok_or_else(|| IdeviceError::UnexpectedResponse("Invalid device identity".into()))?;
    if !id.eq_ignore_ascii_case(&provider.udid) ||
        pairing.udid.as_ref().is_some_and(|expected| !id.eq_ignore_ascii_case(expected)) {
        return Err(IdeviceError::UnexpectedResponse("Live device identity mismatch".into()));
    }
    let (port, ssl) = lockdown.start_service(S::service_name()).await?;
    if !ssl {
        let mut mux = provider.addr.connect(provider.tag).await?;
        let devices = mux.get_devices().await?;
        let mut matching = devices.iter().filter(|device| device.device_id == provider.device_id);
        if !matching.next().is_some_and(|device| device.udid.eq_ignore_ascii_case(id)
                && matches!(device.connection_type, Connection::Usb)) || matching.next().is_some() {
            return Err(IdeviceError::UnexpectedResponse("Network device did not offer an encrypted service".into()));
        }
    }
    let mut device = provider.connect(port).await?;
    if ssl {
        let socket = device.get_socket().ok_or(IdeviceError::NoEstablishedConnection)?;
        device = Idevice::new(secure_socket(socket, &pairing).await?, provider.label());
    }
    device.set_udid(id);
    S::from_stream(device).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairing_pin_rejects_unrelated_certificate() {
        let pin = PairingPin {
            certificate: CertificateDer::from(vec![1, 2]),
            crypto: Arc::new(rustls::crypto::aws_lc_rs::default_provider()),
        };
        let name = ServerName::try_from("Device").unwrap();
        let now = UnixTime::since_unix_epoch(std::time::Duration::ZERO);
        assert!(pin.verify_server_cert(&CertificateDer::from(vec![2, 1]), &[], &name, &[], now).is_err());
        assert!(pin.verify_server_cert(&CertificateDer::from(vec![1, 2]), &[], &name, &[], now).is_ok());
    }
}
