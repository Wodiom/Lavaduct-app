//! The converter engine: `@magicelk235/lavaduct` installed and kept current
//! with the bundled npm in the app's data folder, the way the Mac app's
//! CLIUpdater keeps its CLI in Application Support. Nothing ships inside the
//! app, so a fresh install never runs an engine older than the day it was
//! fetched.
//!
//! `LAVADUCT_APP_ENGINE_PACK=<path to .tgz>` installs that local pack instead
//! of the registry's latest, for development before a release is on npm.

use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::time::Duration;

use tokio::sync::RwLock;

use crate::cli::{self, Ending, Runtime, Spec, Stream, Watch};

const PACKAGE: &str = "@magicelk235/lavaduct";

/// The first engine release that converts into Ubuntu's snap Firefox.
pub const MINIMUM_ENGINE: &str = "0.1.6";

pub const ENGINE_MISSING: &str =
    "The converter engine isn't installed yet. Check your internet connection and try again.";
pub const INSTALL_FAILED: &str = "The converter engine could not be installed.";
/// An update went through and npm still has nothing new enough, which no
/// connection fixes.
pub const NEWER_ENGINE_UNAVAILABLE: &str =
    "Firefox needs a newer converter than Lavaduct can get right now. Try again later.";
pub const NEWER_ENGINE_OFFLINE: &str =
    "Firefox needs a newer converter, and Lavaduct couldn't download it. Check your internet connection and try again.";

/// npm answers a version query in seconds; an install of a few MB in minutes.
const VIEW_TIMEOUT: Duration = Duration::from_secs(60);
const INSTALL_TIMEOUT: Duration = Duration::from_secs(10 * 60);

/// True when `a` is an older version than `b`. Prerelease tags are dropped
/// and missing parts count as 0, as CLIUpdater.semverLess does.
pub fn semver_less(a: &str, b: &str) -> bool {
    fn parts(v: &str) -> Vec<u64> {
        v.split('-').next().unwrap_or("").split('.').map(|p| p.parse().unwrap_or(0)).collect()
    }
    let (pa, pb) = (parts(a), parts(b));
    for i in 0..pa.len().max(pb.len()) {
        let (x, y) = (pa.get(i).copied().unwrap_or(0), pb.get(i).copied().unwrap_or(0));
        if x != y {
            return x < y;
        }
    }
    false
}

