//! Client for persist.mjs: install, uninstall, list, status and profiles.
//!
//! Unlike Viaduct for Mac, which ran the agent from its own login item, here
//! persist installs and removes its agent itself (a LaunchAgent on macOS, a
//! systemd user unit or XDG autostart entry on Linux, a Run key on Windows),
//! so persist runs without `LAVADUCT_PERSIST_AGENT=external`.
//!
//! On a Mac, Lavaduct shares persist's state folder with Viaduct 1.5, so the
//! add-ons Viaduct kept carry over. Viaduct's agent loads them from the same
//! list, and two agents would load every add-on twice, so nothing here
//! installs an agent while Viaduct's runs (see `agent::viaduct_running`).

use std::ffi::OsString;
use std::fmt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;

use crate::cli::{self, Ending, Spec, Stream, Watch};

/// What persist answers after an install or uninstall.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PersistResult {
    pub id: String,
    pub name: String,
    pub version: String,
    pub profile_path: String,
    /// True when the add-on only arrives the next time Firefox starts.
    pub pending: bool,
}

/// One add-on persist keeps loading, as `persist list` reports it.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PersistAddon {
    pub id: String,
    pub name: String,
    pub version: String,
    pub profile_path: String,
    pub dir: String,
    pub firefox: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct PersistStatus {
    pub agent: AgentState,
    pub profiles: Vec<ProfileLoad>,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct AgentState {
    pub running: bool,
    pub pid: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProfileLoad {
    pub profile_path: String,
    /// Persist writes `toISOString()`, milliseconds included.
    pub last_load: Option<DateTime<Utc>>,
    pub last_error: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct PersistProfiles {
    pub firefoxes: Vec<FirefoxInstall>,
    pub profiles: Vec<FirefoxProfile>,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct FirefoxInstall {
    pub channel: String,
    pub version: String,
    /// The Firefox binary, which is what `--firefox` takes.
    pub path: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FirefoxProfile {
    pub name: String,
    pub path: String,
    pub is_default: bool,
    pub in_use: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PersistError {
    RuntimeMissing,
    Failed(String),
    UnreadableOutput(String),
}

impl fmt::Display for PersistError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            PersistError::RuntimeMissing => {
                f.write_str("Firefox support is missing from this copy of Lavaduct. Download Lavaduct again.")
            }
            PersistError::Failed(message) => f.write_str(message),
            PersistError::UnreadableOutput(raw) => {
                f.write_str("Lavaduct couldn't read Firefox's answer.")?;
                if raw.is_empty() { Ok(()) } else { write!(f, "\n{raw}") }
            }
        }
    }
}

impl std::error::Error for PersistError {}

impl PersistError {
    /// Persist refused because Firefox has the profile open and would have to
    /// restart, which `--no-firefox-restart` ruled out. Its message is the
    /// only sign of that.
    pub fn needs_firefox_restart(&self) -> bool {
        matches!(self, PersistError::Failed(message) if message.contains("has to restart"))
    }
}

pub fn install_arguments(staged: &Path, profile: Option<&str>, firefox: &str, restart: bool, launch: bool) -> Vec<OsString> {
    let mut args: Vec<OsString> = vec!["install".into(), staged.as_os_str().to_owned()];
    if let Some(profile) = profile {
        args.extend(["--profile".into(), profile.into()]);
    }
    args.extend(["--firefox".into(), firefox.into(), "--json".into()]);
    if !restart {
        args.push("--no-firefox-restart".into());
    }
    if !launch {
        args.push("--no-launch".into());
    }
    args
}

pub fn uninstall_arguments(id: &str, profile: Option<&str>, restart: bool) -> Vec<OsString> {
    let mut args: Vec<OsString> = vec!["uninstall".into(), id.into()];
    if let Some(profile) = profile {
        args.extend(["--profile".into(), profile.into()]);
    }
    args.push("--json".into());
    if !restart {
        args.push("--no-firefox-restart".into());
    }
    args
}

#[derive(Deserialize)]
struct Outcome {
    ok: bool,
    error: Option<String>,
}

#[derive(Deserialize)]
struct AddonList {
    addons: Vec<PersistAddon>,
}

/// Reads install/uninstall's answer from the last line of stdout. Only an
/// explicit `"ok":true` counts as success.
pub fn decode_outcome(stdout: &[u8]) -> Result<PersistResult, PersistError> {
    let text = String::from_utf8_lossy(stdout);
    let raw = || PersistError::UnreadableOutput(text.trim().to_string());
    let line = text.lines().rev().find(|l| !l.trim().is_empty()).ok_or_else(raw)?;
    let outcome: Outcome = serde_json::from_str(line).map_err(|_| raw())?;
    if !outcome.ok {
        return Err(outcome.error.map(PersistError::Failed).ok_or_else(raw)?);
    }
    serde_json::from_str(line).map_err(|_| raw())
}

pub fn decode_list(stdout: &[u8]) -> Result<Vec<PersistAddon>, PersistError> {
    decode::<AddonList>(stdout).map(|list| list.addons)
}

pub fn decode<T: for<'de> Deserialize<'de>>(stdout: &[u8]) -> Result<T, PersistError> {
    serde_json::from_slice(stdout)
        .map_err(|_| PersistError::UnreadableOutput(String::from_utf8_lossy(stdout).trim().to_string()))
}

/// The persist commands, behind a trait so tests can stand in a fake.
pub trait Client: Send + Sync + 'static {
    /// `log` gets persist's stderr lines; only the install the user is
    /// watching passes one.
    fn install(
        &self,
        staged: &Path,
        profile: Option<&str>,
        firefox: &str,
        restart: bool,
        launch: bool,
        log: Option<&(dyn Fn(&str) + Send + Sync)>,
    ) -> impl Future<Output = Result<PersistResult, PersistError>> + Send;
    fn uninstall(&self, id: &str, profile: Option<&str>, restart: bool) -> impl Future<Output = Result<PersistResult, PersistError>> + Send;
    fn list(&self) -> impl Future<Output = Result<Vec<PersistAddon>, PersistError>> + Send;
    fn status(&self) -> impl Future<Output = Result<PersistStatus, PersistError>> + Send;
    fn profiles(&self, firefox: Option<&str>) -> impl Future<Output = Result<PersistProfiles, PersistError>> + Send;
}

/// Runs the bundled persist.mjs on the bundled node and reads its JSON answers.
#[derive(Clone, Debug)]
pub struct NodePersist {
    pub node: Option<PathBuf>,
    pub script: Option<PathBuf>,
}

/// Read-only commands answer at once; one that doesn't is stuck.
const QUERY_TIMEOUT: Duration = Duration::from_secs(60);

struct Ran {
    code: i32,
    stdout: Vec<u8>,
    last_error: Option<String>,
}

impl NodePersist {
    async fn run(&self, args: Vec<OsString>, timeout: Option<Duration>, log: Option<&(dyn Fn(&str) + Send + Sync)>) -> Result<Ran, PersistError> {
        let (Some(node), Some(script)) = (&self.node, &self.script) else {
            return Err(PersistError::RuntimeMissing);
        };
        let mut spec = Spec::node(node, script, args);
        if let Some(dir) = script.parent() {
            spec = spec.cwd(dir);
        }
        let watch = Watch {
            timeout,
            capture_stdout: true,
            ..Watch::default()
        };
        let mut last_error = None;
        let finished = cli::run(&spec, watch, |stream, line| {
            if stream != Stream::Stderr || line.trim().is_empty() {
                return;
            }
            if let Some(log) = log {
                log(line.trim());
            }
            if let Some(reason) = cli::error_reason(line) {
                last_error = Some(reason.to_string());
            }
        })
        .await
        .map_err(|_| PersistError::RuntimeMissing)?;
        match finished.ending {
            Ending::Exited(code) => Ok(Ran {
                code,
                stdout: finished.stdout,
                last_error,
            }),
            Ending::TimedOut => Err(PersistError::Failed("Firefox support stopped answering. Try again.".into())),
            Ending::Cancelled => Err(PersistError::Failed("Firefox support was stopped.".into())),
        }
    }

    /// Runs a read-only command and returns its stdout, or fails when it did.
    async fn query(&self, args: &[&str]) -> Result<Vec<u8>, PersistError> {
        let ran = self.run(args.iter().map(OsString::from).collect(), Some(QUERY_TIMEOUT), None).await?;
        if ran.code != 0 {
            return Err(PersistError::Failed(
                ran.last_error.unwrap_or_else(|| format!("Firefox support stopped with code {}.", ran.code)),
            ));
        }
        Ok(ran.stdout)
    }
}

impl Client for NodePersist {
    async fn install(
        &self,
        staged: &Path,
        profile: Option<&str>,
        firefox: &str,
        restart: bool,
        launch: bool,
        log: Option<&(dyn Fn(&str) + Send + Sync)>,
    ) -> Result<PersistResult, PersistError> {
        // Persist sets up its own agent with every install.
        if agent::viaduct_running() {
            return Err(PersistError::Failed(agent::VIADUCT_KEEPS_ADDONS.into()));
        }
        // Exit 1 carries `"ok":false` with persist's own message, so the
        // status code alone says nothing useful.
        let ran = self.run(install_arguments(staged, profile, firefox, restart, launch), None, log).await?;
        decode_outcome(&ran.stdout)
    }

    async fn uninstall(&self, id: &str, profile: Option<&str>, restart: bool) -> Result<PersistResult, PersistError> {
        let ran = self.run(uninstall_arguments(id, profile, restart), None, None).await?;
        decode_outcome(&ran.stdout)
    }

    async fn list(&self) -> Result<Vec<PersistAddon>, PersistError> {
        decode_list(&self.query(&["list", "--json"]).await?)
    }

    async fn status(&self) -> Result<PersistStatus, PersistError> {
        decode(&self.query(&["status", "--json"]).await?)
    }

    async fn profiles(&self, firefox: Option<&str>) -> Result<PersistProfiles, PersistError> {
        let mut args = vec!["profiles", "--json"];
        if let Some(firefox) = firefox {
            args.extend(["--firefox", firefox]);
        }
        decode(&self.query(&args).await?)
    }
}

/// Every persist call goes through here, one at a time. Persist saves its
/// list of kept add-ons without a lock, so two calls at once can lose one:
/// a background update and the user's install could drop a record. Each
/// call waits for the one before it, in the order they came.
pub struct Persist<C: Client = NodePersist> {
    client: C,
    turn: Mutex<()>,
}

impl<C: Client> Persist<C> {
    pub fn new(client: C) -> Self {
        Persist {
            client,
            turn: Mutex::new(()),
        }
    }

    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub fn client(&self) -> &C {
        &self.client
    }

    pub async fn install(
        &self,
        staged: &Path,
        profile: Option<&str>,
        firefox: &str,
        restart: bool,
        launch: bool,
        log: Option<&(dyn Fn(&str) + Send + Sync)>,
    ) -> Result<PersistResult, PersistError> {
        let _turn = self.turn.lock().await;
        self.client.install(staged, profile, firefox, restart, launch, log).await
    }

    /// Remove an add-on. One that fails but that persist no longer keeps
    /// counts as removed; a list that fails says nothing, so the error stands.
    pub async fn uninstall(&self, id: &str, profile: Option<&str>, restart: bool) -> Result<(), PersistError> {
        let failed = {
            let _turn = self.turn.lock().await;
            match self.client.uninstall(id, profile, restart).await {
                Ok(_) => return Ok(()),
                Err(error) => error,
            }
        };
        match self.list().await {
            Ok(kept) if !kept.iter().any(|a| a.id == id && profile.is_none_or(|p| a.profile_path == p)) => Ok(()),
            _ => Err(failed),
        }
    }

    pub async fn list(&self) -> Result<Vec<PersistAddon>, PersistError> {
        let _turn = self.turn.lock().await;
        self.client.list().await
    }

    pub async fn status(&self) -> Result<PersistStatus, PersistError> {
        let _turn = self.turn.lock().await;
        self.client.status().await
    }

    pub async fn profiles(&self, firefox: Option<&str>) -> Result<PersistProfiles, PersistError> {
        let _turn = self.turn.lock().await;
        self.client.profiles(firefox).await
    }
}

/// Firefox's data folder is there but this process may not read it or the
/// profile list in it. On macOS that's another app's data, which needs Full
/// Disk Access, and the agent inherits the same answer. A folder that isn't
/// there is a Firefox that has never run, not a block.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn data_blocked(folder: &std::path::Path) -> bool {
    let read = std::fs::read_dir(folder).and_then(|_| std::fs::read(folder.join("profiles.ini")));
    matches!(read, Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied)
}

/// The stored profile while Firefox still lists it, else Firefox's default
/// profile, else the first one.
pub fn resolve_profile<'a>(stored: Option<&str>, profiles: &'a [FirefoxProfile]) -> Option<&'a FirefoxProfile> {
    profiles
        .iter()
        .find(|p| Some(p.path.as_str()) == stored)
        .or_else(|| profiles.iter().find(|p| p.is_default))
        .or_else(|| profiles.first())
}

