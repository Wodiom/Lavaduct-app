mod cli;
mod commands;
mod convert;
mod free_plan;
mod license;
mod persist;
mod updater;
mod window;

use tauri::Manager;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .setup(|app| {
            let material = app
                .get_webview_window("main")
                .map(|main| window::apply_material(&main))
                .unwrap_or(window::Material::Solid);
            app.manage(window::WindowMaterial(material));
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![window::window_material])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
