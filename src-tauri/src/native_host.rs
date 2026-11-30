//! Host mode, for the Add to Firefox button. Firefox starts `lavaduct-app` as
//! `lavaduct-app <host manifest> <add-on id>` for each message the button
//! sends, writes the message to stdin and reads one framed reply from stdout.
//! stdout carries that reply and nothing else.
//!
//! Installs and removals don't wait here: they start the app, or reach the
//! running one through the single-instance plugin, with `--store …`, and the
//! page follows them by polling progress, which comes from the status file the
//! app writes. Nothing in this mode opens a window.

use std::ffi::OsString;
use std::io::{Read, Write};
use std::path::Path;
use std::process::{Command, Stdio};

use serde_json::{Value, json};

use crate::convert::{Paths, is_chrome_id};
use crate::store_button::{self, BUTTON_ID, HOST_NAME, StoreRequest};

/// Firefox caps host-to-browser messages at 1 MB; the same cap applies to input.
const MAX_MESSAGE: usize = 1024 * 1024;

/// Firefox starts the host with its manifest's path, then the add-on's id.
pub fn launched_by_firefox(args: &[OsString]) -> bool {
    let manifest = format!("{HOST_NAME}.json");
    args.len() >= 3
        && args[2] == BUTTON_ID
        && Path::new(&args[1]).file_name().is_some_and(|name| name == manifest.as_str())
}

/// Reads one message: a native-endian u32 length, then that much JSON
/// holding an object. None when the input ends early or holds anything else.
pub fn read_message(input: &mut impl Read) -> Option<Value> {
    let mut header = [0u8; 4];
    input.read_exact(&mut header).ok()?;
    let length = u32::from_ne_bytes(header) as usize;
    if length == 0 || length > MAX_MESSAGE {
        return None;
    }
    let mut body = vec![0u8; length];
    input.read_exact(&mut body).ok()?;
    serde_json::from_slice::<Value>(&body).ok().filter(Value::is_object)
}

pub fn frame(reply: &Value) -> Vec<u8> {
    let json = serde_json::to_vec(reply).unwrap_or_else(|_| b"{}".to_vec());
    let mut framed = (json.len() as u32).to_ne_bytes().to_vec();
    framed.extend(json);
    framed
}

fn rejection(error: &str) -> Value {
    json!({ "state": "unknown", "error": error })
}

/// The answer to one message. `launch` starts the app with a store request.
pub fn handle(message: &Value, config: &Path, launch: impl Fn(&StoreRequest) -> Result<(), String>) -> Value {
    let id = match message["id"].as_str() {
        Some(id) if is_chrome_id(id) => id.to_string(),
        // The id ends up on a command line and in file lookups, so anything
        // but a Chrome Web Store id is turned away.
        _ => return rejection("Not a Chrome Web Store extension id"),
    };
    let request = match message["type"].as_str() {
        Some("install") => StoreRequest::Install {
            id,
            name: message["name"].as_str().map(|n| n.trim().to_string()).filter(|n| !n.is_empty()),
        },
        Some("remove") => StoreRequest::Remove {
            id,
            restart: message["restart"].as_bool() == Some(true),
        },
        Some("progress") => {
            let since = message["since"].as_i64().unwrap_or(0);
            let statuses = store_button::read_statuses(&store_button::status_path(config));
            return store_button::progress_reply(&statuses, &id, since);
        }
        Some("installed") => return json!({ "installed": store_button::store_installed_at(config, &id) }),
        other => return rejection(&format!("Unknown request type: {}", other.unwrap_or("none"))),
    };
    match launch(&request) {
        Ok(()) => json!({ "ok": true }),
        Err(error) => json!({ "ok": false, "error": error }),
    }
}

/// Starts the app with the request, detached from Firefox: Firefox stops the
/// host once it has replied, and on Windows everything the host started goes
/// with it unless it breaks away from Firefox's job.
fn launch(request: &StoreRequest) -> Result<(), String> {
    let program = store_button::host_program().ok_or("Lavaduct can't find itself.")?;
    let mut command = Command::new(program);
    command
        .args(request.args())
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
        const CREATE_BREAKAWAY_FROM_JOB: u32 = 0x0100_0000;
        command.creation_flags(CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB);
        if command.spawn().is_ok() {
            return Ok(());
        }
        // A job that doesn't allow breaking away refuses the flag.
        command.creation_flags(CREATE_NEW_PROCESS_GROUP);
    }
    command
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("Couldn't open Lavaduct: {e}"))
}

