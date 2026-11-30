//! The Add to Firefox button: a small add-on persist keeps like any other,
//! which puts the button on Chrome Web Store pages, plus the native messaging
//! manifest that lets it reach Lavaduct. Firefox starts `lavaduct-app` as the
//! add-on's native host (see `native_host.rs`); installs it asks for go
//! through the main window's convert flow, and their progress comes back
//! through `store-status.json`, which the host reads.
//!
//! The button has no history record, so it never counts against the free
//! plan, the free plan never removes it, and the installed list leaves it out.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::convert::{
    Browser, CANCELLED, ConvertResult, Converter, Core, FREE_LIMIT, History, NO_FIREFOX, Progress, Stage, is_chrome_id,
};
use crate::persist::{self, Client, PersistAddon, PersistResult};

/// The native messaging host's name, which the add-on asks Firefox for.
pub const HOST_NAME: &str = "com.wodiom.lavaduct";
/// The add-on's gecko id.
pub const BUTTON_ID: &str = "store-button@lavaduct.wodiom.com";
pub const STORE_URL: &str = "https://chromewebstore.google.com/";

pub const BUTTON_MISSING: &str = "The Add to Firefox button is missing from this copy of Lavaduct. Download Lavaduct again.";

// MARK: - Files

/// What installing the button needs from this copy of the app.
#[derive(Clone, Debug)]
pub struct ButtonFiles {
    /// The add-on as bundled, `store-button` in the resources.
    pub addon: Option<PathBuf>,
    /// The program Firefox starts as the native host.
    pub host: Option<PathBuf>,
    /// Where Firefox looks for the host's manifest.
    pub manifest: Option<PathBuf>,
    /// Windows finds the manifest through a registry key, written with it.
    pub registry: bool,
    /// The app's version, which the installed copy carries: persist only
    /// reloads an add-on whose version changed.
    pub version: String,
}

impl ButtonFiles {
    pub fn locate(resources: Option<&Path>, config: &Path, version: &str) -> Self {
        let resources = resources.map(dunce::simplified);
        ButtonFiles {
            addon: resources
                .map(|dir| dir.join("store-button"))
                .filter(|dir| dir.join("manifest.json").is_file()),
            host: host_program(),
            manifest: host_manifest_path(config),
            registry: cfg!(windows),
            version: addon_version(version),
        }
    }
}

/// The program Firefox should start. An AppImage runs from a mount that goes
/// away when it exits, so Firefox gets the AppImage file itself.
pub fn host_program() -> Option<PathBuf> {
    if cfg!(target_os = "linux")
        && let Some(appimage) = std::env::var_os("APPIMAGE").filter(|v| !v.is_empty())
    {
        return Some(PathBuf::from(appimage));
    }
    std::env::current_exe().ok().map(|exe| dunce::simplified(&exe).to_path_buf())
}

/// Firefox's per-user host folder on macOS and Linux. On Windows the
/// manifest can live anywhere, so it sits with the app's settings.
pub fn host_manifest_path(config: &Path) -> Option<PathBuf> {
    let file = format!("{HOST_NAME}.json");
    if cfg!(windows) {
        return Some(config.join(file));
    }
    let home = dirs::home_dir()?;
    let dir = if cfg!(target_os = "macos") {
        home.join("Library/Application Support/Mozilla/NativeMessagingHosts")
    } else {
        home.join(".mozilla/native-messaging-hosts")
    };
    Some(dir.join(file))
}

/// Firefox's native messaging manifest. Only the button may start the host.
pub fn host_manifest(host: &Path) -> String {
    let manifest = serde_json::json!({
        "name": HOST_NAME,
        "description": "Lavaduct",
        "path": host.to_string_lossy(),
        "type": "stdio",
        "allowed_extensions": [BUTTON_ID],
    });
    serde_json::to_string_pretty(&manifest).unwrap_or_default() + "\n"
}

/// Firefox add-on versions are dot-separated numbers, so a prerelease or
/// build suffix goes.
pub fn addon_version(app_version: &str) -> String {
    app_version.split(['-', '+']).next().unwrap_or(app_version).to_string()
}

/// The bundled manifest with this version in it.
pub fn stamp_version(manifest: &str, version: &str) -> Option<String> {
    let mut value: serde_json::Value = serde_json::from_str(manifest).ok()?;
    value.as_object_mut()?.insert("version".into(), version.into());
    serde_json::to_string_pretty(&value).ok()
}

