//! Apple's USB driver, for a PC that has none: Apple's own installer (Apple Mobile Device Support, the
//! part of iTunes that finds an iPhone or iPad), downloaded from Apple and run. It is Apple's software,
//! so it is not part of this companion. Only the one file known here is ever run, by its SHA-256;
//! Windows asks the player for permission and names Apple as its publisher.

use std::fs::File;
use std::io::{Read, Seek, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use rootcause::prelude::*;
use serde::Serialize;
use sha2::{Digest, Sha256};
use tokio::time::{Instant, sleep};

use crate::{account::CANCELLED, device, install::Work};

/// Version 19.4.0.10, signed by Apple Inc. For a newer one, take the address and the SHA-256 from
/// microsoft/winget-pkgs (manifests/a/Apple/AppleMobileDeviceSupport), and check its signature.
const INSTALLER: &str =
    "https://swcdn.apple.com/content/downloads/20/49/047-76422/qcw2a7028lr8yp4rdkrfyzkvlhi9q1gg2g/AppleMobileDeviceSupport64.msi";
const SHA256: &str = "b60533fb54e7bd81ffc52d99678a9cce04e58cb54a76281bd7b1309f20d360e9";
const BYTES: u64 = 40_308_736;
/// For the driver to answer once it is installed.
const START: Duration = Duration::from_secs(45);

/// The words of words.json's rules for it.
const NOT_INSTALLED: &str = "Apple's driver was not installed";
const NOT_RUNNING: &str = "Apple's driver is installed but not running";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Stage {
    Downloading,
    /// Apple's installer runs, and Windows asks for permission.
    Installing,
    Starting,
}
/// `fraction`: of the download, 0 to 1.
pub type Progress<'a> = &'a (dyn Fn(Stage, Option<f32>) + Send + Sync);

/// `work`: a folder of its own for the installer, removed at the end.
pub async fn install(work: &Path, progress: Progress<'_>) -> Result<(), Report> {
    let _gone = Work(work);
    let installer = download(work, progress).await.context(NOT_INSTALLED)?;
    progress(Stage::Installing, None);
    let ended = tokio::task::spawn_blocking(move || run(&installer)).await.context(NOT_INSTALLED)?.context(NOT_INSTALLED)?;
    outcome(ended)?;
    progress(Stage::Starting, None);
    let end = Instant::now() + START;
    while !device::has_driver().await {
        if Instant::now() > end {
            bail!(NOT_RUNNING);
        }
        sleep(Duration::from_secs(1)).await;
    }
    Ok(())
}

async fn download(work: &Path, progress: Progress<'_>) -> Result<PathBuf, Report> {
    progress(Stage::Downloading, Some(0.0));
    std::fs::create_dir_all(work)?;
    let path = work.join("AppleMobileDeviceSupport64.msi");
    let client = reqwest::Client::builder()
        .https_only(true)
        .connect_timeout(Duration::from_secs(20))
        .user_agent("Brighter-Pocket-Companion")
        .build()?;
    let mut answer = client.get(INSTALLER).send().await?.error_for_status()?;
    let (mut file, mut got) = (File::create(&path)?, 0);
    while let Some(part) = answer.chunk().await? {
        file.write_all(&part)?;
        got += part.len() as u64;
        if got > BYTES {
            bail!("Apple's installer is not the one this companion knows: it is larger");
        }
        progress(Stage::Downloading, Some(got as f32 / BYTES as f32));
    }
    file.sync_all()?;
    Ok(path)
}

/// Apple's installer, checked and then run to its end: its exit code. It is held open meanwhile, so that no other
/// program can put another file in its place between the two.
fn run(installer: &Path) -> Result<Option<i32>, Report> {
    let mut held = open(installer)?;
    check(&mut held, SHA256)?;
    let windows = std::env::var_os("SystemRoot").map_or_else(|| PathBuf::from(r"C:\Windows"), PathBuf::from);
    // Started as the player: Windows Installer itself asks for permission, and shows how far it is.
    let ended = std::process::Command::new(windows.join("System32").join("msiexec.exe"))
        .arg("/i")
        .arg(installer)
        .args(["/passive", "/norestart"])
        .status()?;
    Ok(ended.code())
}

fn open(path: &Path) -> std::io::Result<File> {
    let mut how = File::options();
    how.read(true);
    #[cfg(windows)]
    std::os::windows::fs::OpenOptionsExt::share_mode(&mut how, 1); // FILE_SHARE_READ: no writing, renaming or deleting
    how.open(path)
}

fn check(file: &mut File, sha256: &str) -> Result<(), Report> {
    let (mut hash, mut part) = (Sha256::new(), vec![0; 1 << 20]);
    file.rewind()?;
    loop {
        match file.read(&mut part)? {
            0 => break,
            read => hash.update(&part[..read]),
        }
    }
    let found: String = hash.finalize().iter().map(|byte| format!("{byte:02x}")).collect();
    if found != sha256 {
        bail!("Apple's installer is not the one this companion knows: its SHA-256 is {found}");
    }
    Ok(())
}

/// What Windows Installer's exit code says.
fn outcome(code: Option<i32>) -> Result<(), Report> {
    match code {
        // (3010, 1641: installed, and Windows wants a restart, which the driver may not need)
        Some(0 | 3010 | 1641) => Ok(()),
        // The player said no, to Windows' question or in the installer.
        Some(1602) => bail!(CANCELLED),
        Some(code) => bail!("{NOT_INSTALLED}: Windows Installer ended with {code}"),
        None => bail!("{NOT_INSTALLED}: Windows Installer was stopped"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Problem, Step};

    #[test]
    fn only_the_file_it_knows_is_run() {
        let folder = tempfile::tempdir().unwrap();
        let path = folder.path().join("installer");
        std::fs::write(&path, "abc").unwrap();
        let mut file = open(&path).unwrap();
        check(&mut file, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad").unwrap();
        assert!(check(&mut file, SHA256).is_err());
        assert!(run(&path).is_err(), "it was run");
        // Held open, it can't be replaced.
        #[cfg(windows)]
        assert!(std::fs::write(&path, "other").is_err());
    }

    #[test]
    fn how_the_installer_ended_is_said_in_plain_words() {
        for fine in [0, 3010, 1641] {
            outcome(Some(fine)).unwrap();
        }
        let problem = |code| Problem::of(&outcome(code).unwrap_err());
        assert!(problem(Some(1602)).cancelled);
        for failed in [Some(1603), Some(1618), Some(1633), None] {
            let problem = problem(failed);
            assert_eq!((problem.title.as_str(), problem.cancelled), ("Apple's driver didn't install", false), "{failed:?}");
            assert_eq!(problem.step, Some(Step::Computer));
        }
        assert_eq!(Problem::from_text(NOT_RUNNING).title, "Restart this PC");
        let offline = report!("error sending request for url (https://swcdn.apple.com/x)").context(NOT_INSTALLED);
        assert_eq!(Problem::of(&offline.into_dynamic()).title, "Apple couldn't be reached");
    }

    /// From Apple itself, on any system: cargo test -p pocket-setup apple_still -- --ignored
    #[tokio::test]
    #[ignore = "downloads 40 MB from Apple"]
    async fn apple_still_has_the_installer() {
        let folder = tempfile::tempdir().unwrap();
        let path = download(folder.path(), &|_, _| {}).await.unwrap();
        assert_eq!(path.metadata().unwrap().len(), BYTES);
        check(&mut open(&path).unwrap(), SHA256).unwrap();
    }

    /// Changes the PC it runs on: for CI's, which is thrown away (.github/workflows/ci.yml). POCKET_INSTALL_DRIVER=1
    /// says it may.
    #[cfg(windows)]
    #[tokio::test]
    #[ignore = "installs Apple's driver on this PC"]
    async fn a_pc_without_the_driver_gets_it() {
        assert_eq!(std::env::var("POCKET_INSTALL_DRIVER").as_deref(), Ok("1"), "this installs Apple's driver on this PC");
        assert!(!device::has_driver().await, "this PC has the driver already");
        let (folder, stages) = (tempfile::tempdir().unwrap(), std::sync::Mutex::new(vec![]));
        let work = folder.path().join("a folder with spaces");
        install(&work, &|stage, _| {
            let mut stages = stages.lock().unwrap();
            if stages.last() != Some(&stage) {
                stages.push(stage);
            }
        })
        .await
        .unwrap();
        assert_eq!(*stages.lock().unwrap(), [Stage::Downloading, Stage::Installing, Stage::Starting]);
        let found = device::list().await;
        assert!(found.driver && found.devices.is_empty());
        assert!(!work.exists(), "the installer is left behind");
        // Again, over itself: a player who chooses it twice is no worse off.
        install(&work, &|_, _| {}).await.unwrap();
    }
}
