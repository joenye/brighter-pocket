//! A failure in plain words, with what to do and where: the Windows counterpart of the Mac
//! companion's Diagnosis.swift, in the same voice.

use rootcause::Report;
use serde::Serialize;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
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

struct Rule {
    says: &'static [&'static str],
    title: &'static str,
    advice: &'static str,
    step: Option<Step>,
}

const BUSY: &str = "Apple's sign-in server is busy";
const OFFLINE: &str = "Apple couldn't be reached";
const SIGNED_OUT: &str = "You've been signed out of your Apple Account";

/// The server that gives the PC's device details (account.rs) is not Apple's: an outage there is
/// not Apple's or the player's. Its failures name it in their context, or by an address of its own.
const HELPER: Rule = Rule {
    says: &["Failed to get anisette", "anisette provisioning"],
    title: "The sign-in helper server isn't answering",
    advice: "It supplies the device details Apple asks for, and isn't run by Apple or Brighter Pocket. Your account is fine. Try again later, \
             or type another server's address under Advanced.",
    step: Some(Step::Account),
};

/// The narrow causes first: the first rule whose words are in the failure is the one.
const RULES: &[Rule] = &[
    Rule {
        says: &["-20209"],
        title: "Your Apple Account is locked",
        advice: "Apple locks an account after several failed sign-ins. Unlock it at iforgot.apple.com, then try again.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["-22406", "-20101"],
        title: "That password isn't right",
        advice: "Check your Apple Account's email and password, then sign in again.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["-20970"],
        title: "That email isn't an Apple Account",
        advice: "Check the email, then sign in again. You can make a free account at account.apple.com.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["Developer error 1102"],
        title: "This Apple Account can't sign apps",
        advice: "Apple doesn't let a child's account sign apps. Use an adult's Apple Account; it doesn't have to be the one on the phone.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["Program License Agreement", "license agreement"],
        title: "Apple needs you to accept an agreement",
        advice: "Sign in at developer.apple.com/account and accept the agreement it shows, then try again.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["Developer error 7460", "Maximum number of certificates"],
        title: "Apple allows no more certificates on this account",
        advice: "Try again and choose an old certificate to replace. Apps signed with it stop opening until they are signed again.",
        step: None,
    },
    Rule {
        says: &["maximum number of installed apps", "maximum number of apps for free development profiles"],
        title: "Your free Apple Account has 3 apps already",
        advice: "A free Apple Account can have only 3 apps on a phone at once. Delete one you don't need from your iPhone or iPad, then try again.",
        step: None,
    },
    Rule {
        says: &["Not enough available app IDs", "maximum number of App IDs", "App ID limit"],
        title: "Apple's weekly limit for new apps is reached",
        advice: "A free Apple Account can register 10 new apps a week. Wait a few days, then try again. Apps you already have keep working.",
        step: None,
    },
    // Apple turning the companion's sign-in away, not the player's account (docs/windows.md).
    Rule {
        says: &["-80045", "-29004", "-45061", "-22410", "-20751", "anisette resync", "provide data for resync", "after 15 attempts"],
        title: "Apple didn't accept the sign-in from this PC",
        advice: "Your account is fine. Choose Start Fresh under Advanced and sign in again; it can take a few tries. If it keeps happening, \
                 Apple may have changed something: look for a new version of this companion.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["502 Bad Gateway", "503 Service", "504 Gateway"],
        title: BUSY,
        advice: "Your password wasn't refused. Wait a few minutes, then sign in again.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["address must start with https://"],
        title: "That server address won't work",
        advice: "The anisette server's address, under Advanced, has to start with https://.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["has no developer team"],
        title: "This Apple Account isn't set up to sign apps yet",
        advice: "Sign in with it once at developer.apple.com/account and accept the agreement it shows. That's free. Then sign in here again.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["no certificate of this account can be replaced"],
        title: "This account has no room for Pocket's certificate",
        advice: "Apple allows only a few, and the ones it has can't be removed from here. Use another Apple Account: a new free one works.",
        step: Some(Step::Account),
    },
    Rule {
        says: &[
            "Reached max attempts to request certificate",
            "Failed to list development certificates",
            "signing certificate could not be read back",
            "does not have the signing certificate",
        ],
        title: "Apple didn't answer",
        advice: "Pocket's certificate didn't arrive. Check that this PC is online, wait a minute, then try again.",
        step: None,
    },
    Rule {
        says: &["SMS 2FA request failed"],
        title: "Apple didn't text you a code",
        advice: "Try again and use the code shown on your iPhone or iPad instead. If Advanced Data Protection is on in its iCloud settings, \
                 it can get in the way.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["session has expired", "Developer error 1100"],
        title: SIGNED_OUT,
        advice: "Sign in again, then try once more.",
        step: Some(Step::Account),
    },
    Rule {
        says: &["Developer mode is not enabled", "Developer Mode"],
        title: "Developer Mode is off",
        advice: "Turn on Developer Mode on your iPhone or iPad (the iPhone or iPad step shows how), then try again.",
        step: Some(Step::Device),
    },
    Rule {
        says: &["device locked", "device is locked", "DeviceLocked", "PasswordProtected"],
        title: "Your iPhone or iPad is locked",
        advice: "Unlock it and keep it unlocked until this step finishes, then try again.",
        step: None,
    },
    Rule {
        says: &["user denied pairing trust"],
        title: "Your iPhone or iPad doesn't trust this PC",
        advice: "Unplug it and plug it in again, then tap Trust when it asks.",
        step: Some(Step::Device),
    },
    Rule {
        says: &["Apple's driver does not answer"],
        title: "Windows can't talk to iPhones and iPads yet",
        advice: "Install the Apple Devices app (the This PC step shows how), then try again.",
        step: Some(Step::Computer),
    },
    Rule {
        says: &["not enough space", "NotEnoughSpace", "insufficient space", "No space left"],
        title: "Not enough storage",
        advice: "Free up space on your iPhone or iPad, or on this PC, then try again.",
        step: None,
    },
    Rule {
        says: &[
            "the device is not connected",
            "device not found",
            "device socket io failed",
            "no established connection",
            "device refused connection",
            "Operation Timeout",
        ],
        title: "The connection to your iPhone or iPad dropped",
        advice: "Use a cable, keep it unlocked and awake, then try again.",
        step: Some(Step::Device),
    },
    Rule {
        says: &[crate::limit::STALLED],
        title: "That took too long",
        advice: "Nothing happened for a few minutes. Check that this PC is online and your iPhone or iPad is connected and unlocked, then try again.",
        step: None,
    },
    Rule {
        says: &["error sending request", "dns error", "client error (Connect)", "tcp connect error"],
        title: OFFLINE,
        advice: "Check that this PC is online, then try again. A VPN or firewall can get in the way.",
        step: None,
    },
];