/// Points Firefox at the host. Leaves a manifest that already says the same alone.
pub fn register_host(files: &ButtonFiles) -> Result<(), String> {
    let host = files.host.as_ref().ok_or(BUTTON_MISSING)?;
    let path = files.manifest.as_ref().ok_or(BUTTON_MISSING)?;
    let failed = |e: String| format!("Couldn't connect the Add to Firefox button to Lavaduct: {e}");
    let manifest = host_manifest(host);
    if std::fs::read_to_string(path).ok().as_deref() != Some(manifest.as_str()) {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| failed(e.to_string()))?;
        }
        let tmp = path.with_extension("json.tmp");
        std::fs::write(&tmp, &manifest)
            .and_then(|_| std::fs::rename(&tmp, path))
            .map_err(|e| failed(e.to_string()))?;
    }
    if files.registry {
        registry::set(path).map_err(failed)?;
    }
    Ok(())
}

/// Takes the host away once no Firefox profile has the button.
pub fn unregister_host(files: &ButtonFiles) {
    let Some(path) = &files.manifest else { return };
    if !path.exists() {
        return;
    }
    let _ = std::fs::remove_file(path);
    if files.registry {
        registry::delete();
    }
}

#[cfg(windows)]
mod registry {
    use std::os::windows::process::CommandExt;
    use std::path::Path;
    use std::process::Command;

    const KEY: &str = r"HKCU\Software\Mozilla\NativeMessagingHosts\com.wodiom.lavaduct";
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    pub fn set(manifest: &Path) -> Result<(), String> {
        let out = Command::new("reg")
            .args(["add", KEY, "/ve", "/t", "REG_SZ", "/d"])
            .arg(manifest)
            .arg("/f")
            .creation_flags(CREATE_NO_WINDOW)
            .output()
            .map_err(|e| e.to_string())?;
        if out.status.success() {
            Ok(())
        } else {
            Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
        }
    }

    pub fn delete() {
        let _ = Command::new("reg")
            .args(["delete", KEY, "/f"])
            .creation_flags(CREATE_NO_WINDOW)
            .output();
    }
}

#[cfg(not(windows))]
mod registry {
    use std::path::Path;

    pub fn set(_manifest: &Path) -> Result<(), String> {
        Ok(())
    }

    pub fn delete() {}
}

/// A fresh copy of the bundled add-on in `dir`, carrying `files.version`.
pub fn stage(files: &ButtonFiles, dir: &Path) -> Result<PathBuf, String> {
    let addon = files.addon.as_ref().ok_or(BUTTON_MISSING)?;
    let failed = |e: std::io::Error| format!("Couldn't prepare the Add to Firefox button: {e}");
    let _ = std::fs::remove_dir_all(dir);
    std::fs::create_dir_all(dir).map_err(failed)?;
    for entry in std::fs::read_dir(addon).map_err(failed)? {
        let entry = entry.map_err(failed)?;
        if entry.file_type().map_err(failed)?.is_file() {
            std::fs::copy(entry.path(), dir.join(entry.file_name())).map_err(failed)?;
        }
    }
    let manifest = dir.join("manifest.json");
    let stamped = std::fs::read_to_string(&manifest)
        .ok()
        .and_then(|m| stamp_version(&m, &files.version))
        .ok_or(BUTTON_MISSING)?;
    std::fs::write(&manifest, stamped).map_err(failed)?;
    Ok(dir.to_path_buf())
}

/// Opens `url` in this Firefox. Firefox hands it to the copy already
/// running. On a Mac the app bundle opens it, so a running Firefox doesn't
/// meet a second process of itself.
pub fn open_in_firefox(binary: &str, url: &str) -> Result<(), String> {
    use std::process::{Command, Stdio};
    let failed = |e: std::io::Error| format!("Couldn't open Firefox: {e}");
    let bundle = Path::new(binary)
        .ancestors()
        .find(|p| p.extension().is_some_and(|ext| ext == "app"))
        .filter(|_| cfg!(target_os = "macos"));
    let mut command = match bundle {
        Some(app) => {
            let mut open = Command::new("/usr/bin/open");
            open.arg("-a").arg(app).arg(url);
            open
        }
        None => {
            let mut firefox = Command::new(binary);
            firefox.arg(url);
            firefox
        }
    };
    command.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    command.spawn().map(|_| ()).map_err(failed)
}

