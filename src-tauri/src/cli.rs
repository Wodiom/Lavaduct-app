//! Runs the bundled Node with the viaduct CLI, persist.mjs or npm, streaming
//! their output line by line, with cancel and timeout.

use std::ffi::OsString;
use std::io;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, BufReader};
use tokio::process::{Child, Command};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;

/// Where the bundled runtime lives inside the app's resources:
/// `node/node[.exe]`, `node/npm/bin/npm-cli.js` and `firefox/persist.mjs`,
/// as scripts/fetch-node.mjs and scripts/bundle-persist.mjs lay them out.
#[derive(Clone, Debug, Default)]
pub struct Runtime {
    pub node: Option<PathBuf>,
    pub npm_cli: Option<PathBuf>,
    pub persist: Option<PathBuf>,
}

impl Runtime {
    /// The runtime in `resources`. A dev build that skipped fetch-node falls
    /// back to a Node on PATH, as the Mac app does with an unfetched build.
    pub fn locate(resources: Option<&Path>) -> Self {
        // Tauri canonicalizes the exe path, so on Windows resource_dir comes
        // back as \\?\C:\…, and Node can't load a main script from a path like that.
        let resources = resources.map(dunce::simplified);
        let file = |rel: &str| {
            resources
                .map(|dir| dir.join(rel))
                .filter(|path| path.is_file())
        };
        let bundled_node = file(if cfg!(windows) { "node/node.exe" } else { "node/node" });
        let node = bundled_node.clone().or_else(|| find_on_path("node"));
        let npm_cli = file("node/npm/bin/npm-cli.js").or_else(|| {
            // A system Node keeps npm beside itself: lib/node_modules/npm on
            // Unix, node_modules/npm on Windows.
            let bin = dunce::canonicalize(node.as_ref()?).ok()?.parent()?.to_path_buf();
            [
                bin.join("../lib/node_modules/npm/bin/npm-cli.js"),
                bin.join("node_modules/npm/bin/npm-cli.js"),
            ]
            .into_iter()
            .find(|path| path.is_file())
        });
        Runtime {
            node,
            npm_cli,
            persist: file("firefox/persist.mjs"),
        }
    }
}

/// `name` on PATH, with Windows' executable extensions tried too.
pub fn find_on_path(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    let names: Vec<String> = if cfg!(windows) {
        vec![format!("{name}.exe"), format!("{name}.cmd"), name.to_string()]
    } else {
        vec![name.to_string()]
    };
    std::env::split_paths(&path)
        .flat_map(|dir| names.iter().map(move |n| dir.join(n)))
        .find(|candidate| candidate.is_file())
}

/// Which pipe a line came from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stream {
    Stdout,
    Stderr,
}

/// A process to start.
#[derive(Clone, Debug)]
pub struct Spec {
    pub program: PathBuf,
    pub args: Vec<OsString>,
    pub cwd: Option<PathBuf>,
    pub env: Vec<(OsString, OsString)>,
}

impl Spec {
    /// `node <script> <args…>`.
    pub fn node(node: &Path, script: &Path, args: impl IntoIterator<Item = impl Into<OsString>>) -> Self {
        let mut all: Vec<OsString> = vec![script.as_os_str().to_owned()];
        all.extend(args.into_iter().map(Into::into));
        Spec {
            program: node.to_path_buf(),
            args: all,
            cwd: None,
            env: Vec::new(),
        }
    }

    pub fn cwd(mut self, dir: impl Into<PathBuf>) -> Self {
        self.cwd = Some(dir.into());
        self
    }

    pub fn env(mut self, key: impl Into<OsString>, value: impl Into<OsString>) -> Self {
        self.env.push((key.into(), value.into()));
        self
    }
}

/// How a run is watched.
#[derive(Clone, Debug, Default)]
pub struct Watch {
    /// Stopped and reported as `Ending::TimedOut` past this.
    pub timeout: Option<Duration>,
    /// Stopped and reported as `Ending::Cancelled` once this fires.
    pub cancel: Option<CancellationToken>,
    /// Keep stdout as bytes instead of streaming it as lines. Persist answers
    /// with one JSON document there.
    pub capture_stdout: bool,
}

/// How a run ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Ending {
    /// The exit code; a process killed by a signal reads as `128 + signal`,
    /// the shell's convention.
    Exited(i32),
    Cancelled,
    TimedOut,
}

#[derive(Debug)]
pub struct Finished {
    pub ending: Ending,
    /// stdout when `Watch::capture_stdout` was set, else empty.
    pub stdout: Vec<u8>,
}

enum Event {
    Line(Stream, String),
    Stdout(Vec<u8>),
}

