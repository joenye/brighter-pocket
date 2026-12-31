//! The player's Apple Account: signing in, as Xcode does, through isideload. The password goes to
//! Apple only (the SRP exchange never sends it, even there) and is not kept.
//!
//! Apple also asks every sign-in for "anisette" data naming the device it comes from. A PC makes
//! none, so isideload gets it from an anisette server (ANISETTE_SERVER), which sees neither the
//! account nor the password. docs/windows.md says what that means and when it stops working.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use futures::future::BoxFuture;
use isideload::anisette::remote_v3::{ANISETTE_STATE_KEY, RemoteV3AnisetteProvider};
use isideload::auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse};
use isideload::dev::certificates::DevelopmentCertificate;
use isideload::dev::developer_session::DeveloperSession;
use isideload::dev::teams::{DeveloperTeam, TeamsApi};
use isideload::sideload::SideloaderBuilder;
use isideload::sideload::builder::{ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior};
use isideload::sideload::sideloader::Sideloader;
use isideload::util::callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox};
use isideload::util::storage::SideloadingStorage;
use rootcause::prelude::*;
use serde::{Deserialize, Serialize};

pub const ANISETTE_SERVER: &str = isideload::anisette::remote_v3::DEFAULT_ANISETTE_V3_URL;

/// How often one sign-in is begun again by itself, and how long it waits first (longer each time).
/// Apple turns about half of all new device identities away (-29004) and goes on refusing those it
/// has, and for whole days its server answers half of what it is asked with "busy" (502, 503, 504):
/// seen in December 2026, when a sign-in begun once more often failed than not.
const TRIES: u32 = 8;
const WAIT: std::time::Duration = std::time::Duration::from_millis(1500);
/// How often the password's proof may be sent in one sign-in: a wrong one sent again and again
/// locks an Apple Account.
const PROOFS: u32 = 2;

/// What only the player can answer while the work goes on.
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Question {
    /// Apple's six-digit code. `choose`: the last way failed, so pick one (a text, or the
    /// devices) before there is a code to type.
    #[serde(rename_all = "camelCase")]
    Code {
        problem: Option<String>,
        by_text: bool,
        choose: bool,
        numbers: Vec<Number>,
    },
    Team {
        teams: Vec<Team>,
    },
    /// Apple allows no more certificates: which of these may go. Apps signed with one that goes
    /// stop opening until they are signed again.
    Certificates {
        certificates: Vec<Certificate>,
    },
}
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct Number {
    pub id: u32,
    pub ending: String,
}
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct Team {
    pub id: String,
    pub name: String,
}
#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct Certificate {
    pub serial: String,
    pub name: String,
    pub computer: String,
}

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
#[serde(tag = "kind", content = "value", rename_all = "camelCase")]
pub enum Answer {
    Code(String),
    /// Text the code to this number instead.
    Text(u32),
    /// Show the code on the account's devices instead.
    Devices,
    Resend,
    Team(String),
    Certificates(Vec<String>),
    Cancel,
}

pub type Ask = Arc<dyn Fn(Question) -> BoxFuture<'static, Answer> + Send + Sync>;

/// For Apple to say whether a sign-in still holds.
const LOOK: std::time::Duration = std::time::Duration::from_secs(20);

/// Said by a sign-in or install the player stopped (problem.rs shows nothing for it).
pub const CANCELLED: &str = "cancelled by the player";

pub struct Session {
    pub(crate) sideloader: Sideloader<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>,
    pub(crate) team: DeveloperTeam,
    pub email: String,
    /// Apple has a certificate of this companion's: none of the player's is asked for.
    has_certificate: Arc<AtomicBool>,
}

impl Session {
    pub fn team_id(&self) -> &str {
        &self.team.team_id
    }
    pub fn team_name(&self) -> String {
        name_of(&self.team)
    }
    /// Whether Apple still takes this sign-in. Only its own word ends it: a server that is busy or
    /// out of reach says nothing about it.
    pub async fn holds(&mut self) -> bool {
        match tokio::time::timeout(LOOK, self.sideloader.get_dev_session().list_teams()).await {
            Ok(Err(error)) => !crate::Problem::of(&error).signed_out,
            Ok(Ok(_)) | Err(_) => true,
        }
    }
    pub(crate) fn expects_certificate(&self, has: bool) {
        self.has_certificate.store(has, Ordering::Relaxed);
    }
}

