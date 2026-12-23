//! Brighter Pocket Companion for Windows: the window (ui/) and the commands it calls. What they
//! do is pocket-setup's (../core).
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};

use pocket_setup::account::{self, Answer, Ask, CANCELLED, Question, Session};
use pocket_setup::bundle::{self, AppInfo};
use pocket_setup::device::{self, Devices};
use pocket_setup::driver;
use pocket_setup::install::{self, Stage};
use pocket_setup::limit::{self, Pulse, STALLED};
use pocket_setup::record::{Installed, Record, RecordFile, now};
use pocket_setup::words::{PhoneStep, WORDS};
use pocket_setup::{Problem, Step, update};
use rootcause::Report;
use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager, State};
use tauri_plugin_opener::OpenerExt;
use tokio::sync::{Notify, oneshot};
use zeroize::Zeroizing;

/// Built from this repository (tools/build_ios.py --companion windows); holds nothing of the game.
static POCKET: &[u8] = include_bytes!("../Pocket.ipa");

struct Companion {
    record: RecordFile,
    work: PathBuf,
    driver_work: PathBuf,
    app: AppInfo,
    /// Held for as long as a sign-in or an install runs, the driver's too: one at a time.
    session: tokio::sync::Mutex<Option<Session>>,
    waiting: Arc<Mutex<Option<oneshot::Sender<Answer>>>>,
    /// The player's Cancel, for whichever of them runs.
    stop: Notify,
    pulse: Pulse,
}

type Outcome<T> = Result<T, Problem>;

impl Companion {
    fn take_waiting(&self) -> Option<oneshot::Sender<Answer>> {
        self.waiting.lock().unwrap_or_else(PoisonError::into_inner).take()
    }
    /// The work's result, unless the player stops it or it goes silent first. Then it is dropped
    /// where it stands: nothing it does on the device or with Apple needs undoing.
    async fn unless_stopped<T>(&self, limit: std::time::Duration, work: impl Future<Output = Result<T, Report>>) -> Outcome<T> {
        self.pulse.beat();
        let done = tokio::select! {
            done = work => done.map_err(|e| Problem::of(&e)),
            () = self.stop.notified() => Err(Problem::from_text(CANCELLED)),
            () = self.pulse.stopped(limit) => Err(Problem::from_text(STALLED)),
        };
        self.take_waiting();
        done
    }
}