/// Start `spec` and stream its lines, ANSI colour removed, to `on_line` in
/// the order they arrive. Returns once the process has exited and both pipes
/// are drained, or after it was stopped for a cancel or the timeout. A stop
/// takes the whole process tree: the viaduct CLI runs its engine as a child.
pub async fn run(spec: &Spec, watch: Watch, mut on_line: impl FnMut(Stream, &str) + Send) -> io::Result<Finished> {
    let mut command = Command::new(&spec.program);
    command
        .args(&spec.args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        // Plain lines: the log is read, not shown in a terminal.
        .env("NO_COLOR", "1")
        .env("FORCE_COLOR", "0");
    for (key, value) in &spec.env {
        command.env(key, value);
    }
    if let Some(dir) = &spec.cwd {
        command.current_dir(dir);
    }
    #[cfg(unix)]
    command.process_group(0);
    #[cfg(windows)]
    command.creation_flags(CREATE_NO_WINDOW);

    let mut child = command.spawn()?;
    let (tx, mut rx) = mpsc::unbounded_channel();
    let stdout = child.stdout.take().expect("stdout is piped");
    let stderr = child.stderr.take().expect("stderr is piped");
    let readers = [
        if watch.capture_stdout {
            tokio::spawn(collect(stdout, tx.clone()))
        } else {
            tokio::spawn(lines(stdout, Stream::Stdout, tx.clone()))
        },
        tokio::spawn(lines(stderr, Stream::Stderr, tx)),
    ];

    let cancel = watch.cancel.clone().unwrap_or_default();
    let deadline = async {
        match watch.timeout {
            Some(limit) => tokio::time::sleep(limit).await,
            None => std::future::pending().await,
        }
    };
    tokio::pin!(deadline);

    let mut stdout_bytes = Vec::new();
    let mut stopped = None;
    loop {
        tokio::select! {
            event = rx.recv() => match event {
                Some(Event::Line(stream, line)) => on_line(stream, &strip_ansi(&line)),
                Some(Event::Stdout(bytes)) => stdout_bytes = bytes,
                None => break,
            },
            _ = cancel.cancelled(), if stopped.is_none() => {
                stopped = Some(Ending::Cancelled);
                stop_tree(&mut child).await;
            }
            _ = &mut deadline, if stopped.is_none() => {
                stopped = Some(Ending::TimedOut);
                stop_tree(&mut child).await;
            }
        }
    }
    for reader in readers {
        let _ = reader.await;
    }
    let status = child.wait().await?;
    let ending = stopped.unwrap_or_else(|| Ending::Exited(exit_code(status)));
    Ok(Finished {
        ending,
        stdout: stdout_bytes,
    })
}

#[cfg(windows)]
const CREATE_NO_WINDOW: u32 = 0x0800_0000;

fn exit_code(status: std::process::ExitStatus) -> i32 {
    if let Some(code) = status.code() {
        return code;
    }
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        if let Some(signal) = status.signal() {
            return 128 + signal;
        }
    }
    -1
}

async fn lines(pipe: impl AsyncRead + Unpin, stream: Stream, tx: mpsc::UnboundedSender<Event>) {
    let mut reader = BufReader::new(pipe);
    let mut buf = Vec::new();
    loop {
        buf.clear();
        match reader.read_until(b'\n', &mut buf).await {
            Ok(0) | Err(_) => return,
            Ok(_) => {
                let text = String::from_utf8_lossy(&buf);
                let line = text.trim_end_matches(['\n', '\r']).to_string();
                if tx.send(Event::Line(stream, line)).is_err() {
                    return;
                }
            }
        }
    }
}

async fn collect(mut pipe: impl AsyncRead + Unpin, tx: mpsc::UnboundedSender<Event>) {
    let mut bytes = Vec::new();
    let _ = pipe.read_to_end(&mut bytes).await;
    let _ = tx.send(Event::Stdout(bytes));
}

/// Ask the process group to end, then force it after a grace period. The
/// viaduct CLI passes SIGTERM on to its engine, which winds down on its own.
#[cfg(unix)]
async fn stop_tree(child: &mut Child) {
    let Some(pid) = child.id() else { return };
    let group = -(pid as i32);
    // SAFETY: kill(2) with a negative pid signals the process group we made
    // for this child with process_group(0); it touches no memory.
    unsafe { libc::kill(group, libc::SIGTERM) };
    let _ = tokio::time::timeout(Duration::from_secs(3), child.wait()).await;
    // Whatever didn't end by now, the leader's children included, is forced.
    // SAFETY: as above.
    unsafe { libc::kill(group, libc::SIGKILL) };
}