/// Answers the one message on stdin and returns the exit code.
pub fn run(identifier: &str) -> i32 {
    let message = read_message(&mut std::io::stdin().lock());
    let reply = match (&message, Paths::platform(identifier)) {
        (None, _) => rejection("Malformed request"),
        (Some(_), None) => rejection("Lavaduct can't find your home folder."),
        (Some(message), Some(paths)) => handle(message, &paths.config, launch),
    };
    let mut out = std::io::stdout().lock();
    let _ = out.write_all(&frame(&reply));
    let _ = out.flush();
    if message.is_some() { 0 } else { 1 }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::convert::{ConversionRecord, History};
    use std::sync::Mutex;

    const ID: &str = "eimadpbcbfnmbkopoojfekhnkhdbieeh";

    fn args(list: &[&str]) -> Vec<OsString> {
        list.iter().map(OsString::from).collect()
    }

    #[test]
    fn knows_when_firefox_started_it() {
        let manifest = "/Users/sam/Library/Application Support/Mozilla/NativeMessagingHosts/com.wodiom.lavaduct.json";
        assert!(launched_by_firefox(&args(&["lavaduct-app", manifest, BUTTON_ID])));
        assert!(launched_by_firefox(&args(&[
            "lavaduct-app.exe",
            r"C:\Users\sam\AppData\Roaming\Lavaduct App\com.wodiom.lavaduct.json",
            BUTTON_ID
        ])) == cfg!(windows));
        assert!(!launched_by_firefox(&args(&["lavaduct-app", manifest, "someone@else"])));
        assert!(!launched_by_firefox(&args(&["lavaduct-app", "/tmp/other.json", BUTTON_ID])));
        assert!(!launched_by_firefox(&args(&["lavaduct-app", "--convert", "x"])));
    }

    #[test]
    fn frames_round_trip_and_bad_input_is_turned_away() {
        let message = json!({ "type": "installed", "id": ID });
        assert_eq!(read_message(&mut frame(&message).as_slice()), Some(message));
        assert_eq!(read_message(&mut [5u8, 0, 0].as_slice()), None);
        assert_eq!(read_message(&mut frame(&json!([1, 2])).as_slice()), None);
        let mut short = frame(&json!({ "type": "x" }));
        short.truncate(short.len() - 1);
        assert_eq!(read_message(&mut short.as_slice()), None);
        let mut huge = ((MAX_MESSAGE + 1) as u32).to_ne_bytes().to_vec();
        huge.extend(b"{}");
        assert_eq!(read_message(&mut huge.as_slice()), None);
    }

    #[test]
    fn installs_and_removals_start_the_app() {
        let tmp = tempfile::tempdir().unwrap();
        let launched = Mutex::new(Vec::new());
        let launch = |r: &StoreRequest| {
            launched.lock().unwrap().push(r.clone());
            Ok(())
        };
        assert_eq!(
            handle(&json!({ "type": "install", "id": ID, "name": " Dark Reader " }), tmp.path(), launch),
            json!({ "ok": true })
        );
        assert_eq!(handle(&json!({ "type": "remove", "id": ID, "restart": true }), tmp.path(), launch), json!({ "ok": true }));
        assert_eq!(
            *launched.lock().unwrap(),
            vec![
                StoreRequest::Install { id: ID.into(), name: Some("Dark Reader".into()) },
                StoreRequest::Remove { id: ID.into(), restart: true },
            ]
        );
        let failing = |_: &StoreRequest| Err("Couldn't open Lavaduct: gone".to_string());
        assert_eq!(handle(&json!({ "type": "install", "id": ID }), tmp.path(), failing)["ok"], false);
    }

    #[test]
    fn answers_installed_from_the_history_and_refuses_strangers() {
        let tmp = tempfile::tempdir().unwrap();
        let never = |_: &StoreRequest| -> Result<(), String> { panic!("nothing should start") };
        assert_eq!(handle(&json!({ "type": "installed", "id": ID }), tmp.path(), never), json!({ "installed": false }));

        let mut history = History::load(tmp.path().join("history.json"));
        let mut record = ConversionRecord::firefox("Dark Reader", "/sources/Dark Reader.crx", "Dark Reader");
        record.store_id = Some(ID.into());
        history.add(record);
        assert_eq!(handle(&json!({ "type": "installed", "id": ID }), tmp.path(), never), json!({ "installed": true }));

        assert_eq!(handle(&json!({ "type": "install", "id": "../../x" }), tmp.path(), never)["state"], "unknown");
        assert_eq!(handle(&json!({ "type": "open", "id": ID }), tmp.path(), never)["state"], "unknown");
        assert_eq!(handle(&json!({ "type": "progress", "id": ID, "since": 0 }), tmp.path(), never), json!({ "state": "waiting" }));
    }
}