fn not_signed_in() -> Problem {
    Problem {
        title: "Sign in first".into(),
        advice: "Sign in to your Apple Account, then try again.".into(),
        step: Some(Step::Account),
        detail: String::new(),
        cancelled: false,
        signed_out: true,
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Shown {
    device_name: String,
    bundle_id: String,
    version: String,
    expires: u64,
    free: bool,
    renewal_due: bool,
    ended: bool,
}
impl From<&Installed> for Shown {
    fn from(installed: &Installed) -> Self {
        Self {
            device_name: installed.device_name.clone(),
            bundle_id: installed.bundle_id.clone(),
            version: installed.version.clone(),
            expires: installed.expires,
            free: installed.free,
            renewal_due: installed.renewal_due(now()),
            ended: installed.expires <= now(),
        }
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Start {
    version: String,
    email: Option<String>,
    server: &'static str,
    installed: Everywhere,
    on_the_phone: &'static [PhoneStep],
}

/// The window opened, or was loaded again: whatever the page before it was in the middle of asking
/// or doing has nobody to answer it, so it stops.
#[tauri::command]
fn start(companion: State<'_, Companion>) -> Start {
    cancel(companion.clone());
    let record = companion.record.read();
    Start {
        version: companion.app.version.clone(),
        email: record.email.clone(),
        server: account::ANISETTE_SERVER,
        installed: shown(&record),
        on_the_phone: &WORDS.on_the_phone,
    }
}

type Everywhere = std::collections::BTreeMap<String, Shown>;
fn shown(record: &Record) -> Everywhere {
    record.installed.iter().map(|(udid, i)| (udid.clone(), i.into())).collect()
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Look {
    installed: Everywhere,
    signed_in: bool,
}

/// What was true a while ago, looked at again: where Pocket is and until when, and, with `account`,
/// whether Apple still takes the sign-in. Nothing while a sign-in or an install runs.
#[tauri::command]
async fn look(companion: State<'_, Companion>, account: bool) -> Outcome<Option<Look>> {
    let Ok(mut session) = companion.session.try_lock() else { return Ok(None) };
    let record = companion.record.read();
    let connected = if record.installed.is_empty() { vec![] } else { device::list().await.devices };
    let mut gone = vec![];
    for device in connected.iter().filter(|d| d.trust == device::Trust::Trusted) {
        if let Some(installed) = record.installed.get(&device.udid)
            && installed.is_gone(device::has_app(&device.udid, &installed.bundle_id).await, now())
        {
            gone.push(device.udid.clone());
        }
    }
    if !gone.is_empty() {
        let _ = companion.record.change(|record| record.installed.retain(|udid, _| !gone.contains(udid)));
    }
    if account
        && let Some(held) = session.as_mut()
        && !held.holds().await
    {
        *session = None;
    }
    Ok(Some(Look { installed: shown(&companion.record.read()), signed_in: session.is_some() }))
}

#[tauri::command]
fn cancel(companion: State<'_, Companion>) {
    companion.stop.notify_waiters();
}

/// A newer companion's version, when there is one.
#[tauri::command]
async fn newer() -> Option<String> {
    update::newer().await
}

#[tauri::command]
async fn devices() -> Devices {
    device::list().await
}

#[derive(Clone, Serialize)]
struct DriverProgress {
    stage: driver::Stage,
    fraction: Option<f32>,
}

#[tauri::command]
async fn install_driver(app: AppHandle, companion: State<'_, Companion>) -> Outcome<()> {
    let _one = companion.session.lock().await;
    let progress = |stage, fraction| {
        companion.pulse.beat();
        let _ = app.emit("driver", DriverProgress { stage, fraction });
    };
    companion.unless_stopped(limit::INSTALL, driver::install(&companion.driver_work, &progress)).await
}

#[tauri::command]
async fn pair(udid: String) -> Outcome<bool> {
    device::pair(&udid).await.map_err(|e| Problem::of(&e))
}

#[tauri::command]
async fn show_developer_mode(udid: String) -> Outcome<()> {
    device::show_developer_mode(&udid).await.map_err(|e| Problem::of(&e))
}

/// Puts a question to the window and waits for its answer; a window that is gone cancels.
fn ask(app: AppHandle) -> Ask {
    Arc::new(move |question: Question| {
        let app = app.clone();
        Box::pin(async move {
            let (send, receive) = oneshot::channel();
            let companion = app.state::<Companion>();
            companion.pulse.asking();
            *companion.waiting.lock().unwrap_or_else(PoisonError::into_inner) = Some(send);
            if app.emit("question", question).is_err() {
                return Answer::Cancel;
            }
            let answer = receive.await.unwrap_or(Answer::Cancel);
            companion.pulse.beat();
            answer
        })
    })
}

#[tauri::command]
fn answer(companion: State<'_, Companion>, answer: Answer) {
    if let Some(waiting) = companion.take_waiting() {
        let _ = waiting.send(answer);
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SignedIn {
    email: String,
    team: String,
    /// What Pocket is called on a device when this account signs it.
    bundle_id: String,
}

#[tauri::command]
async fn sign_in(
    app: AppHandle,
    companion: State<'_, Companion>,
    email: String,
    password: Zeroizing<String>,
    server: Option<String>,
) -> Outcome<SignedIn> {
    let mut session = companion.session.lock().await;
    *session = None;
    let last = companion.record.read();
    // Another account's teams are not this one's.
    let team = last.team.filter(|_| last.email.as_deref() == Some(email.trim().to_lowercase().as_str()));
    let work = account::sign_in(&email, &password, team.as_deref(), server.as_deref(), ask(app));
    let new = companion.unless_stopped(limit::SIGN_IN, work).await?;
    let (email, team) = (new.email.clone(), new.team_id().to_owned());
    let _ = companion.record.change(|record| {
        record.email = Some(email.clone());
        record.team = Some(team);
    });
    let signed_in = SignedIn { email, team: new.team_name(), bundle_id: bundle::signed_id(&companion.app, new.team_id()) };
    *session = Some(new);
    Ok(signed_in)
}

#[tauri::command]
async fn sign_out(companion: State<'_, Companion>) -> Outcome<()> {
    *companion.session.lock().await = None;
    let _ = companion.record.change(|record| {
        record.email = None;
        record.team = None;
    });
    Ok(())
}

#[tauri::command]
fn start_fresh() -> Outcome<()> {
    account::forget_device_identity().map_err(|e| Problem::of(&e))
}

#[derive(Clone, Serialize)]
struct Progress {
    stage: Stage,
    fraction: Option<f32>,
}

#[tauri::command]
async fn install(app: AppHandle, companion: State<'_, Companion>, udid: String) -> Outcome<Shown> {
    let mut held = companion.session.lock().await;
    let session = held.as_mut().ok_or_else(not_signed_in)?;
    let found = device::list().await.devices.into_iter().find(|d| d.udid == udid);
    let device = found.ok_or_else(|| Problem::from_text("the device is not connected"))?;
    let progress = |stage, fraction| {
        companion.pulse.beat();
        let _ = app.emit("progress", Progress { stage, fraction });
    };
    let work = install::install(session, &device, POCKET, &companion.work, &progress);
    let installed = match companion.unless_stopped(limit::INSTALL, work).await {
        Ok(installed) => installed,
        Err(problem) => {
            if problem.signed_out {
                *held = None;
            }
            return Err(problem);
        }
    };
    let shown = Shown::from(&installed);
    let _ = companion.record.change(|record| {
        record.installed.insert(udid, installed);
    });
    Ok(shown)
}

/// The pages the window links to, by name: it can open no other.
#[tauri::command]
fn open(app: AppHandle, page: &str) {
    let url = match page {
        "apple-devices" => "https://apps.microsoft.com/detail/9NP83LWLPZ9K",
        "developer-mode" => "https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device",
        "apple-terms" => "https://www.apple.com/legal/sla/",
        "apple-account" => "https://account.apple.com",
        "guide" => "https://github.com/joenye/brighter-pocket/blob/main/docs/windows.md",
        "discord" => "https://discord.gg/XQeGGaBexH",
        "releases" => update::LATEST,
        _ => return,
    };
    let _ = app.opener().open_url(url, None::<&str>);
}

fn main() {
    pocket_setup::init();
    let app = bundle::inspect(POCKET).expect("the Pocket app this program carries");
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.unminimize();
                let _ = window.set_focus();
            }
        }))
        .plugin(tauri_plugin_opener::init())
        .setup(move |handle| {
            let paths = handle.path();
            let (work, driver_work) = (paths.app_cache_dir()?.join("install"), paths.app_cache_dir()?.join("driver"));
            install::clear(&work);
            install::clear(&driver_work);
            handle.manage(Companion {
                record: RecordFile::new(&paths.app_local_data_dir()?),
                work,
                driver_work,
                app,
                session: tokio::sync::Mutex::new(None),
                waiting: Arc::default(),
                stop: Notify::new(),
                pulse: Pulse::default(),
            });
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            start,
            cancel,
            newer,
            look,
            devices,
            install_driver,
            pair,
            show_developer_mode,
            answer,
            sign_in,
            sign_out,
            start_fresh,
            install,
            open
        ])
        .run(tauri::generate_context!())
        .expect("the window could not open");
}
