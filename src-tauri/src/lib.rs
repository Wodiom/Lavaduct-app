mod app_update;
mod cli;
mod commands;
mod convert;
mod free_plan;
mod headless;
mod license;
mod persist;
mod updater;
mod window;

use std::sync::Arc;

use tauri::Manager;

use crate::cli::Runtime;
use crate::convert::{AppCore, FreeHistory, Paths};

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let context = tauri::generate_context!();
    if let Some(request) = headless::request(std::env::args_os()) {
        std::process::exit(headless::run(request, context));
    }
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(app_update::Pending::default())
        .setup(|app| {
            let material = app
                .get_webview_window("main")
                .map(|main| window::apply_material(&main))
                .unwrap_or(window::Material::Solid);
            app.manage(window::WindowMaterial(material));

            let paths = Paths::platform(&app.config().identifier).ok_or("Lavaduct can't find your home folder.")?;
            let runtime = Runtime::locate(app.path().resource_dir().ok().as_deref());
            let core = Arc::new(AppCore::new(
                paths,
                runtime,
                Arc::new(commands::AppHost(app.handle().clone())),
            ));
            app.manage(core.clone());
            // Loads the license before anything asks it.
            free_plan::start(app.handle(), Arc::new(FreeHistory(core.clone())));
            #[cfg(target_os = "macos")]
            tauri::async_runtime::spawn({
                let core = core.clone();
                async move { core.take_over().await }
            });
            tauri::async_runtime::spawn(core.run_background());
            if !cfg!(debug_assertions) {
                app_update::check_at_launch(app.handle());
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            window::window_material,
            commands::convert,
            commands::convert_cancel,
            commands::convert_log,
            commands::installed_list,
            commands::addon_remove,
            commands::addon_update,
            commands::firefox_setup,
            commands::settings_set,
            commands::agent_status,
            commands::agent_restart,
            commands::engine_status,
            commands::engine_update,
            license::license_status,
            license::license_activate,
            license::license_deactivate,
            license::checkout_url,
            app_update::app_update_check,
            app_update::app_update_install,
        ])
        .run(context)
        .expect("error while running tauri application");
}