/// Persist starts Firefox for an install into a profile no Firefox has
/// open. While Firefox has another profile open, that's a second Firefox,
/// so the add-on waits for its profile to open instead.
pub fn would_start_second_firefox(target_in_use: bool, other_profile_in_use: bool) -> bool {
    !target_in_use && other_profile_in_use
}

/// The line under an install that only arrives later. One waiting for its
/// profile names it: opening Firefox brings back the profile it has open.
pub fn arrival_note(waiting_for: Option<&str>) -> String {
    match waiting_for {
        None => "Arrives the next time you open Firefox.".into(),
        Some(profile) => format!("Arrives the next time you open Firefox with the {profile} profile."),
    }
}

/// Copy for a Firefox with no profile yet, from the Mac app's FirefoxAddonsError.
pub const NO_PROFILE: &str = "Open Firefox once so it can set up your profile, then try again.";

/// A removal Firefox only allows by restarting: the Mac app's restart notice.
pub const RESTART_NOTICE: &str = "Firefox will restart once. Your tabs come back.";

/// The agent persist installs: where its files are and how to restart it.
/// Mirrors c2f-persist's src/agent/service.ts and lavaduct's stateDir().
pub mod agent {
    use std::path::PathBuf;

    #[cfg_attr(target_os = "macos", allow(dead_code))]
    const NAME: &str = "lavaduct-agent";
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    const LABEL: &str = "io.github.magicelk235.lavaduct-agent";