/// What the engine needs before a Firefox run, and the message when it
/// can't get there. `updated` says whether an update went through.
pub fn engine_gate(installed: Option<&str>, updated: bool) -> Result<(), &'static str> {
    match installed {
        None => Err(ENGINE_MISSING),
        Some(v) if semver_less(v, MINIMUM_ENGINE) => Err(if updated { NEWER_ENGINE_UNAVAILABLE } else { NEWER_ENGINE_OFFLINE }),
        Some(_) => Ok(()),
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Outcome {
    Installed,
    Updated,
    AlreadyCurrent,
}

/// The installed engine and the npm that updates it. Runs read-lock the
/// engine; an update write-locks it, so a swap never pulls the files out
/// from under a conversion (Windows won't even let it).
pub struct Updater {
    dir: PathBuf,
    runtime: Runtime,
    pack: Option<PathBuf>,
    lock: RwLock<()>,
}

impl Updater {
    pub fn new(dir: PathBuf, runtime: Runtime) -> Self {
        let pack = std::env::var_os("LAVADUCT_APP_ENGINE_PACK").filter(|v| !v.is_empty()).map(PathBuf::from);
        Updater {
            dir,
            runtime,
            pack,
            lock: RwLock::new(()),
        }
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The version `update` wrote next to the installed copy.
    pub fn installed_version(&self) -> Option<String> {
        installed_version(&self.dir)
    }

    /// dist/cli.js, or none while the engine isn't installed.
    pub fn script(&self) -> Option<PathBuf> {
        let script = self.dir.join("dist").join("cli.js");
        script.is_file().then_some(script)
    }

    /// Held while the engine runs, so no update swaps it meanwhile.
    pub async fn read(&self) -> tokio::sync::RwLockReadGuard<'_, ()> {
        self.lock.read().await
    }

    /// The newest version there is to install: the local pack's under
    /// LAVADUCT_APP_ENGINE_PACK, else npm's `latest`.
    pub async fn latest_version(&self) -> Result<String, String> {
        if let Some(pack) = &self.pack {
            return pack_version(pack).await;
        }
        let out = self.npm(["view", PACKAGE, "dist-tags.latest"], VIEW_TIMEOUT, &mut |_| {}).await?;
        let version = out.trim().to_string();
        if version.is_empty() {
            return Err(format!("Registry error: no latest version of {PACKAGE}"));
        }
        Ok(version)
    }

    /// Install the newest engine, which is both the first install and every
    /// later update. Does nothing when the installed copy is current.
    pub async fn update(&self, log: &mut (dyn FnMut(&str) + Send)) -> Result<Outcome, String> {
        let _swap = self.lock.write().await;
        let latest = self.latest_version().await?;
        log(&format!("Latest published: {latest}"));
        let have = self.installed_version().filter(|_| self.script().is_some());
        if let Some(have) = &have
            && !semver_less(have, &latest)
        {
            log(&format!("Already up to date ({have})."));
            return Ok(Outcome::AlreadyCurrent);
        }

        let parent = self.dir.parent().ok_or("Install failed: no folder for the engine")?;
        std::fs::create_dir_all(parent).map_err(|e| format!("Install failed: {e}"))?;
        let work = parent.join("cli.work");
        let _ = std::fs::remove_dir_all(&work);
        std::fs::create_dir_all(&work).map_err(|e| format!("Install failed: {e}"))?;
        let result = self.install_into(&work, &latest, log).await;
        let _ = std::fs::remove_dir_all(&work);
        result?;
        log(&if have.is_none() { format!("Installed {latest}.") } else { format!("Updated to {latest}.") });
        Ok(if have.is_none() { Outcome::Installed } else { Outcome::Updated })
    }

    async fn install_into(&self, work: &Path, latest: &str, log: &mut (dyn FnMut(&str) + Send)) -> Result<(), String> {
        let spec: OsString = match &self.pack {
            Some(pack) => pack.as_os_str().to_owned(),
            None => format!("{PACKAGE}@{latest}").into(),
        };
        log(&format!("Downloading {}…", spec.to_string_lossy()));
        // npm checks the tarball against the registry's integrity hash itself.
        let args: Vec<OsString> = vec![
            "install".into(),
            "--prefix".into(),
            work.as_os_str().to_owned(),
            "--no-save".into(),
            "--no-package-lock".into(),
            "--omit=dev".into(),
            "--ignore-scripts".into(),
            "--no-audit".into(),
            "--no-fund".into(),
            "--no-update-notifier".into(),
            spec,
        ];
        self.npm(args, INSTALL_TIMEOUT, log).await?;

        let package = work.join("node_modules").join("@magicelk235").join("lavaduct");
        if !package.join("dist").join("cli.js").is_file() {
            return Err("Extract failed: package/dist/cli.js missing in tarball".into());
        }
        let version = package_version(&package.join("package.json")).unwrap_or_else(|| latest.to_string());
        std::fs::write(package.join("version.txt"), &version).map_err(|e| format!("Install failed: {e}"))?;

        log(if self.dir.exists() { "Installing update…" } else { "Installing…" });
        let staging = self.dir.with_file_name("cli.new");
        let _ = std::fs::remove_dir_all(&staging);
        std::fs::rename(&package, &staging).map_err(|e| format!("Install failed: {e}"))?;
        if self.dir.exists() {
            std::fs::remove_dir_all(&self.dir).map_err(|e| format!("Install failed: {e}"))?;
        }
        std::fs::rename(&staging, &self.dir).map_err(|e| format!("Install failed: {e}"))
    }

    /// Run the bundled npm, returning its stdout. Its stderr goes to `log`.
    async fn npm<I, S>(&self, args: I, timeout: Duration, log: &mut (dyn FnMut(&str) + Send)) -> Result<String, String>
    where
        I: IntoIterator<Item = S>,
        S: Into<OsString>,
    {
        let (Some(node), Some(npm)) = (&self.runtime.node, &self.runtime.npm_cli) else {
            return Err(INSTALL_FAILED.into());
        };
        let cwd = self.dir.parent().unwrap_or(&self.dir);
        std::fs::create_dir_all(cwd).map_err(|e| format!("Couldn't start npm: {e}"))?;
        let spec = Spec::node(node, npm, args)
            .cwd(cwd)
            .env("npm_config_update_notifier", "false")
            .env("npm_config_loglevel", "error");
        let mut stdout = String::new();
        let mut last_error = None;
        let finished = cli::run(&spec, Watch { timeout: Some(timeout), ..Watch::default() }, |stream, line| match stream {
            Stream::Stdout => {
                stdout.push_str(line);
                stdout.push('\n');
            }
            Stream::Stderr => {
                if !line.trim().is_empty() {
                    log(line);
                    last_error = Some(line.trim().to_string());
                }
            }
        })
        .await
        .map_err(|e| format!("Couldn't start npm: {e}"))?;
        match finished.ending {
            Ending::Exited(0) => Ok(stdout),
            Ending::Exited(code) => Err(format!(
                "Registry error: {}",
                last_error.unwrap_or_else(|| format!("npm exited {code}"))
            )),
            Ending::TimedOut => Err("Download failed: npm took too long".into()),
            Ending::Cancelled => Err("Download failed: stopped".into()),
        }
    }
}

pub fn installed_version(dir: &Path) -> Option<String> {
    let text = std::fs::read_to_string(dir.join("version.txt")).ok()?;
    let version = text.trim();
    (!version.is_empty()).then(|| version.to_string())
}

fn package_version(package_json: &Path) -> Option<String> {
    let text = std::fs::read_to_string(package_json).ok()?;
    let json: serde_json::Value = serde_json::from_str(&text).ok()?;
    json.get("version")?.as_str().map(String::from)
}

/// The version inside an npm pack, read from its package/package.json.
async fn pack_version(pack: &Path) -> Result<String, String> {
    let out = tokio::process::Command::new("tar")
        .arg("-xOzf")
        .arg(pack)
        .arg("package/package.json")
        .output()
        .await
        .map_err(|e| format!("Couldn't read {}: {e}", pack.display()))?;
    if !out.status.success() {
        return Err(format!("Couldn't read {}: {}", pack.display(), String::from_utf8_lossy(&out.stderr).trim()));
    }
    let json: serde_json::Value =
        serde_json::from_slice(&out.stdout).map_err(|e| format!("Couldn't read {}: {e}", pack.display()))?;
    json.get("version")
        .and_then(|v| v.as_str())
        .map(String::from)
        .ok_or_else(|| format!("{} has no version", pack.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn semver_compares_numerically() {
        assert!(semver_less("0.1.5", "0.1.6"));
        assert!(semver_less("1.9.0", "1.10.0"));
        assert!(!semver_less("2.0.0", "2.0.0"));
        assert!(!semver_less("2.0.1", "2.0.0"));
        assert!(!semver_less("2.0.0-beta.1", "2.0.0"), "prerelease tags are dropped");
        assert!(semver_less("2", "2.0.1"));
        assert!(semver_less("0", MINIMUM_ENGINE), "an engine with no version counts as older");
    }

    #[test]
    fn the_gate_says_why_firefox_cant_convert_yet() {
        assert_eq!(engine_gate(Some("0.1.6"), false), Ok(()));
        assert_eq!(engine_gate(Some("0.2.0"), true), Ok(()));
        assert_eq!(engine_gate(None, false), Err(ENGINE_MISSING));
        assert_eq!(engine_gate(Some("0.1.5"), true), Err(NEWER_ENGINE_UNAVAILABLE));
        assert_eq!(engine_gate(Some("0.1.5"), false), Err(NEWER_ENGINE_OFFLINE));
        assert_eq!(
            NEWER_ENGINE_UNAVAILABLE,
            "Firefox needs a newer converter than Lavaduct can get right now. Try again later."
        );
    }

    #[test]
    fn version_marker_is_trimmed_and_empty_means_none() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(installed_version(dir.path()), None);
        std::fs::write(dir.path().join("version.txt"), "2.0.0\n").unwrap();
        assert_eq!(installed_version(dir.path()).as_deref(), Some("2.0.0"));
        std::fs::write(dir.path().join("version.txt"), "  \n").unwrap();
        assert_eq!(installed_version(dir.path()), None);
    }

    /// Installs a pack made on the spot with the bundled npm, then finds it current.
    #[tokio::test]
    async fn installs_a_local_pack_and_then_finds_it_current() {
        let runtime = Runtime::locate(Some(&Path::new(env!("CARGO_MANIFEST_DIR")).join("resources")));
        if runtime.node.is_none() || runtime.npm_cli.is_none() {
            eprintln!("no node and npm to install with; skipping");
            return;
        }
        let tmp = tempfile::tempdir().unwrap();
        let src = tmp.path().join("src").join("package");
        std::fs::create_dir_all(src.join("dist")).unwrap();
        std::fs::write(
            src.join("package.json"),
            r#"{"name":"@magicelk235/lavaduct","version":"0.1.9","bin":{"lavaduct":"dist/cli.js"}}"#,
        )
        .unwrap();
        std::fs::write(src.join("dist").join("cli.js"), "console.log('fake lavaduct')\n").unwrap();
        let pack = tmp.path().join("lavaduct-0.1.9.tgz");
        let status = std::process::Command::new("tar")
            .arg("-czf")
            .arg(&pack)
            .arg("-C")
            .arg(tmp.path().join("src"))
            .arg("package")
            .status()
            .unwrap();
        assert!(status.success());

        let mut engine = Updater::new(tmp.path().join("data").join("cli"), runtime);
        engine.pack = Some(pack);
        assert_eq!(engine.latest_version().await.unwrap(), "0.1.9");
        let mut lines = Vec::new();
        let outcome = engine.update(&mut |l: &str| lines.push(l.to_string())).await.unwrap();
        assert_eq!(outcome, Outcome::Installed, "{lines:?}");
        assert_eq!(engine.installed_version().as_deref(), Some("0.1.9"));
        assert!(engine.script().is_some());
        assert!(!tmp.path().join("data").join("cli.work").exists());
        assert!(!tmp.path().join("data").join("cli.new").exists());
        assert_eq!(engine.update(&mut |_: &str| {}).await.unwrap(), Outcome::AlreadyCurrent);
    }

    /// On a first launch the data folder doesn't exist yet when npm is asked
    /// for the latest version, and npm runs inside it.
    #[tokio::test]
    async fn npm_runs_before_the_data_folder_exists() {
        let runtime = Runtime::locate(Some(&Path::new(env!("CARGO_MANIFEST_DIR")).join("resources")));
        if runtime.node.is_none() || runtime.npm_cli.is_none() {
            eprintln!("no node and npm to run; skipping");
            return;
        }
        let tmp = tempfile::tempdir().unwrap();
        let engine = Updater::new(tmp.path().join("data").join("cli"), runtime);
        let out = engine.npm(["--version"], VIEW_TIMEOUT, &mut |_| {}).await.unwrap();
        assert!(!out.trim().is_empty());
    }
}