/// Windows has no signal to ask with, so the tree goes at once.
#[cfg(windows)]
async fn stop_tree(child: &mut Child) {
    if let Some(pid) = child.id() {
        let _ = Command::new("taskkill")
            .args(["/PID", &pid.to_string(), "/T", "/F"])
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .creation_flags(CREATE_NO_WINDOW)
            .status()
            .await;
    }
    let _ = child.kill().await;
}

/// Remove the CSI escape sequences the CLI colours its output with.
pub fn strip_ansi(line: &str) -> String {
    if !line.contains("\u{1b}[") {
        return line.to_string();
    }
    let mut out = String::with_capacity(line.len());
    let mut chars = line.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\u{1b}' && chars.peek() == Some(&'[') {
            chars.next();
            // Parameters and intermediates run until a final byte in @…~.
            for next in chars.by_ref() {
                if ('@'..='~').contains(&next) {
                    break;
                }
            }
        } else {
            out.push(c);
        }
    }
    out
}

/// The CLI's own failure text, recognised by the `✗` it prefixes errors
/// with. Nil for anything else, so progress lines never pass for a reason.
pub fn error_reason(line: &str) -> Option<&str> {
    let text = line.trim().strip_prefix('✗')?.trim();
    (!text.is_empty()).then_some(text)
}

/// A conversion's phase, from the Mac app's ConvertPhase, as far as a Firefox
/// run goes: the CLI prints unpacking and staging lines; installing is the
/// app's own step when it hands the add-on to persist.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Phase {
    Extracting,
    Staging,
}