// MARK: - Requests from the store page

/// What the native host asks the app for, by starting it with
/// `--store install <id> [name]` or `--store remove <id> [--restart]`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum StoreRequest {
    Install { id: String, name: Option<String> },
    Remove { id: String, restart: bool },
}

impl StoreRequest {
    pub fn args(&self) -> Vec<String> {
        match self {
            StoreRequest::Install { id, name } => {
                let mut args = vec!["--store".into(), "install".into(), id.clone()];
                args.extend(name.clone());
                args
            }
            StoreRequest::Remove { id, restart } => {
                let mut args = vec!["--store".into(), "remove".into(), id.clone()];
                if *restart {
                    args.push("--restart".into());
                }
                args
            }
        }
    }

    /// The request in a command line, program name included, or none.
    pub fn parse(args: &[String]) -> Option<StoreRequest> {
        let at = args.iter().position(|a| a == "--store")?;
        let rest = &args[at + 1..];
        let id = rest.get(1).filter(|id| is_chrome_id(id))?.clone();
        match rest.first()?.as_str() {
            "install" => Some(StoreRequest::Install {
                id,
                name: rest.get(2).map(|n| n.trim().to_string()).filter(|n| !n.is_empty()),
            }),
            "remove" => Some(StoreRequest::Remove {
                id,
                restart: rest[2..].iter().any(|a| a == "--restart"),
            }),
            _ => None,
        }
    }
}

/// A store install waiting for the main window, as the UI takes it.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InstallRequest {
    pub id: String,
    pub source: String,
    pub name: Option<String>,
}

impl InstallRequest {
    pub fn new(id: &str, name: Option<String>) -> Self {
        InstallRequest {
            id: id.into(),
            source: format!("https://chromewebstore.google.com/detail/{id}"),
            name,
        }
    }
}

/// Store installs in the order they came, one per extension.
#[derive(Default)]
pub struct Inbox(Mutex<Vec<InstallRequest>>);

impl Inbox {
    pub fn push(&self, request: InstallRequest) {
        let mut queue = self.0.lock().unwrap();
        queue.retain(|r| r.id != request.id);
        queue.push(request);
    }

    pub fn take(&self) -> Option<InstallRequest> {
        let mut queue = self.0.lock().unwrap();
        (!queue.is_empty()).then(|| queue.remove(0))
    }
}

// MARK: - Status the store page reads

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Action {
    Install,
    Remove,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum State {
    Active,
    Done,
    Failed,
}

/// One store request's latest step, every string ready for the page.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub action: Action,
    pub state: State,
    pub title: String,
    #[serde(default)]
    pub subtitle: String,
    #[serde(default)]
    pub fraction: f64,
    #[serde(default)]
    pub message: String,
    #[serde(default)]
    pub pending: bool,
    #[serde(default)]
    pub restart: bool,
    /// When the request started, in milliseconds since 1970.
    pub started_at: i64,
    pub updated_at: i64,
}

impl Status {
    fn new(action: Action, state: State, title: &str, started_at: i64) -> Self {
        Status {
            action,
            state,
            title: title.into(),
            subtitle: String::new(),
            fraction: 0.0,
            message: String::new(),
            pending: false,
            restart: false,
            started_at,
            updated_at: started_at,
        }
    }

    fn subtitle(mut self, subtitle: &str) -> Self {
        self.subtitle = subtitle.into();
        self
    }

    fn message(mut self, message: &str) -> Self {
        self.message = message.into();
        self
    }
}

pub const FIREFOX_MUST_RESTART: &str = "Firefox will restart once to remove it. Your tabs come back.";

/// The page's lines for a step of the convert flow, as the window words it.
pub fn progress_status(progress: &Progress, started_at: i64) -> Status {
    let (title, subtitle) = match progress.stage {
        Stage::Downloading if progress.message.contains("converter") => {
            ("Getting Lavaduct ready", "Downloading the converter engine. This happens once.")
        }
        Stage::Downloading => ("Downloading from Chrome Web Store", "This usually takes a few seconds"),
        Stage::Converting => ("Converting for Firefox", "Patching Chrome APIs for Firefox"),
        Stage::Installing => ("Adding to Firefox", "Firefox keeps it from now on"),
        Stage::Done => ("Finishing up", "Almost there"),
    };
    let mut status = Status::new(Action::Install, State::Active, title, started_at).subtitle(subtitle);
    status.fraction = progress.fraction.max(0.04);
    status
}

