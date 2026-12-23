//! The Pocket app this companion carries: an .ipa built from this repository on GitHub
//! (tools/build_ios.py --companion windows), holding nothing of the game.

use std::fs;
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};

use rand::{RngCore, rngs::OsRng};
use rootcause::{option_ext::OptionExt, prelude::*};

/// Info.plist: the passphrase of the signing identity that follows the install over the cable
/// (identity.rs). Pocket reads it at its first start (launcher/Pocket/PocketLocalSigning.m).
pub const PASSPHRASE_KEY: &str = "PocketSigningIdentityPassphrase";
/// Info.plist: which companion the app names in its own text ("PC"), and that it gets the game
/// from Steam itself. Set by tools/build_ios.py; an .ipa without them is not for this companion.
pub const COMPUTER_KEY: &str = "PocketCompanionComputer";
pub const FROM_STEAM_KEY: &str = "PocketGameFromSteam";

/// What the carried app says of itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppInfo {
    pub version: String,
    pub bundle_id: String,
    pub name: String,
}

/// A new passphrase: 24 random bytes in hex, as the Mac's tools/give_signing_identity.sh makes.
pub fn passphrase() -> String {
    let mut bytes = [0u8; 24];
    OsRng.fill_bytes(&mut bytes);
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Reads the carried app's Info.plist and refuses one this companion cannot set up.
pub fn inspect(ipa: &[u8]) -> Result<AppInfo, Report> {
    let mut archive = zip::ZipArchive::new(Cursor::new(ipa)).context("the Pocket app is not an .ipa")?;
    let name = archive
        .file_names()
        .filter_map(Result::ok)
        .find(|n| is_main_plist(n))
        .map(|n| n.into_owned())
        .ok_or_else(|| report!("the Pocket app has no Info.plist"))?;
    let mut data = Vec::new();
    archive.by_name(&name)?.read_to_end(&mut data)?;
    info(&plist::from_bytes(&data).context("the Pocket app's Info.plist cannot be read")?)
}

fn is_main_plist(name: &str) -> bool {
    let parts: Vec<&str> = name.split('/').collect();
    matches!(parts.as_slice(), ["Payload", app, "Info.plist"] if app.ends_with(".app"))
}

fn info(plist: &plist::Dictionary) -> Result<AppInfo, Report> {
    let text = |key: &str| plist.get(key).and_then(plist::Value::as_string).map(str::to_owned);
    if text(COMPUTER_KEY).is_none() || plist.get(FROM_STEAM_KEY).and_then(plist::Value::as_boolean) != Some(true) {
        bail!("the Pocket app was not built for this companion");
    }
    Ok(AppInfo {
        version: text("CFBundleShortVersionString").ok_or_report()?,
        bundle_id: text("CFBundleIdentifier").ok_or_report()?,
        name: text("CFBundleDisplayName").or_else(|| text("CFBundleName")).unwrap_or_else(|| "Pocket".into()),
    })
}

/// Unpacks the app into `folder` (emptied first) with the passphrase in its Info.plist, ready to
/// be signed; returns the .app.
pub fn unpack(ipa: &[u8], folder: &Path, passphrase: &str) -> Result<PathBuf, Report> {
    if folder.exists() {
        fs::remove_dir_all(folder).context("the last install's working files could not be removed")?;
    }
    fs::create_dir_all(folder)?;
    let mut archive = zip::ZipArchive::new(Cursor::new(ipa)).context("the Pocket app is not an .ipa")?;
    let mut app = None;
    for index in 0..archive.len() {
        let mut entry = archive.by_index(index)?;
        // enclosed_name: never outside the folder, whatever the archive says.
        let relative = entry.enclosed_name().ok_or_else(|| report!("the Pocket app names a file outside itself"))?;
        let target = folder.join(&relative);
        if entry.is_dir() {
            fs::create_dir_all(&target)?;
            continue;
        }
        fs::create_dir_all(target.parent().ok_or_report()?)?;
        std::io::copy(&mut entry, &mut fs::File::create(&target)?)?;
        if is_main_plist(&relative.to_string_lossy().replace('\\', "/")) {
            app = target.parent().map(Path::to_path_buf);
        }
    }
    let app = app.ok_or_else(|| report!("the Pocket app has no Info.plist"))?;
    let path = app.join("Info.plist");
    let mut plist: plist::Dictionary = plist::from_file(&path)?;
    info(&plist)?;
    plist.insert(PASSPHRASE_KEY.into(), plist::Value::String(passphrase.into()));
    plist::to_file_binary(&path, &plist)?;
    Ok(app)
}

/// What Apple's provisioning profile in a signed app says: when the app stops opening, and
/// whether it is a free Apple Account's (seven days; "LocalProvision").
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Provision {
    /// Seconds since 1970.
    pub expires: u64,
    pub free: bool,
}

pub fn provision(app: &Path) -> Result<Provision, Report> {
    read_provision(&fs::read(app.join("embedded.mobileprovision")).context("the signed app has no provisioning profile")?)
}

fn read_provision(profile: &[u8]) -> Result<Provision, Report> {
    let plist = profile_plist(profile)?;
    let expires = plist.get("ExpirationDate").and_then(plist::Value::as_date).ok_or_report()?;
    let expires = std::time::SystemTime::from(expires).duration_since(std::time::UNIX_EPOCH)?.as_secs();
    Ok(Provision { expires, free: plist.get("LocalProvision").and_then(plist::Value::as_boolean).unwrap_or(false) })
}

/// The certificates (DER) a provisioning profile lets code be signed with.
pub fn certificates(profile: &[u8]) -> Result<Vec<Vec<u8>>, Report> {
    let plist = profile_plist(profile)?;
    let listed = plist.get("DeveloperCertificates").and_then(plist::Value::as_array).ok_or_report()?;
    Ok(listed.iter().filter_map(|c| c.as_data().map(<[u8]>::to_vec)).collect())
}

/// A profile is a plist inside a CMS signature; the plist stands in it as it is.
fn profile_plist(profile: &[u8]) -> Result<plist::Dictionary, Report> {
    let find = |needle: &[u8]| profile.windows(needle.len()).position(|w| w == needle);
    let start = find(b"<?xml").ok_or_report()?;
    let end = find(b"</plist>").ok_or_report()? + b"</plist>".len();
    if end <= start {
        bail!("the provisioning profile is malformed");
    }
    Ok(plist::from_bytes(&profile[start..end])?)
}

/// The bundle identifier the app gets when a team signs it (isideload's sign_app): each Apple
/// Account has its own, so Pocket signed with another one is another app on the device.
pub fn signed_id(app: &AppInfo, team: &str) -> String {
    format!("{}.{team}", app.bundle_id)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::io::Write;

    pub(crate) fn ipa(change: impl FnOnce(&mut plist::Dictionary), extra: &[(&str, &[u8])]) -> Vec<u8> {
        let mut plist = plist::Dictionary::new();
        for (key, value) in [
            ("CFBundleIdentifier", "com.brighteratlas.pocket"),
            ("CFBundleShortVersionString", "1.2.3"),
            ("CFBundleDisplayName", "Pocket"),
            (COMPUTER_KEY, "PC"),
        ] {
            plist.insert(key.into(), value.into());
        }
        plist.insert(FROM_STEAM_KEY.into(), true.into());
        change(&mut plist);
        let mut data = Vec::new();
        plist::to_writer_binary(&mut data, &plist).unwrap();
        let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
        let options = zip::write::SimpleFileOptions::default();
        zip.start_file("Payload/BrighterPocket.app/Info.plist", options).unwrap();
        zip.write_all(&data).unwrap();
        for (name, content) in extra {
            zip.start_file(*name, options).unwrap();
            zip.write_all(content).unwrap();
        }
        zip.finish().unwrap().into_inner()
    }

    #[test]
    fn reads_what_the_app_says() {
        let info = inspect(&ipa(|_| (), &[("Payload/BrighterPocket.app/Guest/Info.plist", b"not this one")])).unwrap();
        assert_eq!(info, AppInfo { version: "1.2.3".into(), bundle_id: "com.brighteratlas.pocket".into(), name: "Pocket".into() });
    }

    #[test]
    fn refuses_an_app_not_built_for_it() {
        assert!(
            inspect(&ipa(
                |p| {
                    p.remove(COMPUTER_KEY);
                },
                &[]
            ))
            .is_err()
        );
        assert!(
            inspect(&ipa(
                |p| {
                    p.insert(FROM_STEAM_KEY.into(), false.into());
                },
                &[]
            ))
            .is_err()
        );
        assert!(inspect(b"not a zip").is_err());
    }

    #[test]
    fn unpacks_with_the_passphrase_and_replaces_what_was_there() {
        let folder = tempfile::tempdir().unwrap();
        let work = folder.path().join("work");
        fs::create_dir_all(&work).unwrap();
        fs::write(work.join("old"), "old").unwrap();
        let secret = passphrase();
        assert_eq!(secret.len(), 48);
        assert_ne!(secret, passphrase());
        let app = unpack(&ipa(|_| (), &[("Payload/BrighterPocket.app/Frameworks/a.dylib", b"code")]), &work, &secret).unwrap();
        assert!(!work.join("old").exists());
        assert_eq!(fs::read(app.join("Frameworks/a.dylib")).unwrap(), b"code");
        let plist: plist::Dictionary = plist::from_file(app.join("Info.plist")).unwrap();
        assert_eq!(plist.get(PASSPHRASE_KEY).unwrap().as_string(), Some(secret.as_str()));
        assert_eq!(plist.get("CFBundleIdentifier").unwrap().as_string(), Some("com.brighteratlas.pocket"));
    }

    #[test]
    fn never_writes_outside_its_folder() {
        let folder = tempfile::tempdir().unwrap();
        let work = folder.path().join("work");
        assert!(unpack(&ipa(|_| (), &[("../escaped", b"no")]), &work, "x").is_err());
        assert!(!folder.path().join("escaped").exists());
    }

    #[test]
    fn reads_when_a_profile_ends() {
        let profile = |extra: &str| {
            let xml = format!(
                "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>ExpirationDate</key>\
                 <date>2026-12-30T10:00:00Z</date>{extra}</dict></plist>"
            );
            [b"\x30\x82cms".as_slice(), xml.as_bytes(), b"\x00signature"].concat()
        };
        assert_eq!(read_provision(&profile("<key>LocalProvision</key><true/>")).unwrap(), Provision { expires: 1_798_624_800, free: true });
        assert!(!read_provision(&profile("")).unwrap().free);
        assert!(read_provision(b"nothing here").is_err());
    }
}