    /// lavaduct's state directory, which persist keeps the agent's files in.
    pub fn state_dir() -> Option<PathBuf> {
        if let Some(dir) = std::env::var_os("LAVADUCT_STATE_DIR").filter(|v| !v.is_empty()) {
            return Some(PathBuf::from(dir));
        }
        let home = dirs::home_dir()?;
        Some(if cfg!(target_os = "macos") {
            home.join("Library/Application Support/lavaduct")
        } else if cfg!(windows) {
            std::env::var_os("APPDATA")
                .map(PathBuf::from)
                .unwrap_or_else(|| home.join("AppData").join("Roaming"))
                .join("lavaduct")
        } else {
            xdg_config(&home).join("lavaduct")
        })
    }

    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    fn xdg_config(home: &std::path::Path) -> PathBuf {
        std::env::var_os("XDG_CONFIG_HOME")
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".config"))
    }

    /// A state directory set through the environment, a test's.
    pub fn overridden() -> bool {
        ["LAVADUCT_STATE_DIR", "LAVADUCT_CACHE_DIR"]
            .iter()
            .any(|key| std::env::var_os(key).is_some_and(|v| !v.is_empty()))
    }

    /// A state directory set through the environment gets an agent of its
    /// own, named with a hash of it, so a test's never replaces the user's.
    fn suffix() -> String {
        match (overridden(), state_dir()) {
            (true, Some(dir)) => format!("-{}", &sha256_hex(dir.to_string_lossy().as_bytes())[..8]),
            _ => String::new(),
        }
    }

    #[cfg_attr(target_os = "macos", allow(dead_code))]
    pub fn name() -> String {
        format!("{NAME}{}", suffix())
    }

    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    fn label() -> String {
        format!("{LABEL}{}", suffix())
    }

    fn sha256_hex(bytes: &[u8]) -> String {
        use sha2::Digest;
        sha2::Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
    }

    /// The state overrides in effect, which the agent needs to find the
    /// same state folder: persist's stateEnvOverrides.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    fn env_overrides() -> Vec<(String, String)> {
        ["LAVADUCT_STATE_DIR", "LAVADUCT_CACHE_DIR"]
            .iter()
            .filter_map(|key| {
                let value = std::env::var(key).ok().filter(|v| !v.is_empty())?;
                Some((key.to_string(), value))
            })
            .collect()
    }

    fn xml_escape(s: &str) -> String {
        s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
    }

    /// The LaunchAgent persist writes (service.ts launchdPlist), so the one
    /// Lavaduct sets up and the one persist rewrites with each install match.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub fn launchd_plist(label: &str, node: &str, cli: &str, env: &[(String, String)], log: &str) -> String {
        let string = |s: &str| format!("<string>{}</string>", xml_escape(s));
        let mut lines = vec![
            r#"<?xml version="1.0" encoding="UTF-8"?>"#.to_string(),
            r#"<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">"#.into(),
            r#"<plist version="1.0">"#.into(),
            "<dict>".into(),
            format!("\t<key>Label</key>\n\t{}", string(label)),
            format!(
                "\t<key>ProgramArguments</key>\n\t<array>\n\t\t{}\n\t\t{}\n\t\t{}\n\t</array>",
                string(node),
                string(cli),
                string("supervise")
            ),
        ];
        if !env.is_empty() {
            let entries: Vec<String> = env
                .iter()
                .map(|(k, v)| format!("\t\t<key>{}</key>\n\t\t{}", xml_escape(k), string(v)))
                .collect();
            lines.push(format!("\t<key>EnvironmentVariables</key>\n\t<dict>\n{}\n\t</dict>", entries.join("\n")));
        }
        lines.extend([
            "\t<key>RunAtLoad</key>\n\t<true/>".into(),
            "\t<key>KeepAlive</key>\n\t<true/>".into(),
            "\t<key>ProcessType</key>\n\t<string>Background</string>".into(),
            format!("\t<key>StandardOutPath</key>\n\t{}", string(log)),
            format!("\t<key>StandardErrorPath</key>\n\t{}", string(log)),
            "</dict>".into(),
            "</plist>".into(),
            String::new(),
        ]);
        lines.join("\n")
    }

    /// Viaduct 1.5's Firefox agent, a login item of Viaduct's own
    /// (SMAppService) that runs persist on the default state folder.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    const VIADUCT_LABEL: &str = "com.magicelk235.viaduct.firefox-agent";

    /// Copy for an install while Viaduct's agent still runs.
    pub const VIADUCT_KEEPS_ADDONS: &str =
        "Viaduct is still keeping your Firefox add-ons. Update Viaduct and open it once, then try again.";

    /// Whether Viaduct 1.5's agent runs on the state folder Lavaduct uses.
    ///
    /// Lavaduct can't take it over: the login item belongs to Viaduct, and
    /// only Viaduct can unregister it. A `launchctl bootout` from here lasts
    /// until the next login or the next time Viaduct opens, and then both
    /// agents would load every add-on. So Lavaduct waits: Viaduct 1.6 removes
    /// its agent the first time it opens and leaves the kept add-ons in place.
    /// A Viaduct that was deleted leaves the job unable to start, which this
    /// reads as gone.
    pub fn viaduct_running() -> bool {
        #[cfg(target_os = "macos")]
        {
            if overridden() {
                return false;
            }
            // SAFETY: getuid has no preconditions and touches no memory.
            let uid = unsafe { libc::getuid() };
            std::process::Command::new("/bin/launchctl")
                .args(["print", &format!("gui/{uid}/{VIADUCT_LABEL}")])
                .output()
                .is_ok_and(|out| out.status.success() && job_running(&String::from_utf8_lossy(&out.stdout)))
        }
        #[cfg(not(target_os = "macos"))]
        {
            false
        }
    }

    /// Whether `launchctl print` describes a job that runs now.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub fn job_running(print: &str) -> bool {
        print.lines().any(|line| line.trim() == "state = running")
    }

    /// Set up the LaunchAgent persist would, for add-ons that are already
    /// kept: the ones Viaduct kept, once its agent is gone. Persist only sets
    /// its agent up when it installs an add-on.
    #[cfg(target_os = "macos")]
    pub fn install(node: &std::path::Path, script: &std::path::Path) -> Result<(), String> {
        let failed = |e: String| format!("Couldn't set up Firefox's add-on helper: {e}");
        let state = state_dir().ok_or_else(|| failed("no home folder".into()))?;
        let plist = dirs::home_dir()
            .ok_or_else(|| failed("no home folder".into()))?
            .join(format!("Library/LaunchAgents/{}.plist", label()));
        // Persist names its own Node and script by their real paths.
        let real = |p: &std::path::Path| std::fs::canonicalize(p).unwrap_or_else(|_| p.to_path_buf());
        let content = launchd_plist(
            &label(),
            &real(node).to_string_lossy(),
            &real(script).to_string_lossy(),
            &env_overrides(),
            &state.join("agent.log").to_string_lossy(),
        );
        std::fs::create_dir_all(&state)
            .and_then(|_| std::fs::create_dir_all(plist.with_file_name("")))
            .and_then(|_| std::fs::write(&plist, content))
            .map_err(|e| failed(e.to_string()))?;
        // SAFETY: getuid has no preconditions and touches no memory.
        let domain = format!("gui/{}", unsafe { libc::getuid() });
        let target = format!("{domain}/{}", label());
        let _ = std::process::Command::new("/bin/launchctl").args(["bootout", &target]).output();
        // bootout returns while a running job is still going away, and
        // bootstrapping the label before it's gone fails with an I/O error.
        for _ in 0..100 {
            let loaded = std::process::Command::new("/bin/launchctl")
                .args(["print", &target])
                .output()
                .is_ok_and(|out| out.status.success());
            if !loaded {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
        let out = std::process::Command::new("/bin/launchctl")
            .args(["bootstrap", &domain])
            .arg(&plist)
            .output()
            .map_err(|e| failed(e.to_string()))?;
        if out.status.success() {
            Ok(())
        } else {
            Err(failed(String::from_utf8_lossy(&out.stderr).trim().to_string()))
        }
    }

    /// Whether persist has set the agent up to start at login.
    pub fn installed() -> bool {
        #[cfg(target_os = "macos")]
        {
            dirs::home_dir().is_some_and(|home| home.join(format!("Library/LaunchAgents/{}.plist", label())).is_file())
        }
        #[cfg(windows)]
        {
            state_dir().is_some_and(|dir| dir.join(format!("{}.vbs", name())).is_file())
        }
        #[cfg(all(unix, not(target_os = "macos")))]
        {
            systemd_unit().is_some_and(|p| p.is_file()) || autostart_entry().is_some_and(|p| p.is_file())
        }
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    fn systemd_unit() -> Option<PathBuf> {
        Some(xdg_config(&dirs::home_dir()?).join("systemd/user").join(format!("{}.service", name())))
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    fn autostart_entry() -> Option<PathBuf> {
        Some(xdg_config(&dirs::home_dir()?).join("autostart").join(format!("{}.desktop", name())))
    }

    /// On Linux the agent needs the session's display to reach Firefox. A
    /// systemd user manager the desktop never handed DISPLAY or
    /// WAYLAND_DISPLAY to starts it without one.
    pub fn missing_display() -> bool {
        #[cfg(all(unix, not(target_os = "macos")))]
        {
            if !systemd_unit().is_some_and(|p| p.is_file()) {
                return false;
            }
            let Ok(out) = std::process::Command::new("systemctl").args(["--user", "show-environment"]).output() else {
                return false;
            };
            out.status.success()
                && !String::from_utf8_lossy(&out.stdout)
                    .lines()
                    .any(|l| l.starts_with("DISPLAY=") || l.starts_with("WAYLAND_DISPLAY="))
        }
        #[cfg(not(all(unix, not(target_os = "macos"))))]
        {
            false
        }
    }

    /// Copy for an agent that can't see the desktop session (Linux only).
    pub const NO_DISPLAY: &str = "Lavaduct can't see your desktop session. Log out and back in, then try again.";

    /// Copy for a restart of an agent persist never set up.
    pub const NOT_INSTALLED: &str =
        "Firefox's add-on helper isn't set up yet. Convert an extension and Lavaduct sets it up.";

    /// Restart the agent the way its service manager runs it.
    pub fn restart() -> Result<(), String> {
        if !installed() {
            return Err(NOT_INSTALLED.into());
        }
        #[cfg(target_os = "macos")]
        {
            // SAFETY: getuid has no preconditions and touches no memory.
            let uid = unsafe { libc::getuid() };
            run("launchctl", &["kickstart", "-k", &format!("gui/{uid}/{}", label())])
        }
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            stop_by_pid();
            let vbs = state_dir().ok_or(NOT_INSTALLED)?.join(format!("{}.vbs", name()));
            std::process::Command::new("wscript.exe")
                .arg(vbs)
                .creation_flags(0x0800_0000)
                .spawn()
                .map(|_| ())
                .map_err(|e| format!("Couldn't start Firefox's add-on helper: {e}"))
        }
        #[cfg(all(unix, not(target_os = "macos")))]
        {
            if systemd_unit().is_some_and(|p| p.is_file()) {
                return run("systemctl", &["--user", "restart", &name()]);
            }
            use std::os::unix::process::CommandExt;
            stop_by_pid();
            let script = state_dir().ok_or(NOT_INSTALLED)?.join(format!("{}.sh", name()));
            std::process::Command::new("sh")
                .arg(script)
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .process_group(0)
                .spawn()
                .map(|_| ())
                .map_err(|e| format!("Couldn't start Firefox's add-on helper: {e}"))
        }
    }

    #[cfg(unix)]
    fn run(program: &str, args: &[&str]) -> Result<(), String> {
        let out = std::process::Command::new(program)
            .args(args)
            .output()
            .map_err(|e| format!("Couldn't restart Firefox's add-on helper: {e}"))?;
        if out.status.success() {
            return Ok(());
        }
        let detail = String::from_utf8_lossy(&out.stderr).trim().to_string();
        Err(format!(
            "Couldn't restart Firefox's add-on helper: {}",
            if detail.is_empty() { format!("{program} exited with {}", out.status) } else { detail }
        ))
    }

    /// Stop the agent its PID file names, where no service manager restarts it.
    #[cfg(not(target_os = "macos"))]
    fn stop_by_pid() {
        let Some(file) = state_dir().map(|d| d.join("agent.pid")) else { return };
        let pid = std::fs::read_to_string(&file).ok().and_then(|s| s.trim().parse::<u32>().ok());
        if let Some(pid) = pid.filter(|p| *p > 0) {
            #[cfg(unix)]
            // SAFETY: kill(2) on a pid from the agent's own PID file.
            unsafe {
                libc::kill(pid as i32, libc::SIGTERM);
            }
            #[cfg(windows)]
            {
                use std::os::windows::process::CommandExt;
                let _ = std::process::Command::new("taskkill")
                    .args(["/PID", &pid.to_string(), "/F"])
                    .creation_flags(0x0800_0000)
                    .output();
            }
        }
        let _ = std::fs::remove_file(file);
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use std::sync::Arc;
    use std::sync::Mutex as StdMutex;
    use tokio::sync::Notify;

    #[cfg(unix)]
    #[test]
    fn only_a_refused_firefox_folder_is_blocked() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let firefox = dir.path().join("Firefox");
        assert!(!data_blocked(&firefox), "a Firefox that never ran");
        std::fs::create_dir(&firefox).unwrap();
        std::fs::write(firefox.join("profiles.ini"), "[Profile0]\n").unwrap();
        assert!(!data_blocked(&firefox));
        std::fs::set_permissions(&firefox, std::fs::Permissions::from_mode(0o000)).unwrap();
        let blocked = data_blocked(&firefox);
        std::fs::set_permissions(&firefox, std::fs::Permissions::from_mode(0o755)).unwrap();
        assert!(blocked);
    }

    const LINE_OK: &str = r#"{"ok":true,"id":"darkreader@viaduct","name":"Dark Reader","version":"4.9.99","profilePath":"/profiles/a","pending":true}"#;

    #[test]
    fn install_outcome_decodes_the_result() {
        assert_eq!(
            decode_outcome(LINE_OK.as_bytes()).unwrap(),
            PersistResult {
                id: "darkreader@viaduct".into(),
                name: "Dark Reader".into(),
                version: "4.9.99".into(),
                profile_path: "/profiles/a".into(),
                pending: true,
            }
        );
    }

    #[test]
    fn outcome_is_read_from_the_last_line() {
        let out = format!("noise before\n{LINE_OK}\n\n");
        assert_eq!(decode_outcome(out.as_bytes()).unwrap().id, "darkreader@viaduct");
    }

    #[test]
    fn failed_outcome_throws_persists_own_error() {
        let line = r#"{"ok":false,"error":"Firefox 160.0 refused the add-on: background.js is missing"}"#;
        assert_eq!(
            decode_outcome(line.as_bytes()),
            Err(PersistError::Failed("Firefox 160.0 refused the add-on: background.js is missing".into()))
        );
    }

    #[test]
    fn empty_output_is_never_taken_as_success() {
        assert!(matches!(decode_outcome(b""), Err(PersistError::UnreadableOutput(_))));
        assert!(matches!(decode_outcome(br#"{"ok":false}"#), Err(PersistError::UnreadableOutput(_))));
        assert!(matches!(decode_outcome(br#"{"ok":true}"#), Err(PersistError::UnreadableOutput(_))));
    }

    #[test]
    fn status_reads_dates_with_milliseconds() {
        let json = r#"{"agent":{"running":true,"pid":4242},"profiles":[{"profilePath":"/profiles/a","lastLoad":"2026-11-03T10:15:30.123Z","lastError":null},{"profilePath":"/profiles/b","lastLoad":null,"lastError":"connection refused"}]}"#;
        let status: PersistStatus = decode(json.as_bytes()).unwrap();
        assert_eq!(status.agent, AgentState { running: true, pid: Some(4242) });
        assert_eq!(status.profiles[0].last_load.unwrap().timestamp_millis(), 1_793_700_930_123);
        assert_eq!(status.profiles[1].last_load, None);
        assert_eq!(status.profiles[1].last_error.as_deref(), Some("connection refused"));
    }

    #[test]
    fn profiles_mark_the_default_and_open_ones() {
        let json = r#"{"firefoxes":[{"channel":"release","version":"160.0","path":"/Applications/Firefox.app/Contents/MacOS/firefox"}],"profiles":[{"name":"default-release","path":"/profiles/a","isDefault":true,"inUse":true},{"name":"work","path":"/profiles/b","isDefault":false,"inUse":false}]}"#;
        let found: PersistProfiles = decode(json.as_bytes()).unwrap();
        assert_eq!(found.firefoxes.iter().map(|f| f.version.as_str()).collect::<Vec<_>>(), ["160.0"]);
        assert_eq!(found.profiles.iter().map(|p| p.is_default).collect::<Vec<_>>(), [true, false]);
        assert_eq!(found.profiles.iter().map(|p| p.in_use).collect::<Vec<_>>(), [true, false]);
    }

    #[test]
    fn list_unwraps_the_kept_addons() {
        let json = r#"{"addons":[{"id":"darkreader@viaduct","name":"Dark Reader","version":"4.9.99","profilePath":"/profiles/a","dir":"/state/persistent/abc/darkreader@viaduct","firefox":"/Applications/Firefox.app/Contents/MacOS/firefox"}]}"#;
        assert_eq!(decode_list(json.as_bytes()).unwrap()[0].id, "darkreader@viaduct");
    }

    fn strings(args: Vec<OsString>) -> Vec<String> {
        args.into_iter().map(|a| a.into_string().unwrap()).collect()
    }

    #[test]
    fn install_arguments_follow_the_spec() {
        let staged = Path::new("/cache/Dark Reader/staged_extension");
        assert_eq!(
            strings(install_arguments(staged, Some("/profiles/a"), "/usr/bin/firefox", true, true)),
            ["install", "/cache/Dark Reader/staged_extension", "--profile", "/profiles/a", "--firefox", "/usr/bin/firefox", "--json"]
        );
        assert_eq!(
            strings(install_arguments(staged, None, "/usr/bin/firefox", false, false)),
            ["install", "/cache/Dark Reader/staged_extension", "--firefox", "/usr/bin/firefox", "--json", "--no-firefox-restart", "--no-launch"]
        );
    }

    #[test]
    fn uninstall_can_be_told_never_to_restart_firefox() {
        assert_eq!(
            strings(uninstall_arguments("darkreader@viaduct", Some("/profiles/a"), false)),
            ["uninstall", "darkreader@viaduct", "--profile", "/profiles/a", "--json", "--no-firefox-restart"]
        );
    }

    #[test]
    fn restart_refusals_are_told_apart() {
        let restart = PersistError::Failed(
            "Firefox has /profiles/a open and has to restart before the add-on's data can be removed. Quit it first, or drop --no-firefox-restart.".into(),
        );
        assert!(restart.needs_firefox_restart());
        assert!(!PersistError::Failed("Firefox is busy".into()).needs_firefox_restart());
        assert!(!PersistError::RuntimeMissing.needs_firefox_restart());
    }

    #[test]
    fn errors_read_as_the_mac_copy() {
        assert_eq!(
            PersistError::RuntimeMissing.to_string(),
            "Firefox support is missing from this copy of Lavaduct. Download Lavaduct again."
        );
        assert_eq!(PersistError::UnreadableOutput(String::new()).to_string(), "Lavaduct couldn't read Firefox's answer.");
        assert_eq!(PersistError::UnreadableOutput("boom".into()).to_string(), "Lavaduct couldn't read Firefox's answer.\nboom");
    }

    pub fn profile(name: &str, path: &str, is_default: bool, in_use: bool) -> FirefoxProfile {
        FirefoxProfile {
            name: name.into(),
            path: path.into(),
            is_default,
            in_use,
        }
    }

    #[test]
    fn profile_choice_falls_back_to_the_default() {
        let a = profile("default-release", "/profiles/a", true, false);
        let b = profile("work", "/profiles/b", false, false);
        assert_eq!(resolve_profile(Some("/profiles/b"), &[a.clone(), b.clone()]), Some(&b));
        assert_eq!(resolve_profile(Some("/profiles/deleted"), &[a.clone(), b.clone()]), Some(&a));
        assert_eq!(resolve_profile(None, &[b.clone(), a.clone()]), Some(&a));
        assert_eq!(resolve_profile(None, &[b.clone()]), Some(&b));
        assert_eq!(resolve_profile(None, &[]), None);
    }

    #[test]
    fn second_firefox() {
        assert!(would_start_second_firefox(false, true));
        assert!(!would_start_second_firefox(false, false));
        assert!(!would_start_second_firefox(true, false));
        assert!(!would_start_second_firefox(true, true));
    }

    #[test]
    fn the_arrival_note_names_the_profile_it_waits_for() {
        assert_eq!(arrival_note(None), "Arrives the next time you open Firefox.");
        assert_eq!(arrival_note(Some("default")), "Arrives the next time you open Firefox with the default profile.");
    }

    pub fn addon(id: &str, profile_path: &str) -> PersistAddon {
        PersistAddon {
            id: id.into(),
            name: "Dark Reader".into(),
            version: "4.9.99".into(),
            profile_path: profile_path.into(),
            dir: format!("/state/{id}"),
            firefox: "/usr/bin/firefox".into(),
        }
    }

    pub fn result(id: &str, profile_path: &str, pending: bool) -> PersistResult {
        PersistResult {
            id: id.into(),
            name: "Dark Reader".into(),
            version: "4.9.99".into(),
            profile_path: profile_path.into(),
            pending,
        }
    }

    #[derive(Clone, Debug, PartialEq, Eq)]
    pub struct Install {
        pub staged: PathBuf,
        pub profile: Option<String>,
        pub firefox: String,
        pub restart: bool,
        pub launch: bool,
    }

    #[derive(Clone, Debug, PartialEq, Eq)]
    pub struct Uninstall {
        pub id: String,
        pub profile: Option<String>,
        pub restart: bool,
    }

    /// Persist in memory.
    #[derive(Default)]
    pub struct FakeState {
        pub kept: Vec<PersistAddon>,
        pub profiles: Vec<FirefoxProfile>,
        pub install_result: Option<Result<PersistResult, PersistError>>,
        pub uninstall_error: Option<PersistError>,
        pub list_error: Option<PersistError>,
        pub installs: Vec<Install>,
        pub uninstalls: Vec<Uninstall>,
        /// Calls running right now, and the most that ever ran at once.
        pub running: usize,
        pub most_at_once: usize,
    }

    #[derive(Clone, Default)]
    pub struct FakePersist {
        pub state: Arc<StdMutex<FakeState>>,
        /// When set, an install waits here once it has started.
        pub hold: Option<Arc<Notify>>,
        pub reached: Arc<Notify>,
    }

    impl FakePersist {
        fn enter(&self) {
            let mut s = self.state.lock().unwrap();
            s.running += 1;
            s.most_at_once = s.most_at_once.max(s.running);
        }

        fn leave(&self) {
            self.state.lock().unwrap().running -= 1;
        }
    }

    impl Client for FakePersist {
        async fn install(
            &self,
            staged: &Path,
            profile: Option<&str>,
            firefox: &str,
            restart: bool,
            launch: bool,
            _log: Option<&(dyn Fn(&str) + Send + Sync)>,
        ) -> Result<PersistResult, PersistError> {
            self.enter();
            let result = {
                let mut s = self.state.lock().unwrap();
                s.installs.push(Install {
                    staged: staged.to_path_buf(),
                    profile: profile.map(String::from),
                    firefox: firefox.into(),
                    restart,
                    launch,
                });
                let result = s
                    .install_result
                    .clone()
                    .unwrap_or_else(|| Ok(result("darkreader@viaduct", profile.unwrap_or("/profiles/a"), false)));
                if let Ok(r) = &result {
                    s.kept.retain(|a| !(a.id == r.id && a.profile_path == r.profile_path));
                    s.kept.push(addon(&r.id, &r.profile_path));
                }
                result
            };
            if let Some(hold) = &self.hold {
                self.reached.notify_one();
                hold.notified().await;
            }
            self.leave();
            result
        }

        async fn uninstall(&self, id: &str, profile: Option<&str>, restart: bool) -> Result<PersistResult, PersistError> {
            self.enter();
            let mut s = self.state.lock().unwrap();
            s.uninstalls.push(Uninstall {
                id: id.into(),
                profile: profile.map(String::from),
                restart,
            });
            let out = if let Some(error) = s.uninstall_error.clone() {
                Err(error)
            } else {
                s.kept.retain(|a| !(a.id == id && profile.is_none_or(|p| a.profile_path == p)));
                Ok(result(id, profile.unwrap_or("/profiles/a"), false))
            };
            drop(s);
            self.leave();
            out
        }

        async fn list(&self) -> Result<Vec<PersistAddon>, PersistError> {
            let s = self.state.lock().unwrap();
            match &s.list_error {
                Some(error) => Err(error.clone()),
                None => Ok(s.kept.clone()),
            }
        }

        async fn status(&self) -> Result<PersistStatus, PersistError> {
            Ok(PersistStatus {
                agent: AgentState { running: true, pid: Some(1) },
                profiles: vec![],
            })
        }

        async fn profiles(&self, _firefox: Option<&str>) -> Result<PersistProfiles, PersistError> {
            let s = self.state.lock().unwrap();
            Ok(PersistProfiles {
                firefoxes: vec![FirefoxInstall {
                    channel: "release".into(),
                    version: "160.0".into(),
                    path: "/usr/bin/firefox".into(),
                }],
                profiles: s.profiles.clone(),
            })
        }
    }

    #[tokio::test]
    async fn a_failed_uninstall_of_an_addon_persist_no_longer_keeps_counts_as_done() {
        let fake = FakePersist::default();
        fake.state.lock().unwrap().uninstall_error = Some(PersistError::Failed(
            r#"No add-on named "darkreader@viaduct" or with that ID is kept for /profiles/a. Run list to see the kept add-ons."#.into(),
        ));
        let persist = Persist::new(fake);
        persist.uninstall("darkreader@viaduct", Some("/profiles/a"), true).await.unwrap();
    }

    #[tokio::test]
    async fn a_failed_uninstall_of_a_kept_addon_throws() {
        let fake = FakePersist::default();
        {
            let mut s = fake.state.lock().unwrap();
            s.kept = vec![addon("darkreader@viaduct", "/profiles/a")];
            s.uninstall_error = Some(PersistError::Failed("Firefox is busy".into()));
        }
        let persist = Persist::new(fake);
        assert_eq!(
            persist.uninstall("darkreader@viaduct", Some("/profiles/a"), true).await,
            Err(PersistError::Failed("Firefox is busy".into()))
        );
    }

    /// Persist saves its list without a lock, so a second call waits for the
    /// first: two installs at once could lose one's record.
    #[tokio::test]
    async fn persist_calls_run_one_at_a_time() {
        let hold = Arc::new(Notify::new());
        let fake = FakePersist {
            hold: Some(hold.clone()),
            ..FakePersist::default()
        };
        fake.state.lock().unwrap().kept = vec![addon("store-button@viaduct.magicelklabs.com", "/profiles/a")];
        let state = fake.state.clone();
        let reached = fake.reached.clone();
        let persist = Arc::new(Persist::new(fake));
        let staged = PathBuf::from("/cache/Dark Reader/staged_extension");

        let first = tokio::spawn({
            let (persist, staged) = (persist.clone(), staged.clone());
            async move { persist.install(&staged, Some("/profiles/a"), "/usr/bin/firefox", true, true, None).await }
        });
        reached.notified().await;
        let second = tokio::spawn({
            let (persist, staged) = (persist.clone(), staged.clone());
            async move { persist.install(&staged, Some("/profiles/a"), "/usr/bin/firefox", true, true, None).await }
        });
        let removing = tokio::spawn({
            let persist = persist.clone();
            async move { persist.uninstall("store-button@viaduct.magicelklabs.com", None, false).await }
        });
        for _ in 0..100 {
            tokio::task::yield_now().await;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
        assert_eq!(state.lock().unwrap().installs.len(), 1);
        assert!(state.lock().unwrap().uninstalls.is_empty());

        // Let each held install go in turn.
        hold.notify_one();
        first.await.unwrap().unwrap();
        reached.notified().await;
        hold.notify_one();
        second.await.unwrap().unwrap();
        removing.await.unwrap().unwrap();
        let s = state.lock().unwrap();
        assert_eq!(s.installs.len(), 2);
        assert_eq!(s.uninstalls.len(), 1);
        assert_eq!(s.most_at_once, 1);
    }

    /// Byte for byte what persist's launchdPlist writes for the same agent.
    #[test]
    fn launch_agent_matches_persists_own() {
        let env = [("LAVADUCT_STATE_DIR".to_string(), "/tmp/a&b".to_string())];
        let plist = agent::launchd_plist(
            "io.github.magicelk235.lavaduct-agent-1a2b3c4d",
            "/Applications/Lavaduct.app/Contents/Resources/node/node",
            "/Applications/Lavaduct.app/Contents/Resources/firefox/persist.mjs",
            &env,
            "/tmp/a&b/agent.log",
        );
        let expected = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
\t<key>Label</key>
\t<string>io.github.magicelk235.lavaduct-agent-1a2b3c4d</string>
\t<key>ProgramArguments</key>
\t<array>
\t\t<string>/Applications/Lavaduct.app/Contents/Resources/node/node</string>
\t\t<string>/Applications/Lavaduct.app/Contents/Resources/firefox/persist.mjs</string>
\t\t<string>supervise</string>
\t</array>
\t<key>EnvironmentVariables</key>
\t<dict>
\t\t<key>LAVADUCT_STATE_DIR</key>
\t\t<string>/tmp/a&amp;b</string>
\t</dict>
\t<key>RunAtLoad</key>
\t<true/>
\t<key>KeepAlive</key>
\t<true/>
\t<key>ProcessType</key>
\t<string>Background</string>
\t<key>StandardOutPath</key>
\t<string>/tmp/a&amp;b/agent.log</string>
\t<key>StandardErrorPath</key>
\t<string>/tmp/a&amp;b/agent.log</string>
</dict>
</plist>
";
        assert_eq!(plist, expected);
        assert!(!agent::launchd_plist("l", "n", "c", &[], "log").contains("EnvironmentVariables"));
    }

    #[test]
    fn viaduct_agent_counts_only_while_it_runs() {
        let running = "gui/501/com.magicelk235.viaduct.firefox-agent = {\n\tactive count = 1\n\tstate = running\n\tpid = 1234\n}";
        let stopped = "gui/501/com.magicelk235.viaduct.firefox-agent = {\n\tactive count = 0\n\tstate = spawn scheduled\n}";
        assert!(agent::job_running(running));
        assert!(!agent::job_running(stopped));
    }
}