/// How a store install ended, for the page.
pub fn install_outcome(result: &Result<ConvertResult, String>, started_at: i64) -> Status {
    match result {
        Ok(done) => {
            let mut status = Status::new(Action::Install, State::Done, "Installed", started_at)
                .subtitle(done.arrival_note.as_deref().filter(|_| done.pending).unwrap_or("Ready to use in Firefox"));
            status.pending = done.pending;
            status.fraction = 1.0;
            status
        }
        Err(error) if error == FREE_LIMIT => Status::new(Action::Install, State::Failed, "Free conversions used up", started_at)
            .message("Get a license in Lavaduct to keep converting."),
        Err(error) if error == CANCELLED => Status::new(Action::Install, State::Failed, "Cancelled", started_at)
            .message("The conversion was stopped in Lavaduct."),
        Err(error) => Status::new(Action::Install, State::Failed, "Install failed", started_at).message(error),
    }
}

/// How a store removal ended, for the page.
pub fn remove_outcome(result: &Result<(), String>, started_at: i64) -> Status {
    match result {
        Ok(()) => Status::new(Action::Remove, State::Done, "Removed", started_at).subtitle("Gone from Firefox"),
        Err(error) if error == persist::RESTART_NOTICE => {
            let mut status = Status::new(Action::Remove, State::Failed, "Firefox has to restart", started_at)
                .message(FIREFOX_MUST_RESTART);
            status.restart = true;
            status
        }
        Err(error) => Status::new(Action::Remove, State::Failed, "Couldn't remove it", started_at).message(error),
    }
}

/// `store-status.json`: each store request's latest status, by extension id.
/// The app writes it; the native host only reads it.
pub struct Board {
    path: PathBuf,
    lock: Mutex<()>,
}

/// An hour-old status answers nobody's click.
const STATUS_KEPT_MS: i64 = 3600 * 1000;

pub fn now_ms() -> i64 {
    Utc::now().timestamp_millis()
}

impl Board {
    pub fn new(config: &Path) -> Self {
        Board {
            path: status_path(config),
            lock: Mutex::new(()),
        }
    }

    /// Writes `status` for `id`, keeping the request's start time.
    pub fn set(&self, id: &str, mut status: Status) {
        let _held = self.lock.lock().unwrap();
        let mut all = read_statuses(&self.path);
        let now = now_ms();
        all.retain(|_, s| now - s.updated_at < STATUS_KEPT_MS);
        status.updated_at = now;
        all.insert(id.to_string(), status);
        let Ok(json) = serde_json::to_vec_pretty(&all) else { return };
        if let Some(dir) = self.path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let tmp = self.path.with_extension("json.tmp");
        if std::fs::write(&tmp, json).is_ok() {
            let _ = std::fs::rename(&tmp, &self.path);
        }
    }

    #[cfg(test)]
    pub fn get(&self, id: &str) -> Option<Status> {
        read_statuses(&self.path).remove(id)
    }
}

pub fn status_path(config: &Path) -> PathBuf {
    config.join("store-status.json")
}

pub fn read_statuses(path: &Path) -> BTreeMap<String, Status> {
    std::fs::read(path)
        .ok()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_default()
}

/// A little slack for a request the app stamped just before the page's clock.
const SINCE_SLACK_MS: i64 = 5000;

/// The native host's answer to a progress poll: the status of a request that
/// started after the click, else waiting.
pub fn progress_reply(statuses: &BTreeMap<String, Status>, id: &str, since: i64) -> serde_json::Value {
    match statuses.get(id).filter(|s| s.started_at >= since - SINCE_SLACK_MS) {
        Some(status) => serde_json::json!({
            "state": status.state,
            "action": status.action,
            "title": status.title,
            "subtitle": status.subtitle,
            "fraction": status.fraction,
            "message": status.message,
            "pending": status.pending,
            "restart": status.restart,
        }),
        None => serde_json::json!({ "state": "waiting" }),
    }
}

/// Whether Lavaduct converted this store extension for Firefox and still
/// keeps it, as its history says.
pub fn store_installed(history: &[crate::convert::ConversionRecord], id: &str) -> bool {
    history
        .iter()
        .any(|r| r.browser == Browser::Firefox && r.store_id.as_deref() == Some(id))
}

