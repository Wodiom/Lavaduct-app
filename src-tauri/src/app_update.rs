//! Updates to Lavaduct itself, from the `latest.json` the release workflow
//! publishes on GitHub Releases, signed with the Tauri updater key.
//!
//! At launch the app checks quietly and emits "app-update-available" with an
//! `AppUpdate` when there's a newer version. Nothing installs until the user
//! says so through `app_update_install`, which emits "app-update-progress"
//! while it downloads and then restarts into the new version.

use std::sync::Mutex;

use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager, Runtime, State};
use tauri_plugin_updater::{Update, UpdaterExt};

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AppUpdate {
    pub version: String,
    pub current_version: String,
    pub notes: Option<String>,
    /// RFC 3339, when the release says.
    pub date: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Downloaded {
    pub downloaded: u64,
    pub total: Option<u64>,
}

/// The update the last check found, which `app_update_install` installs.
#[derive(Default)]
pub struct Pending(Mutex<Option<Update>>);

fn describe(update: &Update) -> AppUpdate {
    AppUpdate {
        version: update.version.clone(),
        current_version: update.current_version.clone(),
        notes: update.body.clone().filter(|n| !n.trim().is_empty()),
        date: update.raw_json.get("pub_date").and_then(|d| d.as_str()).map(String::from),
    }
}

async fn check<R: Runtime>(app: &AppHandle<R>) -> Result<Option<AppUpdate>, String> {
    let found = app
        .updater()
        .map_err(|e| e.to_string())?
        .check()
        .await
        .map_err(|e| format!("Couldn't check for updates: {e}"))?;
    let described = found.as_ref().map(describe);
    *app.state::<Pending>().0.lock().unwrap() = found;
    Ok(described)
}

/// The quiet launch check. A failure (offline, no release yet) stays quiet.
pub fn check_at_launch<R: Runtime>(app: &AppHandle<R>) {
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        if let Ok(Some(update)) = check(&app).await {
            let _ = app.emit("app-update-available", update);
        }
    });
}

/// A newer version, or `null` when this one is current.
#[tauri::command]
pub async fn app_update_check<R: Runtime>(app: AppHandle<R>) -> Result<Option<AppUpdate>, String> {
    check(&app).await
}

/// Downloads and installs the update the last check found, then restarts.
/// On Windows the installer takes over and the app quits as it starts.
#[tauri::command]
pub async fn app_update_install<R: Runtime>(app: AppHandle<R>, pending: State<'_, Pending>) -> Result<(), String> {
    let update = pending.0.lock().unwrap().take();
    let update = match update {
        Some(update) => update,
        None => {
            check(&app).await?;
            pending.0.lock().unwrap().take().ok_or("Lavaduct is up to date.")?
        }
    };
    let mut downloaded = 0u64;
    let progress = app.clone();
    update
        .download_and_install(
            move |chunk, total| {
                downloaded += chunk as u64;
                let _ = progress.emit("app-update-progress", Downloaded { downloaded, total });
            },
            || {},
        )
        .await
        .map_err(|e| format!("Couldn't install the update: {e}"))?;
    app.restart()
}
