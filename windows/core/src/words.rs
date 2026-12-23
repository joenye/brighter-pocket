//! What both companions say, and when (pocket/companion/words.json): the ways a setup fails in plain words, what is left
//! to do on the phone, and how early Pocket is renewed. The Mac's reads the same file (App/Core/Words.swift).

use std::sync::LazyLock;

use serde::{Deserialize, Serialize};

use crate::problem::Step;

/// This companion's computer, as the file names it.
const COMPUTER: &str = "PC";

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Words {
    pub renew_within_days: u64,
    pub on_the_phone: Vec<PhoneStep>,
    pub problems: Vec<Rule>,
}

/// Something to do on the phone after an install; `when`: only then. Bold is between two pairs of asterisks.
#[derive(Clone, Serialize, Deserialize)]
pub struct PhoneStep {
    pub when: Option<String>,
    pub text: String,
}

/// A failure told by the words in it.
#[derive(Deserialize)]
pub struct Rule {
    pub id: String,
    /// Only this companion's.
    on: Option<String>,
    says: Vec<String>,
    pub title: String,
    pub advice: String,
    pub step: Option<Step>,
}

impl Rule {
    /// Whether the failure's text, in lower case, has one of the rule's.
    pub fn says(&self, lower: &str) -> bool {
        self.says.iter().any(|says| lower.contains(&says.to_lowercase()))
    }
}

pub static WORDS: LazyLock<Words> = LazyLock::new(|| {
    let mut words: Words =
        serde_json::from_str(include_str!("../../../pocket/companion/words.json")).expect("pocket/companion/words.json as it should be");
    words.problems.retain(|rule| rule.on.as_deref().is_none_or(|on| on == COMPUTER));
    for rule in &mut words.problems {
        rule.advice = rule.advice.replace("{computer}", COMPUTER);
    }
    words
});

#[cfg(test)]
mod tests {
    use super::*;
    use crate::problem::{Problem, id};

    #[test]
    fn the_file_has_what_this_companion_relies_on() {
        let ids: Vec<&str> = WORDS.problems.iter().map(|rule| rule.id.as_str()).collect();
        for id in [id::BUSY, id::OFFLINE, id::SIGNED_OUT, id::HELPER] {
            assert_eq!(ids.iter().filter(|have| **have == id).count(), 1, "{id}");
        }
        assert_eq!(Problem::from_text(crate::limit::STALLED).title, "That took too long");
        assert!(WORDS.renew_within_days > 0);
        assert!(WORDS.on_the_phone.iter().any(|step| step.when.is_none()));
        for step in &WORDS.on_the_phone {
            assert!(step.when.as_deref().is_none_or(|when| ["free", "developerModeOff"].contains(&when)));
            assert_eq!(step.text.matches("**").count() % 2, 0, "{}", step.text);
        }
    }

    #[test]
    fn it_is_written_as_the_project_writes() {
        let texts =
            WORDS.problems.iter().flat_map(|rule| [&rule.title, &rule.advice]).chain(WORDS.on_the_phone.iter().map(|step| &step.text));
        for text in texts {
            assert!(!text.contains(['\u{2013}', '\u{2014}', '\u{2019}', '{']) && !text.contains("  "), "{text}");
        }
        assert!(!WORDS.problems.iter().any(|rule| rule.advice.contains("Mac") || rule.advice.contains("Xcode")), "the other companion's");
    }
}