pub fn store_installed_at(config: &Path, id: &str) -> bool {
    store_installed(&History::load(config.join("history.json")).records, id)
}

// MARK: - The button in Firefox

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ButtonState {
    On,
    Off,
    NoFirefox,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ButtonStatus {
    pub state: ButtonState,
    pub arrival_note: Option<String>,
}

/// An install that only arrives once Firefox opens the profile again.
#[derive(Clone, Debug)]
pub struct Arrival {
    profile_path: String,
    installed_at: DateTime<Utc>,
    note: String,
}

/// Kept in the chosen profile, or in any profile when there's none to choose.
pub fn button_on(kept: &[PersistAddon], profile_path: Option<&str>) -> bool {
    kept.iter()
        .any(|a| a.id == BUTTON_ID && profile_path.is_none_or(|p| a.profile_path == p))
}

/// The copies of the button that aren't this app's build.
pub fn stale_buttons<'a>(kept: &'a [PersistAddon], version: &str) -> Vec<&'a PersistAddon> {
    kept.iter().filter(|a| a.id == BUTTON_ID && a.version != version).collect()
}

impl<P: Client, C: Converter> Core<P, C> {
    /// Whether the button is in the Firefox profile Lavaduct installs into.
    pub async fn button_status(&self) -> Result<ButtonStatus, String> {
        let profile = match self.target().await {
            Ok(target) => Some(target.profile_path),
            Err(error) if error == NO_FIREFOX => {
                return Ok(ButtonStatus {
                    state: ButtonState::NoFirefox,
                    arrival_note: None,
                });
            }
            Err(_) => None,
        };
        let kept = self.persist.list().await.map_err(|e| e.to_string())?;
        let on = button_on(&kept, profile.as_deref());
        let arrival = self.button_arrival.lock().unwrap().clone();
        let note = match arrival {
            Some(arrival) if on => {
                // The agent loading that profile since means Firefox has it now.
                let loaded = self
                    .persist
                    .status()
                    .await
                    .ok()
                    .and_then(|s| s.profiles.into_iter().find(|p| p.profile_path == arrival.profile_path))
                    .and_then(|p| p.last_load)
                    .is_some_and(|load| load > arrival.installed_at);
                if loaded {
                    *self.button_arrival.lock().unwrap() = None;
                    None
                } else {
                    Some(arrival.note)
                }
            }
            _ => None,
        };
        Ok(ButtonStatus {
            state: if on { ButtonState::On } else { ButtonState::Off },
            arrival_note: note,
        })
    }

    async fn install_button_into(
        &self,
        files: &ButtonFiles,
        profile: &str,
        firefox: &str,
        launch: bool,
    ) -> Result<PersistResult, String> {
        // In place first, so the button reaches Lavaduct the moment it loads.
        register_host(files)?;
        let staged = stage(files, &self.paths.cache.join("store-button"))?;
        // Firefox never restarts for it: an open profile takes it at its next start.
        self.persist
            .install(&staged, Some(profile), firefox, false, launch, None)
            .await
            .map_err(|e| e.to_string())
    }

    /// Puts the button in the profile conversions go into.
    pub async fn install_button(&self, files: &ButtonFiles) -> Result<ButtonStatus, String> {
        let target = self.target().await?;
        match self
            .install_button_into(files, &target.profile_path, &target.firefox, target.waits_for_profile.is_none())
            .await
        {
            Ok(result) => {
                *self.button_arrival.lock().unwrap() = result.pending.then(|| Arrival {
                    profile_path: result.profile_path.clone(),
                    installed_at: Utc::now(),
                    note: persist::arrival_note(target.waits_for_profile.as_deref()),
                });
                self.button_status().await
            }
            Err(error) => {
                if let Ok(kept) = self.persist.list().await
                    && !kept.iter().any(|a| a.id == BUTTON_ID)
                {
                    unregister_host(files);
                }
                Err(error)
            }
        }
    }