impl Phase {
    /// The phase a stripped CLI line moves a Firefox run to, if any.
    pub fn detect(line: &str) -> Option<Phase> {
        if line.contains("Extracting ") {
            return Some(Phase::Extracting);
        }
        if line.contains("Loaded \"") || line.contains("Staging clean") {
            return Some(Phase::Staging);
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use std::time::Instant;

    /// A Node script that prints the given lines the way the CLI does.
    fn script(dir: &Path, body: &str) -> PathBuf {
        let path = dir.join("fake-cli.mjs");
        std::fs::write(&path, body).unwrap();
        path
    }

    fn node() -> Option<PathBuf> {
        let runtime = Runtime::locate(Some(&Path::new(env!("CARGO_MANIFEST_DIR")).join("resources")));
        if runtime.node.is_none() {
            eprintln!("no node to run the fake CLI with; skipping");
        }
        runtime.node
    }

    #[test]
    fn firefox_run_moves_through_unpacking_and_converting() {
        assert_eq!(Phase::detect("› Extracting Dark Reader.crx …"), Some(Phase::Extracting));
        assert_eq!(Phase::detect(r#"✓ Loaded "Dark Reader" (MV3)"#), Some(Phase::Staging));
        assert_eq!(Phase::detect("› Staging clean extension assets …"), Some(Phase::Staging));
        // The app sets installing itself.
        assert_eq!(Phase::detect("✓ Installed → /profiles/a"), None);
    }

    #[test]
    fn error_reason_is_only_a_cross_line() {
        assert_eq!(error_reason("✗ The extension is ad-hoc"), Some("The extension is ad-hoc"));
        assert_eq!(error_reason("  ✗   spaced  "), Some("spaced"));
        assert_eq!(error_reason("✗"), None);
        assert_eq!(error_reason("✓ Done."), None);
        assert_eq!(error_reason("› Staging clean extension assets …"), None);
    }

    #[test]
    fn strips_colour_codes() {
        assert_eq!(strip_ansi("\u{1b}[31m✗\u{1b}[0m failed"), "✗ failed");
        assert_eq!(strip_ansi("\u{1b}[1;32m✓ ok\u{1b}[39;22m"), "✓ ok");
        assert_eq!(strip_ansi("plain"), "plain");
        assert_eq!(strip_ansi("cut off \u{1b}[3"), "cut off ");
    }

    #[cfg(windows)]
    #[test]
    fn node_runs_scripts_found_through_a_verbatim_resource_dir() {
        let Some(node) = node() else { return };
        let tmp = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(tmp.path().join("firefox")).unwrap();
        std::fs::write(tmp.path().join("firefox").join("persist.mjs"), "console.log('ran')").unwrap();
        // What Tauri's resource_dir returns on Windows.
        let verbatim = std::fs::canonicalize(tmp.path()).unwrap();
        assert!(verbatim.to_string_lossy().starts_with(r"\\?\"));
        let persist = Runtime::locate(Some(&verbatim)).persist.unwrap();
        let out = std::process::Command::new(node).arg(&persist).output().unwrap();
        assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "ran", "{}", String::from_utf8_lossy(&out.stderr));
    }

    #[tokio::test]
    async fn streams_both_pipes_line_by_line() {
        let Some(node) = node() else { return };
        let dir = tempfile::tempdir().unwrap();
        let cli = script(
            dir.path(),
            r#"
            console.log("› Extracting Dark Reader.crx …");
            console.error("\u001b[31m✗\u001b[0m warning on stderr");
            process.stdout.write("no trailing newline");
            process.exitCode = 3;
            "#,
        );
        let seen = Arc::new(Mutex::new(Vec::new()));
        let sink = seen.clone();
        let done = run(&Spec::node(&node, &cli, ["--browser", "firefox"]), Watch::default(), move |stream, line| {
            sink.lock().unwrap().push((stream, line.to_string()))
        })
        .await
        .unwrap();
        assert_eq!(done.ending, Ending::Exited(3));
        let seen = seen.lock().unwrap();
        assert!(seen.contains(&(Stream::Stdout, "› Extracting Dark Reader.crx …".into())));
        assert!(seen.contains(&(Stream::Stderr, "✗ warning on stderr".into())));
        assert!(seen.contains(&(Stream::Stdout, "no trailing newline".into())));
    }

    #[tokio::test]
    async fn captures_stdout_whole_and_streams_stderr() {
        let Some(node) = node() else { return };
        let dir = tempfile::tempdir().unwrap();
        let cli = script(dir.path(), r#"console.error("✓ Kept"); console.log(JSON.stringify({ok: true}));"#);
        let mut lines = Vec::new();
        let watch = Watch {
            capture_stdout: true,
            ..Watch::default()
        };
        let done = run(&Spec::node(&node, &cli, Vec::<OsString>::new()), watch, |stream, line| {
            lines.push((stream, line.to_string()))
        })
        .await
        .unwrap();
        assert_eq!(done.ending, Ending::Exited(0));
        assert_eq!(String::from_utf8(done.stdout).unwrap(), "{\"ok\":true}\n");
        assert_eq!(lines, vec![(Stream::Stderr, "✓ Kept".to_string())]);
    }

    #[tokio::test]
    async fn cancel_stops_the_run_and_its_children() {
        let Some(node) = node() else { return };
        let dir = tempfile::tempdir().unwrap();
        // Like the viaduct CLI: a parent that runs the real work as a child.
        let cli = script(
            dir.path(),
            r#"
            import { spawn } from "node:child_process";
            const child = spawn(process.execPath, ["-e", "console.log('child ' + process.pid); setInterval(() => {}, 1000)"], { stdio: "inherit" });
            setInterval(() => {}, 1000);
            "#,
        );
        let cancel = CancellationToken::new();
        let trigger = cancel.clone();
        let child_pid = Arc::new(Mutex::new(None));
        let pid_sink = child_pid.clone();
        let started = Instant::now();
        let watch = Watch {
            cancel: Some(cancel),
            ..Watch::default()
        };
        let done = run(&Spec::node(&node, &cli, Vec::<OsString>::new()), watch, move |_, line| {
            if let Some(pid) = line.strip_prefix("child ") {
                *pid_sink.lock().unwrap() = pid.parse::<u32>().ok();
                trigger.cancel();
            }
        })
        .await
        .unwrap();
        assert_eq!(done.ending, Ending::Cancelled);
        assert!(started.elapsed() < Duration::from_secs(10));
        let pid = child_pid.lock().unwrap().expect("the child printed its pid");
        assert!(!process_alive(pid), "the engine child outlived the cancel");
    }

    #[tokio::test]
    async fn timeout_stops_a_run_that_hangs() {
        let Some(node) = node() else { return };
        let dir = tempfile::tempdir().unwrap();
        let cli = script(dir.path(), "setInterval(() => {}, 1000);");
        let watch = Watch {
            timeout: Some(Duration::from_millis(300)),
            ..Watch::default()
        };
        let done = run(&Spec::node(&node, &cli, Vec::<OsString>::new()), watch, |_, _| {}).await.unwrap();
        assert_eq!(done.ending, Ending::TimedOut);
    }

    #[cfg(unix)]
    fn process_alive(pid: u32) -> bool {
        // A zombie still answers kill(0) until reaped, but its parent is gone
        // too, so give init a moment to reap it.
        for _ in 0..50 {
            // SAFETY: signal 0 only checks that the process exists.
            if unsafe { libc::kill(pid as i32, 0) } != 0 {
                return false;
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        true
    }

    #[cfg(windows)]
    fn process_alive(pid: u32) -> bool {
        let out = std::process::Command::new("tasklist")
            .args(["/FI", &format!("PID eq {pid}"), "/NH"])
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout).contains(&pid.to_string())
    }
}