impl Problem {
    pub fn of(report: &Report) -> Self {
        // Every context with its cause, each in its own words.
        Self::from_text(&report.to_string())
    }

    pub fn from_text(text: &str) -> Self {
        let cancelled = [crate::account::CANCELLED, "No 2FA code provided", "No 2FA method selected"].iter().any(|s| text.contains(s));
        let lower = text.to_lowercase();
        let says = |rule: &Rule| rule.says.iter().any(|says| lower.contains(&says.to_lowercase()));
        let rule = RULES.iter().find(|rule| says(rule));
        // Apple's own codes say more than which request they came with.
        let rule = if says(&HELPER) && !lower.contains("apple.com") && rule.is_none_or(|r| r.title == BUSY || r.title == OFFLINE) {
            Some(&HELPER)
        } else {
            rule
        };
        let (title, advice, step) = match rule {
            Some(rule) => (rule.title, rule.advice, rule.step),
            None => {
                ("That didn't work", "Try again. If it happens again, copy the details below and ask in the Brighter Atlas Discord.", None)
            }
        };
        Self {
            title: title.into(),
            advice: advice.into(),
            step,
            detail: text.trim().to_owned(),
            cancelled,
            signed_out: title == SIGNED_OUT,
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
        assert_eq!(title(wrap(SideloadError::IdeviceError(IdeviceError::DeviceNotFound))), "The connection to your iPhone or iPad dropped");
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
            BUSY
        );
        assert_eq!(titles(&format!("{get}auth error -45061")), "Apple didn't accept the sign-in from this PC");
        assert_eq!(titles("error sending request for url (https://developerservices2.apple.com/x)"), OFFLINE);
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

    #[test]
    fn says_nothing_with_a_dash_the_project_does_not_use() {
        for rule in RULES.iter().chain([&HELPER]) {
            assert!(!rule.title.contains(['\u{2013}', '\u{2014}']) && !rule.advice.contains(['\u{2013}', '\u{2014}']));
            assert!(!rule.advice.contains("  "), "{}", rule.advice);
        }
    }
}
