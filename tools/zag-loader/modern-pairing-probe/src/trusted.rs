//! Lockdown and remote pairing service connections shared by the probe and
//! the creator. Windows authenticates the lockdown peer against the device
//! certificate in the existing trust record, exactly as zag-usb does, instead
//! of relying on the upstream verifier. The trust module is shared, not copied.
use idevice::{
    IdeviceError, lockdown::LockdownClient, provider::UsbmuxdProvider,
    remote_pairing::RemotePairingLockdownService,
};
#[cfg(not(windows))]
use idevice::IdeviceService;

#[cfg(windows)]
#[path = "../../native-usb/src/windows_device_trust.rs"]
#[allow(dead_code)]
mod windows_device_trust;

#[cfg(windows)]
pub(crate) fn connection_kind(connection: &idevice::usbmuxd::Connection) -> Option<&'static str> {
    match connection {
        idevice::usbmuxd::Connection::Usb => Some("usb"),
        idevice::usbmuxd::Connection::Network(_) => Some("network"),
        _ => None,
    }
}

pub async fn open_trusted_lockdown(provider: &UsbmuxdProvider, record: &idevice::pairing_file::PairingFile)
    -> Result<LockdownClient, &'static str>
{
    #[cfg(windows)]
    {
        windows_device_trust::open_lockdown(provider, record).await.map_err(|_| "usb_trust_failed")
    }
    #[cfg(not(windows))]
    {
        let mut lockdown = LockdownClient::connect(provider).await.map_err(|_| "lockdown_unavailable")?;
        lockdown.start_session(record).await.map_err(|_| "usb_trust_failed")?;
        Ok(lockdown)
    }
}

pub async fn remote_pairing_service(provider: &UsbmuxdProvider) -> Result<RemotePairingLockdownService, IdeviceError> {
    #[cfg(windows)]
    { windows_device_trust::connect_service::<RemotePairingLockdownService>(provider, "usb").await }
    #[cfg(not(windows))]
    { RemotePairingLockdownService::connect(provider).await }
}

