//! The #[tauri::command] surface the UI calls, and the events it listens to:
//! "convert-progress" with a `Progress`, "installed-changed" and "store-request"
//! with no payload.

use std::sync::Arc;

use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager, Runtime, State};
use tauri_plugin_notification::NotificationExt;

use crate::convert::{self, AppCore, ConvertResult, Host, InstalledAddon, Progress};
use crate::persist::agent;
use crate::store_button::{self, ButtonFiles, ButtonStatus, Inbox, InstallRequest, StoreRequest};
use crate::updater::{self, semver_less};

pub type Core = Arc<AppCore>;

/// The core's link to the app: events, notifications and the license.
pub struct AppHost<R: Runtime>(pub AppHandle<R>);

impl<R: Runtime> Host for AppHost<R> {
    fn progress(&self, progress: &Progress) {
        let _ = self.0.emit("convert-progress", progress);
    }

    fn installed_changed(&self) {
        let _ = self.0.emit("installed-changed", ());
    }

    fn update_failed(&self, name: &str) {
        // The installed version keeps working, so this is a heads-up.
        let _ = self
            .0
            .notification()
            .builder()
            .title(format!("Couldn't update {name}"))
            .body("The Chrome Web Store has a new version, but Lavaduct couldn't convert it. The version you have still works.")
            .show();
    }

    fn can_convert(&self) -> bool {
        crate::license::can_convert(&self.0)
    }

    fn firefox_unlimited(&self) -> bool {
        crate::license::firefox_unlimited(&self.0)
    }

    fn spend_free_conversion(&self) {
        crate::license::spend_free_conversion(&self.0);
    }

    fn free_plan_changed(&self) {
        crate::free_plan::sync(&self.0);
    }
}

#[tauri::command]
pub async fn convert(core: State<'_, Core>, source: String) -> Result<ConvertResult, String> {
    core.convert(&source).await
}

#[tauri::command]
pub fn convert_cancel(core: State<'_, Core>) {
    core.cancel();
}

/// The last conversion's log, for Copy log and issue reports.
#[tauri::command]
pub fn convert_log(core: State<'_, Core>) -> Vec<String> {
    core.log_lines()
}

/// A picked file or folder's icon as a data: URL, for the card before converting.
#[tauri::command]
pub async fn source_icon(path: String) -> Option<String> {
    tauri::async_runtime::spawn_blocking(move || {
        convert::inspect(std::path::Path::new(&path))?.icon.as_deref().and_then(convert::icon_url)
    })
    .await
    .ok()
    .flatten()
}

#[tauri::command]
pub async fn installed_list(core: State<'_, Core>) -> Result<Vec<InstalledAddon>, String> {
    core.installed().await
}

/// `restart_firefox` comes after the user agreed to the restart notice.
#[tauri::command]
pub async fn addon_remove(core: State<'_, Core>, id: String, restart_firefox: Option<bool>) -> Result<(), String> {
    core.remove_addon(&id, restart_firefox.unwrap_or(false)).await
}