    /// Takes the button out of every profile that has it. Firefox restarts
    /// for it only with `restart`, after the user saw the restart notice.
    pub async fn remove_button(&self, files: &ButtonFiles, restart: bool) -> Result<ButtonStatus, String> {
        let kept = self.persist.list().await.map_err(|e| e.to_string())?;
        for copy in kept.iter().filter(|a| a.id == BUTTON_ID) {
            self.persist
                .uninstall(BUTTON_ID, Some(&copy.profile_path), restart)
                .await
                .map_err(|e| if e.needs_firefox_restart() { persist::RESTART_NOTICE.to_string() } else { e.to_string() })?;
        }
        if let Ok(kept) = self.persist.list().await
            && !kept.iter().any(|a| a.id == BUTTON_ID)
        {
            unregister_host(files);
        }
        *self.button_arrival.lock().unwrap() = None;
        self.button_status().await
    }

    /// At launch: points the host manifest at this copy of the app, which
    /// may have moved, and brings kept copies up to its build. Never asks,
    /// never starts or restarts Firefox; a failure waits for the next launch.
    pub async fn sync_button(&self, files: &ButtonFiles) {
        let Ok(kept) = self.persist.list().await else { return };
        if !kept.iter().any(|a| a.id == BUTTON_ID) {
            unregister_host(files);
            return;
        }
        if let Err(error) = register_host(files) {
            self.push_log(&error);
            return;
        }
        for copy in stale_buttons(&kept, &files.version) {
            if let Err(error) = self.install_button_into(files, &copy.profile_path, &copy.firefox, false).await {
                self.push_log(&format!("Couldn't update the Add to Firefox button: {error}"));
            }
        }
    }