pub(crate) fn storage() -> Box<dyn SideloadingStorage> {
    #[cfg(all(windows, not(test)))]
    return Box::new(isideload::util::keyring_storage::KeyringStorage::new(crate::NAME.into()));
    #[cfg(any(not(windows), test))]
    return Box::new(memory::Shared);
}

/// Tests, and development builds elsewhere than Windows, keep nothing.
#[cfg(any(not(windows), test))]
mod memory {
    use super::*;
    use isideload::util::storage::InMemoryStorage;
    use std::sync::LazyLock;

    static KEPT: LazyLock<InMemoryStorage> = LazyLock::new(InMemoryStorage::new);
    pub struct Shared;
    impl SideloadingStorage for Shared {
        fn store(&self, key: &str, value: &str) -> Result<(), Report> {
            KEPT.store(key, value)
        }
        fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
            KEPT.retrieve(key)
        }
        fn delete(&self, key: &str) -> Result<bool, Report> {
            KEPT.delete(key)
        }
    }
}

/// Forgets the device identity Apple knows this PC by, so the next sign-in makes a new one: what
/// helps when Apple refuses every sign-in from it.
pub fn forget_device_identity() -> Result<(), Report> {
    storage().delete(ANISETTE_STATE_KEY)?;
    Ok(())
}

/// What a failed sign-in allows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Again {
    /// Apple refuses this device identity: only another one can work.
    NewIdentity,
    /// Apple's server was busy before it was shown any proof of the password.
    Free,
    /// It was busy with the proof, which may have counted.
    Proof,
    /// Try no more: refused, or another try would send the player another code.
    No,
}

/// `asked`: a code was asked for. Then only the sign-in after a right code is begun again: Apple
/// knows the device by then and asks for none.
fn again(failure: &str, asked: bool) -> Again {
    let says = |text: &str| failure.contains(text);
    let busy = busy(failure);
    if asked && !(busy && says("Failed to login again")) {
        Again::No
    } else if says("-29004") {
        Again::NewIdentity
    } else if !busy {
        Again::No
    } else if says("proof login request") {
        Again::Proof
    } else {
        Again::Free
    }
}

/// Whether Apple's server was busy, not the account refused (a wrong password is a 200).
fn busy(failure: &str) -> bool {
    ["502 Bad Gateway", "503 Service", "504 Gateway"].iter().any(|status| failure.contains(status))
}

async fn log_in(email: &str, password: &str, server: &str, ask: &Ask) -> Result<AppleAccount, Report> {
    let asked = Arc::new(AtomicBool::new(false));
    let (mut tries, mut proofs) = (0, 0);
    loop {
        tries += 1;
        let (codes, code_asked) = (ask.clone(), asked.clone());
        let provider = RemoteV3AnisetteProvider::default_provider()?.set_storage(storage()).set_url(server);
        let login = AppleAccount::builder(email)
            .anisette_provider(provider)
            .login(password, move |request: TwoFactorCallbackParams| {
                let codes = codes.clone();
                code_asked.store(true, Ordering::Relaxed);
                async move { Ok(code_answer(codes(code_question(request)).await)) }
            })
            .await;
        let error = match login {
            Ok(account) => return Ok(account),
            Err(error) => error,
        };
        let next = again(&error.to_string(), asked.load(Ordering::Relaxed));
        proofs += u32::from(next == Again::Proof);
        if next == Again::No || tries >= TRIES || proofs >= PROOFS {
            return Err(error);
        }
        tracing::info!("Apple did not take the sign-in; trying again ({next:?}, {tries})");
        if next == Again::NewIdentity {
            forget_device_identity()?;
        }
        tokio::time::sleep(WAIT * tries.min(4)).await;
    }
}

/// How often a busy server cut short what is asked with a signed-in account, which sends no password.
#[derive(Default)]
struct Patience(u32);

