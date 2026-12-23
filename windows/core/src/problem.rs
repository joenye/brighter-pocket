//! A failure in plain words, with what to do and where: the Windows counterpart of the Mac
//! companion's Diagnosis.swift, from the same rules (words.rs).

use rootcause::Report;
use serde::{Deserialize, Serialize};

use crate::words::{Rule, WORDS};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Step {
    Computer,
    Device,
    Account,
    Install,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Problem {
    pub title: String,
    pub advice: String,
    /// The step that puts it right, when it is another one.
    pub step: Option<Step>,
    /// What the tools said, for a report: no password or key is ever in it.
    pub detail: String,
    /// The player stopped it: nothing to show.
    pub cancelled: bool,
    /// Apple's session is over: the sign-in has to be done again.
    pub signed_out: bool,
}

/// The rules this companion does more with than show their words.
pub(crate) mod id {
    pub const BUSY: &str = "apple-busy";
    pub const OFFLINE: &str = "offline";
    pub const SIGNED_OUT: &str = "signed-out";
    pub const HELPER: &str = "sign-in-helper";
}

/// The narrow causes first: the first rule whose words are in the failure is the one. But the server that gives the
/// PC's device details (account.rs) is not Apple's, and an outage there is not Apple's or the player's: its failures
/// name it in their context, or by an address of its own. Apple's own codes say more than which request they came with.
fn rule(text: &str) -> Option<&'static Rule> {
    let lower = text.to_lowercase();
    let mut found = WORDS.problems.iter().filter(|rule| rule.says(&lower));
    let first = found.next()?;
    let outage = [id::BUSY, id::OFFLINE].contains(&first.id.as_str());
    if first.id != id::HELPER && !outage {
        return Some(first);
    }
    let helper = std::iter::once(first).chain(found).find(|rule| rule.id == id::HELPER);
    helper.filter(|_| !lower.contains("apple.com")).or(outage.then_some(first))
}

impl Problem {
    pub fn of(report: &Report) -> Self {
        // Every context with its cause, each in its own words.
        Self::from_text(&report.to_string())
    }

    pub fn from_text(text: &str) -> Self {
        let cancelled = [crate::account::CANCELLED, "No 2FA code provided", "No 2FA method selected"].iter().any(|s| text.contains(s));
        let rule = rule(text);
        let (title, advice) = rule.map_or(
            ("That didn't work", "Try again. If it happens again, copy the details below and ask in the Brighter Atlas Discord."),
            |rule| (&rule.title, &rule.advice),
        );
        Self {
            title: title.into(),
            advice: advice.into(),
            step: rule.and_then(|rule| rule.step),
            detail: text.trim().to_owned(),
            cancelled,
            signed_out: rule.is_some_and(|rule| rule.id == id::SIGNED_OUT),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use idevice::IdeviceError;
    use isideload::SideloadError;
    use rootcause::prelude::*;

    fn title(report: Report) -> String {
        Problem::of(&report).title
    }

    #[test]
    fn names_the_cause_under_the_contexts_put_on_it() {
        let wrap = |e: SideloadError| report!(e).context("Failed to log in to Apple ID").context("outer").into_dynamic();
        assert_eq!(title(wrap(SideloadError::AuthWithMessage(-20209, "locked".into()))), "Your Apple Account is locked");
        assert_eq!(title(wrap(SideloadError::AuthWithMessage(-22406, "x".into()))), "That password isn't right");
        assert_eq!(title(wrap(SideloadError::AuthWithMessage(-80045, "x".into()))), "Apple didn't accept the sign-in from this PC");
        assert_eq!(title(wrap(SideloadError::DeveloperError(1102, "x".into()))), "This Apple Account can't sign apps");
        assert_eq!(title(wrap(SideloadError::IdeviceError(IdeviceError::DeviceLocked))), "Your iPhone or iPad is locked");
        assert_eq!(title(wrap(SideloadError::IdeviceError(IdeviceError::DeviceNotFound))), "Your iPhone or iPad isn't connected");
    }

    #[test]
    fn an_outage_is_blamed_on_the_server_that_has_it() {
        let titles = |text: &str| Problem::from_text(text).title;
        let helper = "The sign-in helper server isn't answering";
        let get = "Failed to get anisette data for login: ";
        assert_eq!(
            titles(&format!("{get}HTTP status server error (502 Bad Gateway) for url (https://ani.example/v3/get_headers)")),
            helper
        );
        assert_eq!(titles(&format!("{get}error sending request for url (https://ani.example/v3/client_info)")), helper);
        assert_eq!(titles("Failed to get anisette client info: expected value at line 1"), helper);
        assert_eq!(
            titles(&format!("{get}HTTP status server error (503 Service Temporarily Unavailable) for url (https://gsa.apple.com/x)")),
            "Apple's sign-in server is busy"
        );
        assert_eq!(titles(&format!("{get}auth error -45061")), "Apple didn't accept the sign-in from this PC");
        assert_eq!(titles("error sending request for url (https://developerservices2.apple.com/x)"), "Apple couldn't be reached");
        assert!(Problem::from_text("Your session has expired. Please log in.").signed_out);
        assert!(!Problem::from_text(helper).signed_out);
    }

    #[test]
    fn stopping_is_not_a_failure_and_the_unknown_keeps_its_words() {
        assert!(Problem::from_text(crate::account::CANCELLED).cancelled);
        assert!(Problem::from_text("No 2FA code provided, aborting").cancelled);
        let unknown = Problem::from_text("  something new  ");
        assert!(!unknown.cancelled);
        assert_eq!((unknown.title.as_str(), unknown.detail.as_str()), ("That didn't work", "something new"));
    }
}
