//! What the companion remembers between runs, in one JSON file: the devices Pocket is on, when it
//! stops opening there, and the Apple Account's name for the sign-in form. Nothing secret: the
//! signing key and Apple's device identity are in Windows Credential Manager.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::{fs, io};

use serde::{Deserialize, Serialize};

const DAY: u64 = 86_400;
/// As the app itself warns: two days before.
pub const RENEW_WITHIN: u64 = 2 * DAY;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct Installed {
    pub device_name: String,
    pub version: String,
    pub bundle_id: String,
    /// Seconds since 1970.
    pub installed: u64,
    pub expires: u64,
    pub free: bool,
}

/// A device lists an app it has just been given only after a moment.
const SETTLED: u64 = 5 * 60;

impl Installed {
    /// `there`: what the device says of the app (device::has_app). Deleted on it, there is nothing to renew.
    pub fn is_gone(&self, there: Option<bool>, now: u64) -> bool {
        there == Some(false) && now >= self.installed + SETTLED
    }
    pub fn renewal_due(&self, now: u64) -> bool {
        self.expires <= now + RENEW_WITHIN
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", default)]
pub struct Record {
    pub email: Option<String>,
    /// The team last chosen, when the account has several.
    pub team: Option<String>,
    /// By the device's UDID.
    pub installed: BTreeMap<String, Installed>,
}

pub struct RecordFile {
    path: PathBuf,
}

impl RecordFile {
    pub fn new(folder: &Path) -> Self {
        Self { path: folder.join("companion.json") }
    }
    /// A missing or damaged file is a new one: nothing in it cannot be made again.
    pub fn read(&self) -> Record {
        fs::read(&self.path).ok().and_then(|data| serde_json::from_slice(&data).ok()).unwrap_or_default()
    }
    pub fn change(&self, change: impl FnOnce(&mut Record)) -> io::Result<Record> {
        let mut record = self.read();
        change(&mut record);
        if let Some(folder) = self.path.parent() {
            fs::create_dir_all(folder)?;
        }
        let next = self.path.with_extension("json.new");
        fs::write(&next, serde_json::to_vec_pretty(&record)?)?;
        fs::rename(&next, &self.path)?;
        Ok(record)
    }
}

pub fn now() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_what_it_is_told_and_survives_damage() {
        let folder = tempfile::tempdir().unwrap();
        let file = RecordFile::new(&folder.path().join("made on demand"));
        assert_eq!(file.read(), Record::default());
        file.change(|r| r.email = Some("a@example.com".into())).unwrap();
        let installed = Installed {
            device_name: "Phone".into(),
            version: "1.0.0".into(),
            bundle_id: "b".into(),
            installed: 1,
            expires: 10 * DAY,
            free: true,
        };
        file.change(|r| {
            r.installed.insert("udid".into(), installed.clone());
        })
        .unwrap();
        let read = file.read();
        assert_eq!(read.email.as_deref(), Some("a@example.com"));
        assert_eq!(read.installed["udid"], installed);
        fs::write(&file.path, "{").unwrap();
        assert_eq!(file.read(), Record::default());
    }

    #[test]
    fn only_a_device_that_says_so_has_lost_pocket() {
        let installed = Installed {
            device_name: String::new(),
            version: String::new(),
            bundle_id: String::new(),
            installed: DAY,
            expires: 8 * DAY,
            free: true,
        };
        assert!(installed.is_gone(Some(false), 2 * DAY));
        assert!(!installed.is_gone(Some(true), 2 * DAY));
        assert!(!installed.is_gone(None, 2 * DAY), "it did not answer");
        assert!(!installed.is_gone(Some(false), DAY + 60), "just installed");
    }

    #[test]
    fn renewal_is_due_two_days_before() {
        let installed = |expires| Installed {
            device_name: String::new(),
            version: String::new(),
            bundle_id: String::new(),
            installed: 0,
            expires,
            free: true,
        };
        assert!(!installed(5 * DAY).renewal_due(2 * DAY));
        assert!(installed(5 * DAY).renewal_due(3 * DAY));
        assert!(installed(5 * DAY).renewal_due(6 * DAY));
    }
}
