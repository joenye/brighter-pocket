//! The iPhone or iPad, over Apple's USB driver (Apple Mobile Device Service, which driver.rs installs, as
//! iTunes and the Apple Devices app do; it listens on 127.0.0.1:27015).

use std::time::Duration;

use idevice::installation_proxy::InstallationProxyClient;
use idevice::lockdown::LockdownClient;
use idevice::provider::{IdeviceProvider, UsbmuxdProvider};
use idevice::usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection, UsbmuxdDevice};
use idevice::{IdeviceError, IdeviceService, amfi::AmfiClient};
use rootcause::prelude::*;
use serde::Serialize;
use tokio::time::timeout;

/// Pocket's own minimum (tools/build_ios.py, MINIMUM_OS), and the room the game takes with a
/// margin for its next update.
pub const MINIMUM_IOS: u32 = 17;
pub const NEEDED_BYTES: u64 = 2_000_000_000;
const ANSWER: Duration = Duration::from_secs(8);
/// For the player to find the device, tap Trust and type its passcode.
const TRUST: Duration = Duration::from_secs(120);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Trust {
    Trusted,
    /// Paired, and locked since it was last restarted: it says no more until it is unlocked.
    Locked,
    /// Not paired with this PC, or it has forgotten it: `pair` asks on the device.
    NotYet,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Device {
    pub udid: String,
    pub name: String,
    /// "iPhone" or "iPad".
    pub kind: String,
    pub ios: String,
    pub supported: bool,
    pub wired: bool,
    pub trust: Trust,
    /// None: not known (not trusted yet).
    pub developer_mode: Option<bool>,
    pub enough_space: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Devices {
    /// Apple's driver answers.
    pub driver: bool,
    pub devices: Vec<Device>,
}

fn address() -> UsbmuxdAddr {
    UsbmuxdAddr::from_env_var().unwrap_or_default()
}

/// Whether Apple's driver answers.
pub async fn has_driver() -> bool {
    matches!(timeout(ANSWER, UsbmuxdConnection::default()).await, Ok(Ok(_)))
}

/// Every device the driver sees. One that does not answer is left out until it does.
pub async fn list() -> Devices {
    let Ok(Ok(mut driver)) = timeout(ANSWER, UsbmuxdConnection::default()).await else {
        return Devices { driver: false, devices: vec![] };
    };
    let Ok(Ok(found)) = timeout(ANSWER, driver.get_devices()).await else {
        return Devices { driver: true, devices: vec![] };
    };
    let mut devices: Vec<Device> = vec![];
    for entry in found {
        let wired = entry.connection_type == Connection::Usb;
        match timeout(ANSWER, describe(&entry, wired)).await {
            Ok(Ok(device)) => match devices.iter_mut().find(|d| d.udid == device.udid) {
                // On the cable and the network at once: the cable.
                Some(known) if device.wired && !known.wired => *known = device,
                Some(_) => {}
                None => devices.push(device),
            },
            Ok(Err(error)) => tracing::debug!("a device did not say what it is: {error:?}"),
            Err(_) => tracing::debug!("a device did not answer"),
        }
    }
    Devices { driver: true, devices }
}

async fn describe(entry: &UsbmuxdDevice, wired: bool) -> Result<Device, IdeviceError> {
    let provider = entry.to_provider(address(), crate::NAME);
    let mut lockdown = LockdownClient::connect(&provider).await?;
    let name = text(&mut lockdown, "DeviceName").await?;
    let kind = if text(&mut lockdown, "ProductType").await?.starts_with("iPad") { "iPad" } else { "iPhone" };
    let ios = text(&mut lockdown, "ProductVersion").await?;
    let trust = match provider.get_pairing_file().await {
        Ok(pairing) => trust(lockdown.start_session(&pairing).await)?,
        Err(_) => Trust::NotYet,
    };
    let (mut developer_mode, mut enough_space) = (None, None);
    if trust == Trust::Trusted {
        developer_mode =
            lockdown.get_value(Some("DeveloperModeStatus"), Some("com.apple.security.mac.amfi")).await.ok().and_then(|v| v.as_boolean());
        enough_space = lockdown
            .get_value(Some("AmountDataAvailable"), Some("com.apple.disk_usage"))
            .await
            .ok()
            .and_then(|v| v.as_unsigned_integer())
            .map(|bytes| bytes >= NEEDED_BYTES);
    }
    Ok(Device {
        udid: entry.udid.clone(),
        name,
        kind: kind.into(),
        supported: supported(&ios),
        ios,
        wired,
        trust,
        developer_mode,
        enough_space,
    })
}

/// What a session with the kept pairing says. Only a device that no longer knows this PC is asked
/// again: a new pairing takes the place of the one Apple's own apps use too.
fn trust<T>(session: Result<T, IdeviceError>) -> Result<Trust, IdeviceError> {
    match session {
        Ok(_) => Ok(Trust::Trusted),
        Err(IdeviceError::InvalidHostID) => Ok(Trust::NotYet),
        Err(IdeviceError::PasswordProtected | IdeviceError::DeviceLocked) => Ok(Trust::Locked),
        Err(error) => Err(error),
    }
}

fn supported(ios: &str) -> bool {
    ios.split('.').next().and_then(|major| major.parse::<u32>().ok()).is_some_and(|major| major >= MINIMUM_IOS)
}

async fn text(lockdown: &mut LockdownClient, key: &str) -> Result<String, IdeviceError> {
    let value = lockdown.get_value(Some(key), None).await?;
    value.as_string().map(str::to_owned).ok_or_else(|| IdeviceError::UnexpectedResponse(format!("{key} is not text")))
}

pub(crate) async fn provider(udid: &str) -> Result<UsbmuxdProvider, Report> {
    let mut driver = UsbmuxdConnection::default().await.context("Apple's driver does not answer")?;
    let found = driver.get_devices().await.context("Apple's driver does not answer")?;
    let entries = || found.iter().filter(|d| d.udid == udid);
    // On the cable and the network at once: the cable.
    let entry = entries().find(|d| d.connection_type == Connection::Usb).or_else(|| entries().next());
    let entry = entry.ok_or_else(|| report!("the device is not connected"))?;
    Ok(entry.to_provider(address(), crate::NAME))
}

/// Asks the device to trust this PC, and waits for the answer. Ok(false): it is locked, or nobody
/// answered; ask again. One request for the whole wait: another would be a new key, and a new
/// question on the device. Apple's driver keeps the pairing, as when iTunes makes one.
pub async fn pair(udid: &str) -> Result<bool, Report> {
    let provider = provider(udid).await?;
    let mut driver = UsbmuxdConnection::default().await?;
    let mut lockdown = LockdownClient::connect(&provider).await?;
    let computer = driver.get_buid().await?;
    let host = uuid::Uuid::new_v4().to_string().to_uppercase();
    match timeout(TRUST, lockdown.pair(host, computer, Some(crate::NAME))).await {
        Ok(Ok(mut pairing)) => {
            pairing.udid = Some(udid.to_owned());
            driver.save_pair_record(udid, pairing.serialize()?).await?;
            Ok(true)
        }
        Err(_) | Ok(Err(IdeviceError::PasswordProtected)) => Ok(false),
        Ok(Err(error)) => Err(report!(error).context("the device did not trust this PC").into_dynamic()),
    }
}

/// Whether an app is on the device. None: it did not answer (locked, or gone), which says nothing.
pub async fn has_app(udid: &str, bundle_id: &str) -> Option<bool> {
    let ask = async {
        let provider = provider(udid).await?;
        let mut apps = InstallationProxyClient::connect(&provider).await?;
        let found = apps.get_apps(None, Some(vec![bundle_id.to_owned()])).await?;
        Ok::<_, Report>(found.contains_key(bundle_id))
    };
    match timeout(ANSWER, ask).await {
        Ok(Ok(there)) => Some(there),
        Ok(Err(error)) => {
            tracing::debug!("the device did not say which apps it has: {error}");
            None
        }
        Err(_) => None,
    }
}

/// Makes Developer Mode show in the device's Settings, where it is hidden until a developer tool
/// asks. The player turns it on there.
pub async fn show_developer_mode(udid: &str) -> Result<(), Report> {
    let provider = provider(udid).await?;
    AmfiClient::connect(&provider).await?.reveal_developer_mode_option_in_ui().await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_device_that_forgot_this_pc_is_asked_again() {
        assert_eq!(trust(Ok(())).unwrap(), Trust::Trusted);
        assert_eq!(trust::<()>(Err(IdeviceError::InvalidHostID)).unwrap(), Trust::NotYet);
        assert_eq!(trust::<()>(Err(IdeviceError::PasswordProtected)).unwrap(), Trust::Locked);
        assert!(trust::<()>(Err(IdeviceError::DeviceNotFound)).is_err());
    }

    #[test]
    fn needs_ios_17() {
        assert!(supported("17.0") && supported("27.2.1"));
        assert!(!supported("16.7.10") && !supported("") && !supported("x"));
    }
}