impl Patience {
    /// Waits, when `failure` is a busy server's; else gives it back.
    async fn wait(&mut self, failure: Report) -> Result<(), Report> {
        self.0 += 1;
        if self.0 >= TRIES || !busy(&failure.to_string()) {
            return Err(failure);
        }
        tokio::time::sleep(WAIT * self.0.min(4)).await;
        Ok(())
    }
}

/// `team`: the one chosen last time, used again when the account still has it. `server`: the
/// anisette server, ANISETTE_SERVER unless the player names another.
pub async fn sign_in(email: &str, password: &str, team: Option<&str>, server: Option<&str>, ask: Ask) -> Result<Session, Report> {
    let email = email.trim().to_lowercase();
    let server = server.map(str::trim).filter(|s| !s.is_empty()).unwrap_or(ANISETTE_SERVER);
    if !server.starts_with("https://") {
        bail!("the anisette server's address must start with https://");
    }
    let mut account = log_in(&email, password, server, &ask).await?;
    let mut patience = Patience::default();
    let mut developer = loop {
        match DeveloperSession::from_account(&mut account).await {
            Ok(developer) => break developer,
            Err(error) => patience.wait(error).await?,
        }
    };
    let teams = loop {
        match developer.list_teams().await {
            Ok(teams) => break teams,
            Err(error) => patience.wait(error).await?,
        }
    };
    let team = choose_team(teams, team, &ask).await?;
    let has_certificate = Arc::new(AtomicBool::new(false));
    let has = has_certificate.clone();
    let certificates: MaxCertsCallbackBox = Box::new(move |existing: Vec<DevelopmentCertificate>| {
        let (ask, has) = (ask.clone(), has.load(Ordering::Relaxed));
        Box::pin(async move { choose_certificate(&existing, has, &ask).await.map(Some) })
    });
    let sideloader = SideloaderBuilder::new(developer, email.clone())
        .machine_name(crate::NAME.into())
        .storage(storage())
        .extensions_behavior(ExtensionsBehaviorSelection::Fixed(ExtensionsBehavior::ReuseMain))
        .max_certs_behavior(MaxCertsBehavior::Prompt(certificates))
        .build();
    Ok(Session { sideloader, team, email, has_certificate })
}

fn code_question(request: TwoFactorCallbackParams) -> Question {
    Question::Code {
        problem: request.last_error,
        by_text: request.sms,
        choose: request.unknown,
        numbers: request.numbers.into_iter().map(|n| Number { id: n.id, ending: n.last_two_digits }).collect(),
    }
}
fn code_answer(answer: Answer) -> TwoFactorCallbackResponse {
    match answer {
        Answer::Code(code) => TwoFactorCallbackResponse::SubmitCode(code.chars().filter(char::is_ascii_digit).collect()),
        Answer::Text(id) => TwoFactorCallbackResponse::SendSms(id),
        Answer::Devices => TwoFactorCallbackResponse::SendToDevices,
        Answer::Resend => TwoFactorCallbackResponse::ResendCode,
        _ => TwoFactorCallbackResponse::Abort,
    }
}

fn name_of(team: &DeveloperTeam) -> String {
    team.name.clone().filter(|n| !n.is_empty()).unwrap_or_else(|| team.team_id.clone())
}
async fn choose_team(teams: Vec<DeveloperTeam>, last: Option<&str>, ask: &Ask) -> Result<DeveloperTeam, Report> {
    if let Some(kept) = teams.iter().find(|t| Some(t.team_id.as_str()) == last) {
        return Ok(kept.clone());
    }
    let chosen = match teams.as_slice() {
        [] => bail!("this Apple Account has no developer team"),
        [only] => return Ok(only.clone()),
        several => {
            let teams = several.iter().map(|t| Team { id: t.team_id.clone(), name: name_of(t) }).collect();
            match ask(Question::Team { teams }).await {
                Answer::Team(id) => id,
                _ => bail!(CANCELLED),
            }
        }
    };
    teams.into_iter().find(|t| t.team_id == chosen).ok_or_else(|| report!("no team {chosen} in this Apple Account"))
}

