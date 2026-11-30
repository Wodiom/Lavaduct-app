mod app_update;
mod cli;
mod commands;
mod convert;
mod free_plan;
mod headless;
mod license;
mod native_host;
mod persist;
mod store_button;
mod updater;
mod window;

use std::sync::Arc;

use tauri::Manager;

use crate::cli::Runtime;
use crate::convert::{AppCore, FreeHistory, Paths};
use crate::store_button::{ButtonFiles, Inbox, StoreRequest};

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let context = tauri::generate_context!();
    // Firefox starting the Add to Firefox button's native host: answer one
    // message and leave, before anything of the app starts.
    let args: Vec<std::ffi::OsString> = std::env::args_os().collect();
    if native_host::launched_by_firefox(&args) {
        std::process::exit(native_host::run(&context.config().identifier));
    }
    if let Some(request) = headless::request(args) {
        std::process::exit(headless::run(request, context));
    }
    tauri::Builder::default()
        // First, so a second launch hands over its command line and quits
        // before anything else starts.
        .plugin(tauri_plugin_single_instance::init(|app, argv, _cwd| {
            match StoreRequest::parse(&argv) {
                Some(request) => commands::accept_store_request(app, request),
                None => commands::show_main_window(app),
            }
        }))
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(app_update::Pending::default())
        .manage(Inbox::default())
        .setup(|app| {
            let material = app
                .get_webview_window("main")
                .map(|main| window::apply_material(&main))
                .unwrap_or(window::Material::Solid);
            app.manage(window::WindowMaterial(material));

            let paths = Paths::platform(&app.config().identifier).ok_or("Lavaduct can't find your home folder.")?;
            let resources = app.path().resource_dir().ok();
            let runtime = Runtime::locate(resources.as_deref());
            let button = ButtonFiles::locate(resources.as_deref(), &paths.config, &app.package_info().version.to_string());
            let core = Arc::new(AppCore::new(
                paths,
                runtime,
                Arc::new(commands::AppHost(app.handle().clone())),
            ));
            app.manage(core.clone());
            app.manage(button.clone());
            // Loads the license before anything asks it.
            free_plan::start(app.handle(), Arc::new(FreeHistory(core.clone())));
            tauri::async_runtime::spawn({
                let core = core.clone();
                async move {
                    #[cfg(target_os = "macos")]
                    core.take_over(&button).await;
                    core.sync_button(&button).await;
                }
            });
            tauri::async_runtime::spawn(core.run_background());
            if !cfg!(debug_assertions) {
                app_update::check_at_launch(app.handle());
            }
            // Opened by the store page's button.
            let argv: Vec<String> = std::env::args().collect();
            if let Some(request) = StoreRequest::parse(&argv) {
                commands::accept_store_request(app.handle(), request);
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            window::window_material,
            commands::convert,
            commands::convert_cancel,
            commands::convert_log,
            commands::source_icon,
            commands::installed_list,
            commands::addon_remove,
            commands::addon_update,
            commands::firefox_setup,
            commands::settings_set,
            commands::agent_status,
            commands::agent_restart,
            commands::engine_status,
            commands::engine_update,
            commands::store_button_status,
            commands::store_button_install,
            commands::store_button_remove,
            commands::store_open,
            commands::store_request_take,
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