    /// Puts Lavaduct's button where Viaduct's was, once Viaduct's is gone.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub async fn replace_viaduct_buttons(&self, files: &ButtonFiles, removed: &[PersistAddon]) {
        for button in removed {
            if let Err(error) = self.install_button_into(files, &button.profile_path, &button.firefox, false).await {
                self.push_log(&format!("Couldn't add the Add to Firefox button: {error}"));
            }
        }
    }

    /// A store install the main window will run: the page shows Lavaduct
    /// opening, or waiting for the conversion that's running now.
    pub fn accept_store_install(&self, id: &str) {
        let busy = self.converting();
        self.store_status.set(
            id,
            Status::new(Action::Install, State::Active, "Opening Lavaduct\u{2026}", now_ms()).subtitle(if busy {
                "After the extension it's converting now"
            } else {
                "Starting the converter"
            }),
        );
    }

    /// Removes the add-ons Lavaduct made from this store extension, for the
    /// store page's Remove button.
    pub async fn remove_from_store(&self, id: &str, restart: bool) {
        let started = now_ms();
        self.store_status.set(
            id,
            Status::new(Action::Remove, State::Active, "Removing\u{2026}", started).subtitle("Removing it and its data"),
        );
        let mut addons: Vec<String> = self
            .records()
            .into_iter()
            .filter(|r| r.browser == Browser::Firefox && r.store_id.as_deref() == Some(id))
            .filter_map(|r| r.addon_id)
            .collect();
        addons.dedup();
        let mut result = Ok(());
        for addon in addons {
            if let Err(error) = self.remove_addon(&addon, restart).await {
                result = Err(error);
                break;
            }
        }
        self.store_status.set(id, remove_outcome(&result, started));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_host_manifest_lets_only_the_button_in() {
        let manifest: serde_json::Value = serde_json::from_str(&host_manifest(Path::new("/Apps/Lavaduct"))).unwrap();
        assert_eq!(manifest["name"], HOST_NAME);
        assert_eq!(manifest["path"], "/Apps/Lavaduct");
        assert_eq!(manifest["type"], "stdio");
        assert_eq!(manifest["allowed_extensions"], serde_json::json!([BUTTON_ID]));
    }

    #[test]
    fn the_installed_copy_carries_a_firefox_version() {
        assert_eq!(addon_version("1.4.0"), "1.4.0");
        assert_eq!(addon_version("1.4.0-beta.2"), "1.4.0");
        let stamped = stamp_version(r#"{"name":"Lavaduct","version":"0.0.0"}"#, "1.4.0").unwrap();
        let value: serde_json::Value = serde_json::from_str(&stamped).unwrap();
        assert_eq!(value["version"], "1.4.0");
        assert_eq!(value["name"], "Lavaduct");
        assert!(stamp_version("not json", "1.4.0").is_none());
    }

    #[test]
    fn store_requests_round_trip_through_the_command_line() {
        let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh".to_string();
        for request in [
            StoreRequest::Install { id: id.clone(), name: Some("Dark Reader".into()) },
            StoreRequest::Install { id: id.clone(), name: None },
            StoreRequest::Remove { id: id.clone(), restart: false },
            StoreRequest::Remove { id: id.clone(), restart: true },
        ] {
            let mut argv = vec!["lavaduct-app".to_string()];
            argv.extend(request.args());
            assert_eq!(StoreRequest::parse(&argv), Some(request));
        }
        let argv = |rest: &[&str]| std::iter::once("lavaduct-app").chain(rest.iter().copied()).map(String::from).collect::<Vec<_>>();
        assert_eq!(StoreRequest::parse(&argv(&[])), None);
        assert_eq!(StoreRequest::parse(&argv(&["--store", "install", "../../etc"])), None);
        assert_eq!(StoreRequest::parse(&argv(&["--store", "open", &id])), None);
    }

    #[test]
    fn the_inbox_keeps_one_request_per_extension_in_order() {
        let inbox = Inbox::default();
        inbox.push(InstallRequest::new("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", None));
        inbox.push(InstallRequest::new("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", None));
        inbox.push(InstallRequest::new("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", Some("Again".into())));
        let first = inbox.take().unwrap();
        assert_eq!(first.id, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb");
        assert_eq!(first.source, "https://chromewebstore.google.com/detail/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb");
        assert_eq!(inbox.take().unwrap().name.as_deref(), Some("Again"));
        assert!(inbox.take().is_none());
    }

    #[test]
    fn a_poll_only_sees_requests_from_after_its_click() {
        let tmp = tempfile::tempdir().unwrap();
        let board = Board::new(tmp.path());
        let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh";
        let click = now_ms();
        board.set(id, Status::new(Action::Install, State::Done, "Installed", click - 60_000));
        let statuses = read_statuses(&status_path(tmp.path()));
        assert_eq!(progress_reply(&statuses, id, click), serde_json::json!({ "state": "waiting" }));

        board.set(id, progress_status(&Progress { stage: Stage::Converting, fraction: 3.0 / 7.0, message: "Converting for Firefox".into() }, click + 10));
        let reply = progress_reply(&read_statuses(&status_path(tmp.path())), id, click);
        assert_eq!(reply["state"], "active");
        assert_eq!(reply["action"], "install");
        assert_eq!(reply["title"], "Converting for Firefox");
        assert_eq!(progress_reply(&statuses, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", click)["state"], "waiting");
    }

    #[test]
    fn outcomes_read_as_the_page_shows_them() {
        let pending = ConvertResult {
            id: "dr@lavaduct".into(),
            name: "Dark Reader".into(),
            version: "4.9.99".into(),
            pending: true,
            arrival_note: Some("Arrives the next time you open Firefox.".into()),
            icon: None,
        };
        let done = install_outcome(&Ok(pending), 1);
        assert_eq!((done.state, done.subtitle.as_str(), done.pending), (State::Done, "Arrives the next time you open Firefox.", true));
        let spent = install_outcome(&Err(FREE_LIMIT.into()), 1);
        assert_eq!((spent.state, spent.title.as_str()), (State::Failed, "Free conversions used up"));
        let restart = remove_outcome(&Err(persist::RESTART_NOTICE.into()), 1);
        assert!(restart.restart);
        assert_eq!(restart.message, FIREFOX_MUST_RESTART);
        assert!(!remove_outcome(&Err("Firefox support stopped answering. Try again.".into()), 1).restart);
    }

    #[test]
    fn staging_copies_the_add_on_with_the_apps_version() {
        let tmp = tempfile::tempdir().unwrap();
        let addon = tmp.path().join("store-button");
        std::fs::create_dir_all(&addon).unwrap();
        std::fs::write(addon.join("manifest.json"), r#"{"version":"0.0.0","name":"Lavaduct"}"#).unwrap();
        std::fs::write(addon.join("content.js"), "// page").unwrap();
        let files = ButtonFiles {
            addon: Some(addon),
            host: None,
            manifest: None,
            registry: false,
            version: "2.1.0".into(),
        };
        let staged = stage(&files, &tmp.path().join("staged")).unwrap();
        assert!(staged.join("content.js").is_file());
        let manifest: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(staged.join("manifest.json")).unwrap()).unwrap();
        assert_eq!(manifest["version"], "2.1.0");
    }
}
