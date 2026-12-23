//! Installing Pocket, and renewing it: the same work, over whatever Pocket is there (its game,
//! sign-in and settings stay).

use std::path::Path;

use idevice::provider::IdeviceProvider;
use isideload::dev::devices::DevicesApi;
use rootcause::{option_ext::OptionExt, prelude::*};
use serde::Serialize;

use crate::account::Session;
use crate::identity::{Identity, ours};
use crate::record::{Installed, now};
use crate::{bundle, device};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Stage {
    /// The device and the app registered with the Apple Account, and the app signed.
    Signing,
    Copying,
    /// The signing identity given to the app.
    Finishing,
}

/// `fraction`: of this stage, 0 to 1, when it can be told.
pub type Progress<'a> = &'a (dyn Fn(Stage, Option<f32>) + Send + Sync);

/// `work`: a folder of its own for the unpacked and signed app, removed at the end.
pub async fn install(
    session: &mut Session,
    device: &device::Device,
    ipa: &[u8],
    work: &Path,
    progress: Progress<'_>,
) -> Result<Installed, Report> {
    // It holds the passphrase: gone whether the install worked, failed or was stopped.
    let _gone = Work(work);
    run(session, device, ipa, work, progress).await
}

/// The working files, removed when the work ends in any way.
pub(crate) struct Work<'a>(pub &'a Path);
impl Drop for Work<'_> {
    fn drop(&mut self) {
        clear(self.0);
    }
}

/// Removes an install's working files; at the start too, for one the PC cut short.
pub fn clear(work: &Path) {
    if let Err(error) = std::fs::remove_dir_all(work)
        && work.exists()
    {
        tracing::warn!("the working files could not be removed: {error}");
    }
}

async fn run(session: &mut Session, device: &device::Device, ipa: &[u8], work: &Path, progress: Progress<'_>) -> Result<Installed, Report> {
    progress(Stage::Signing, None);
    let carried = bundle::inspect(ipa)?;
    let team = session.team.clone();
    // Apple's answer first: with none, the signing would take it that there is no certificate.
    let has_certificate = ours(session).await?.is_some();
    session.expects_certificate(has_certificate);
    session.sideloader.get_dev_session().ensure_device_registered(&team, &device.name, &device.udid, None).await?;

    let passphrase = bundle::passphrase();
    let app = match sign(session, ipa, work, &passphrase, true).await {
        // As tools/install.sh: some teams are refused the increased memory limit; Pocket runs
        // without it.
        Err(error) if error.to_string().contains("increased memory entitlement") => {
            tracing::info!("this team cannot have the increased memory limit; signing without it");
            sign(session, ipa, work, &passphrase, false).await?
        }
        signed => signed?,
    };
    let profile = std::fs::read(app.join("embedded.mobileprovision")).context("the signed app has no provisioning profile")?;
    let provision = bundle::provision(&profile)?;
    let signed: plist::Dictionary = plist::from_file(app.join("Info.plist"))?;
    let bundle_id = signed.get("CFBundleIdentifier").and_then(plist::Value::as_string).ok_or_report()?.to_owned();
    // Before the copy: an account that cannot give it fails with nothing changed on the device.
    let identity = Identity::of(session, &profile, &passphrase).await?;

    progress(Stage::Copying, Some(0.0));
    // Only now: a device connected again since the start has a new connection.
    let provider = device::provider(&device.udid).await?;
    isideload::sideload::install::install_app(&provider, &app, |percent| {
        progress(Stage::Copying, Some((percent as f32 / 100.0).clamp(0.0, 1.0)));
    })
    .await?;

    progress(Stage::Finishing, None);
    give(&identity, &provider, &bundle_id).await?;
    Ok(Installed {
        device_name: device.name.clone(),
        version: carried.version,
        bundle_id,
        installed: now(),
        // Whichever comes first: iOS refuses the app without either.
        expires: provision.expires.min(identity.expires),
        free: provision.free,
    })
}

async fn sign(session: &mut Session, ipa: &[u8], work: &Path, passphrase: &str, more_memory: bool) -> Result<std::path::PathBuf, Report> {
    // Unpacked anew each time: signing changes the bundle identifier in place.
    let app = bundle::unpack(ipa, work, passphrase)?;
    let team = session.team.clone();
    let (signed, _) =
        session.sideloader.sign_app(app, Some(team), more_memory, None::<fn(f32) -> std::future::Ready<()>>, None, None).await?;
    Ok(signed)
}

/// iOS may take a moment to list an app it has just installed.
async fn give(identity: &Identity, provider: &dyn IdeviceProvider, bundle_id: &str) -> Result<(), Report> {
    let mut tries = 0;
    loop {
        match identity.give(provider, bundle_id).await {
            Err(error) if tries < 4 => {
                tries += 1;
                tracing::info!("Pocket is not ready for its signing identity yet ({error})");
                tokio::time::sleep(std::time::Duration::from_secs(2)).await;
            }
            done => return done,
        }
    }
}