#[tauri::command]
pub async fn addon_update(core: State<'_, Core>, id: String) -> Result<InstalledAddon, String> {
    core.update_addon(&id).await
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FirefoxInstall {
    binary: String,
    channel: String,
    version: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FirefoxProfile {
    name: String,
    path: String,
    is_default: bool,
    open: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FirefoxSetup {
    installs: Vec<FirefoxInstall>,
    selected: Option<String>,
    profiles: Vec<FirefoxProfile>,
    selected_profile: Option<String>,
    auto_update: bool,
    /// macOS won't let Lavaduct read Firefox's profiles until it has Full
    /// Disk Access.
    needs_disk_access: bool,
}

/// The last probe found Firefox's data blocked, so the agent started
/// without access and has to restart once it's granted.
#[cfg(target_os = "macos")]
static DATA_WAS_BLOCKED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

fn needs_disk_access() -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::sync::atomic::Ordering;
        let blocked = dirs::home_dir().is_some_and(|home| crate::persist::data_blocked(&home.join("Library/Application Support/Firefox")));
        if DATA_WAS_BLOCKED.swap(blocked, Ordering::Relaxed) && !blocked && agent::installed() {
            let _ = agent::restart();
        }
        blocked
    }
    #[cfg(not(target_os = "macos"))]
    false
}

#[tauri::command]
pub async fn firefox_setup(core: State<'_, Core>) -> Result<FirefoxSetup, String> {
    let (installs, selected, profiles) = core.firefox_setup().await?;
    let settings = core.settings();
    let selected_profile = crate::persist::resolve_profile(settings.profile.as_deref(), &profiles).map(|p| p.path.clone());
    Ok(FirefoxSetup {
        installs: installs
            .into_iter()
            .map(|f| FirefoxInstall {
                binary: f.path,
                channel: f.channel,
                version: f.version,
            })
            .collect(),
        selected,
        profiles: profiles
            .into_iter()
            .map(|p| FirefoxProfile {
                name: p.name,
                path: p.path,
                is_default: p.is_default,
                open: p.in_use,
            })
            .collect(),
        selected_profile,
        auto_update: settings.auto_update,
        needs_disk_access: needs_disk_access(),
    })
}

#[tauri::command]
pub fn settings_set(
    core: State<'_, Core>,
    firefox: Option<String>,
    profile: Option<String>,
    auto_update: Option<bool>,
) -> Result<(), String> {
    core.set_settings(firefox, profile, auto_update)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentStatus {
    installed: bool,
    running: bool,
    last_error: Option<String>,
}

#[tauri::command]
pub async fn agent_status(core: State<'_, Core>) -> Result<AgentStatus, String> {
    let status = core.persist.status().await.ok();
    let (installed, missing_display, viaduct) = tauri::async_runtime::spawn_blocking(|| {
        (agent::installed(), agent::missing_display(), agent::viaduct_running())
    })
    .await
    .map_err(|e| e.to_string())?;
    let last_error = if viaduct {
        Some(agent::VIADUCT_KEEPS_ADDONS.to_string())
    } else if missing_display {
        Some(agent::NO_DISPLAY.to_string())
    } else {
        status
            .as_ref()
            .and_then(|s| s.profiles.iter().find_map(|p| p.last_error.clone()))
    };
    Ok(AgentStatus {
        installed,
        running: status.is_some_and(|s| s.agent.running),
        last_error,
    })
}

#[tauri::command]
pub async fn agent_restart() -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(agent::restart)
        .await
        .map_err(|e| e.to_string())?
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineStatus {
    installed: Option<String>,
    latest: Option<String>,
    usable: bool,
}

#[tauri::command]
pub async fn engine_status(core: State<'_, Core>) -> Result<EngineStatus, String> {
    let updater = core.updater();
    let installed = updater.installed_version().filter(|_| updater.script().is_some());
    let latest = updater.latest_version().await.ok();
    Ok(EngineStatus {
        usable: installed.as_deref().is_some_and(|v| !semver_less(v, updater::MINIMUM_ENGINE)),
        installed,
        latest,
    })
}

#[tauri::command]
pub async fn engine_update(core: State<'_, Core>) -> Result<EngineStatus, String> {
    let updater = core.updater();
    updater.update(&mut |_: &str| {}).await?;
    engine_status(core).await
}

// MARK: Add to Firefox button

/// A request from the store page's button. An install waits for the main
/// window, which runs it like a pasted store link; a removal runs here.
pub fn accept_store_request<R: Runtime>(app: &AppHandle<R>, request: StoreRequest) {
    let core = app.state::<Core>().inner().clone();
    match request {
        StoreRequest::Install { id, name } => {
            core.accept_store_install(&id);
            app.state::<Inbox>().push(InstallRequest::new(&id, name));
            let _ = app.emit("store-request", ());
        }
        StoreRequest::Remove { id, restart } => {
            tauri::async_runtime::spawn(async move { core.remove_from_store(&id, restart).await });
        }
    }
}

/// Lavaduct opened again while it runs: bring its window back.
pub fn show_main_window<R: Runtime>(app: &AppHandle<R>) {
    if let Some(main) = app.get_webview_window("main") {
        let _ = main.unminimize();
        let _ = main.show();
        let _ = main.set_focus();
    }
}

#[tauri::command]
pub async fn store_button_status(core: State<'_, Core>) -> Result<ButtonStatus, String> {
    core.button_status().await
}

#[tauri::command]
pub async fn store_button_install(core: State<'_, Core>, button: State<'_, ButtonFiles>) -> Result<ButtonStatus, String> {
    core.install_button(&button).await
}

/// `restart_firefox` comes after the user agreed to the restart notice.
#[tauri::command]
pub async fn store_button_remove(
    core: State<'_, Core>,
    button: State<'_, ButtonFiles>,
    restart_firefox: Option<bool>,
) -> Result<ButtonStatus, String> {
    core.remove_button(&button, restart_firefox.unwrap_or(false)).await
}

/// The Chrome Web Store, in the Firefox Lavaduct installs into: the default
/// browser may well be Chrome.
#[tauri::command]
pub async fn store_open(core: State<'_, Core>) -> Result<(), String> {
    let (_, firefox, _) = core.firefox_setup().await?;
    let firefox = firefox.ok_or(crate::convert::NO_FIREFOX)?;
    store_button::open_in_firefox(&firefox, store_button::STORE_URL)
}

/// The oldest store install waiting for the main window.
#[tauri::command]
pub fn store_request_take(inbox: State<'_, Inbox>) -> Option<InstallRequest> {
    inbox.take()
}