/// Which certificate goes, when Apple allows no more. Never while ours is among them (`has`):
/// Apple's list then only failed to come when the signing asked for it, and trying again finds it.
async fn choose_certificate(existing: &[DevelopmentCertificate], has: bool, ask: &Ask) -> Result<Vec<String>, Report> {
    if has {
        bail!("Failed to list development certificates while signing");
    }
    let certificates = replaceable(existing);
    if certificates.is_empty() {
        bail!("no certificate of this account can be replaced");
    }
    match ask(Question::Certificates { certificates }).await {
        Answer::Certificates(chosen) if !chosen.is_empty() => Ok(chosen),
        _ => bail!(CANCELLED),
    }
}
fn replaceable(existing: &[DevelopmentCertificate]) -> Vec<Certificate> {
    existing
        .iter()
        .filter_map(|c| {
            Some(Certificate {
                serial: c.serial_number.clone()?,
                name: c.name.clone().unwrap_or_else(|| "A certificate".into()),
                computer: c.machine_name.clone().unwrap_or_default(),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use isideload::anisette::AnisetteClientInfo;
    use isideload::auth::grandslam::GrandSlam;

    fn team(id: &str) -> DeveloperTeam {
        DeveloperTeam { name: Some(format!("Team {id}")), team_id: id.into(), r#type: None, status: None }
    }
    fn answers(answer: Answer) -> Ask {
        Arc::new(move |_| {
            let answer = answer.clone();
            Box::pin(async move { answer })
        })
    }

    #[tokio::test]
    async fn the_team_is_asked_for_only_when_there_is_a_choice() {
        let never: Ask = Arc::new(|_| panic!("asked"));
        assert_eq!(choose_team(vec![team("A")], None, &never).await.unwrap().team_id, "A");
        assert_eq!(choose_team(vec![team("A"), team("B")], Some("B"), &never).await.unwrap().team_id, "B");
        assert!(choose_team(vec![], None, &never).await.is_err());
        let both = || vec![team("A"), team("B")];
        assert_eq!(choose_team(both(), Some("gone"), &answers(Answer::Team("B".into()))).await.unwrap().team_id, "B");
        assert!(choose_team(both(), None, &answers(Answer::Cancel)).await.is_err());
        assert!(choose_team(both(), None, &answers(Answer::Team("C".into()))).await.is_err());
    }

    #[test]
    fn a_sign_in_begins_again_only_where_that_can_help_and_costs_nothing() {
        let busy = "HTTP status server error (503 Service Temporarily Unavailable)";
        let says = |text: &str, asked| again(&format!("Failed to log in to Apple ID: {text}"), asked);
        assert_eq!(says("GrandSlam error during initial login request: Auth error -29004: x", false), Again::NewIdentity);
        assert_eq!(says(&format!("Failed to send initial login request: {busy}"), false), Again::Free);
        assert_eq!(says(&format!("Failed to get anisette data for login: {busy}"), false), Again::Free);
        assert_eq!(says(&format!("Failed to send proof login request: {busy}"), false), Again::Proof);
        // A wrong password or account, and anything new: once.
        for refused in ["Auth error -22406: x", "Auth error -20970: x", "Auth error -20209: x", "something new"] {
            assert_eq!(says(refused, false), Again::No, "{refused}");
        }
        // After a code was asked for, only what comes after the right one.
        assert_eq!(says(&format!("Failed to complete trusted device 2FA: {busy}"), true), Again::No);
        assert_eq!(says("Auth error -29004: x", true), Again::No);
        assert_eq!(again(&format!("Failed to login again: Failed to send initial login request: {busy}"), true), Again::Free);
        assert_eq!(again(&format!("Failed to login again: Failed to send proof login request: {busy}"), true), Again::Proof);
    }

    #[tokio::test(start_paused = true)]
    async fn a_busy_server_is_waited_for_a_while_and_a_refusal_is_not() {
        let mut patience = Patience::default();
        for _ in 1..TRIES {
            assert!(patience.wait(report!("502 Bad Gateway").into_dynamic()).await.is_ok());
        }
        assert!(patience.wait(report!("502 Bad Gateway").into_dynamic()).await.is_err());
        assert!(Patience::default().wait(report!("Developer error 1102").into_dynamic()).await.is_err());
    }

    /// The app runs it on any thread; without this, only the app's own build says when it can't.
    #[test]
    fn a_sign_in_can_move_between_threads() {
        fn movable(_: impl Send) {}
        movable(sign_in("", "", None, None, Arc::new(|_| panic!("asked"))));
    }

    /// Against Apple and the anisette server, with a new address that is nobody's: both answer, and
    /// what Apple refuses is the account, not this companion. By hand, before a release:
    /// cargo test -p pocket-setup apple_refuses -- --ignored --nocapture
    #[cfg(windows)]
    #[tokio::test]
    #[ignore = "uses the network"]
    async fn apple_refuses_the_account_not_the_companion() {
        crate::init();
        let never: Ask = Arc::new(|_| panic!("asked"));
        let nobody = format!("{}@icloud.com", uuid::Uuid::new_v4().simple());
        let error = sign_in(&nobody, "not a password", None, None, never).await.err().unwrap();
        let problem = crate::Problem::of(&error);
        println!("{}: {}", problem.title, problem.detail);
        assert_eq!(problem.title, "Apple didn't accept that email");
    }

    /// Since 25 December 2026 Apple answers a sign-in that does not with -20970, whatever the account.
    #[test]
    fn a_sign_in_names_its_app_to_apple() {
        let mac = AnisetteClientInfo { client_info: "a Mac".into(), user_agent: "akd".into() };
        let headers = GrandSlam::base_headers(&mac, false).unwrap();
        for (name, value) in [
            ("X-Apple-Client-App-Name", "Xcode"),
            ("X-Apple-I-Client-Bundle-Id", "com.apple.dt.Xcode"),
            ("X-Apple-I-SRL-NO", "C02000000000"),
        ] {
            assert_eq!(headers.get(name).map(|v| v.to_str().unwrap()), Some(value), "{name}");
        }
    }

    #[test]
    fn a_code_is_its_digits_and_anything_unexpected_stops() {
        assert!(matches!(code_answer(Answer::Code(" 123 456 ".into())), TwoFactorCallbackResponse::SubmitCode(c) if c == "123456"));
        assert!(matches!(code_answer(Answer::Cancel), TwoFactorCallbackResponse::Abort));
        assert!(matches!(code_answer(Answer::Team("A".into())), TwoFactorCallbackResponse::Abort));
    }

    #[tokio::test]
    async fn no_certificate_goes_without_being_chosen() {
        let certificate = |serial: Option<&str>| DevelopmentCertificate {
            name: Some("iOS Development".into()),
            certificate_id: None,
            serial_number: serial.map(Into::into),
            machine_id: None,
            machine_name: None,
            cert_content: None,
            certificate_platform: None,
            certificate_type: None,
            status: None,
            status_code: None,
            expiration_date: None,
        };
        let (one, never): (_, Ask) = ([certificate(Some("1"))], Arc::new(|_| panic!("asked")));
        let said = |result: Result<Vec<String>, Report>| crate::Problem::of(&result.unwrap_err());
        assert_eq!(choose_certificate(&one, false, &answers(Answer::Certificates(vec!["1".into()]))).await.unwrap(), ["1"]);
        assert!(said(choose_certificate(&one, false, &answers(Answer::Certificates(vec![]))).await).cancelled);
        assert!(said(choose_certificate(&one, false, &answers(Answer::Cancel)).await).cancelled);
        // Ours is there, or none can go: nothing to choose.
        assert_eq!(said(choose_certificate(&one, true, &never).await).title, "Apple didn't answer");
        assert_eq!(
            said(choose_certificate(&[certificate(None)], false, &never).await).title,
            "This account has no room for Pocket's certificate"
        );
    }

    #[test]
    fn answers_read_as_the_window_sends_them() {
        let read = |json: &str| serde_json::from_str::<Answer>(json).unwrap();
        assert_eq!(read(r#"{"kind":"code","value":"123456"}"#), Answer::Code("123456".into()));
        assert_eq!(read(r#"{"kind":"text","value":2}"#), Answer::Text(2));
        assert_eq!(read(r#"{"kind":"cancel"}"#), Answer::Cancel);
    }
}
