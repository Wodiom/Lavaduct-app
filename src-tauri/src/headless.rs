//! `lavaduct-app --convert <source> [--profile <folder>] [--firefox <binary>]`
//!
//! Converts without opening a window, through the same core, license and
//! persist calls as the Convert screen, and prints one JSON object on stdout:
//! the `ConvertResult` with `"ok": true`, or `{"ok": false, "error": …}`. The
//! log goes to stderr. Exits 0 on success, 1 when the conversion fails and 2
//! on bad arguments. `--profile` and `--firefox` are saved as the app's
//! choices, the way picking them in Settings would.
//!
//! The end-to-end CI drives the installed app through this.

use std::ffi::OsString;
use std::sync::Arc;

use serde_json::json;
use tauri::Manager;

use crate::cli::Runtime;
use crate::commands::AppHost;
use crate::convert::{AppCore, Paths};

const USAGE: &str = "usage: lavaduct-app --convert <file, folder, store link or ID> [--profile <folder>] [--firefox <binary>]";

#[derive(Debug, PartialEq, Eq)]
pub struct Request {
    pub source: String,
    pub profile: Option<String>,
    pub firefox: Option<String>,
}

/// The headless request in the command line, or `None` when it has no
/// `--convert` and the app should open as usual.
pub fn request(args: impl IntoIterator<Item = OsString>) -> Option<Result<Request, String>> {
    let args: Vec<String> = args.into_iter().skip(1).map(|a| a.to_string_lossy().into_owned()).collect();
    if !args.iter().any(|a| a == "--convert") {
        return None;
    }
    let mut source = None;
    let mut profile = None;
    let mut firefox = None;
    let mut rest = args.into_iter();
    while let Some(flag) = rest.next() {
        let slot = match flag.as_str() {
            "--convert" => &mut source,
            "--profile" => &mut profile,
            "--firefox" => &mut firefox,
            other => return Some(Err(format!("unknown argument {other}\n{USAGE}"))),
        };
        match rest.next() {
            Some(value) if !value.is_empty() => *slot = Some(value),
            _ => return Some(Err(format!("{flag} needs a value\n{USAGE}"))),
        }
    }
    Some(source.ok_or_else(|| USAGE.to_string()).map(|source| Request { source, profile, firefox }))
}

/// Runs the request and returns the exit code.
pub fn run(request: Result<Request, String>, mut context: tauri::Context<tauri::Wry>) -> i32 {
    let request = match request {
        Ok(request) => request,
        Err(message) => {
            eprintln!("{message}");
            return 2;
        }
    };
    // An app with no windows: the core needs its paths, resources and state,
    // not a webview.
    context.config_mut().app.windows.clear();
    let app = match tauri::Builder::default().plugin(tauri_plugin_notification::init()).build(context) {
        Ok(app) => app,
        Err(e) => return fail(&format!("Couldn't start Lavaduct: {e}"), &[]),
    };
    let Some(paths) = Paths::platform(&app.config().identifier) else {
        return fail("Lavaduct can't find your home folder.", &[]);
    };
    let resources = app.path().resource_dir().ok();
    let runtime = Runtime::locate(resources.as_deref());
    #[cfg(target_os = "macos")]
    let button =
        crate::store_button::ButtonFiles::locate(resources.as_deref(), &paths.config, &app.package_info().version.to_string());
    let core = AppCore::new(paths, runtime, Arc::new(AppHost(app.handle().clone())));
    crate::license::start(app.handle());
    if (request.firefox.is_some() || request.profile.is_some())
        && let Err(e) = core.set_settings(request.firefox, request.profile, None)
    {
        return fail(&format!("Couldn't save the Firefox choice: {e}"), &[]);
    }

    // The engine runs from its own folder, so a relative path is made whole.
    let source = match std::path::absolute(&request.source) {
        Ok(path) if path.exists() => path.to_string_lossy().into_owned(),
        _ => request.source,
    };
    // As at a windowed launch: Viaduct's add-ons first, so this install
    // doesn't set up an agent while Viaduct's still runs them.
    #[cfg(target_os = "macos")]
    tauri::async_runtime::block_on(core.take_over(&button));
    let outcome = tauri::async_runtime::block_on(core.convert(&source));
    let log = core.log_lines();
    match outcome {
        Ok(result) => {
            for line in &log {
                eprintln!("{line}");
            }
            let mut out = serde_json::to_value(&result).unwrap_or_default();
            out["ok"] = true.into();
            println!("{out}");
            0
        }
        Err(error) => fail(&error, &log),
    }
}

fn fail(error: &str, log: &[String]) -> i32 {
    for line in log {
        eprintln!("{line}");
    }
    println!("{}", json!({ "ok": false, "error": error }));
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(args: &[&str]) -> Option<Result<Request, String>> {
        request(std::iter::once("lavaduct-app").chain(args.iter().copied()).map(OsString::from))
    }

    #[test]
    fn without_convert_the_app_opens() {
        assert_eq!(parse(&[]), None);
        assert_eq!(parse(&["--profile", "/p"]), None);
    }

    #[test]
    fn reads_the_source_and_choices() {
        assert_eq!(
            parse(&["--profile", "/p", "--convert", "gebbhagfogifgggkldgodflihgfeippi", "--firefox", "/ff"]),
            Some(Ok(Request {
                source: "gebbhagfogifgggkldgodflihgfeippi".into(),
                profile: Some("/p".into()),
                firefox: Some("/ff".into()),
            }))
        );
    }

    #[test]
    fn refuses_missing_values_and_strangers() {
        assert!(matches!(parse(&["--convert"]), Some(Err(_))));
        assert!(matches!(parse(&["--convert", ""]), Some(Err(_))));
        assert!(matches!(parse(&["--convert", "x", "--quiet"]), Some(Err(_))));
    }
}
