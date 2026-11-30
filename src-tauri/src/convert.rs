//! Conversion: the lavaduct engine makes a Firefox add-on from a Chrome Web Store
//! link or ID, or a .crx/.zip/folder, then persist keeps it in Firefox. Also
//! the conversion history (JSON compatible with the Mac app's
//! ConversionHistory), the Firefox settings, and the weekly store update the
//! Mac app's ExtensionUpdater runs.

use std::collections::VecDeque;
use std::ffi::OsString;
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration as StdDuration;

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::cli::{self, Ending, Phase, Runtime, Spec, Watch};
use crate::persist::{self, Client, NodePersist, Persist, PersistError, PersistResult};
use crate::store_button;
use crate::updater::{self, Updater};

// MARK: - Copy

/// The UI opens the paywall on exactly this error.
pub const FREE_LIMIT: &str = "free-limit";
pub const CANCELLED: &str = "Conversion cancelled.";
pub const ALREADY_RUNNING: &str = "A task is already running.";
pub const PICK_FIRST: &str = "Pick an extension first.";
pub const NOT_A_SOURCE: &str = "Paste a Chrome Web Store link or ID, or choose a .crx, .zip or extension folder.";
pub const NO_FIREFOX: &str = "Lavaduct adds the extension to Firefox on this computer. Get Firefox, then try again.";
pub const STOPPED_PARTWAY: &str =
    "The conversion stopped partway through. Copy the log to see what failed, or report it.";
pub const NOTHING_STAGED: &str =
    "The conversion finished without making the Firefox add-on. Copy the log to see what happened, or report it.";
pub const NOT_CONVERTED_HERE: &str = "Lavaduct didn't convert this add-on, so it can't update it.";

/// A conversion that runs this long is stuck, not slow: the store download
/// and a large extension take a minute or two.
const CONVERT_TIMEOUT: StdDuration = StdDuration::from_secs(30 * 60);

// MARK: - Paths

/// Where Lavaduct keeps its files.
#[derive(Clone, Debug)]
pub struct Paths {
    /// Settings and history: `%APPDATA%\Lavaduct App`, `$XDG_CONFIG_HOME/lavaduct-app`,
    /// `~/Library/Application Support/com.wodiom.lavaduct`. Not plain
    /// `lavaduct`: the engine and persist keep their state there.
    pub config: PathBuf,
    /// Conversion output, one folder per extension.
    pub cache: PathBuf,
    /// Archived sources, so an update or Convert Again survives the original
    /// moving: next to the engine, under `sources`.
    pub data: PathBuf,
}

impl Paths {
    /// The platform folders. On a Mac everything goes under the app's
    /// identifier, out of Viaduct's and persist's way.
    pub fn platform(identifier: &str) -> Option<Paths> {
        let (config, cache, data) = (dirs::config_dir()?, dirs::cache_dir()?, dirs::data_local_dir()?);
        let name = if cfg!(windows) {
            "Lavaduct App"
        } else if cfg!(target_os = "macos") {
            identifier
        } else {
            "lavaduct-app"
        };
        Some(Paths {
            config: config.join(name),
            cache: cache.join(name).join("firefox"),
            data: data.join(name),
        })
    }

    pub fn cli_dir(&self) -> PathBuf {
        self.data.join("cli")
    }

    fn sources(&self) -> PathBuf {
        self.data.join("sources")
    }
}

// MARK: - Conversion steps

/// One folder per extension name, made safe to use as a single path
/// component on every platform.
pub fn output_dir(app_name: &str, root: &Path) -> PathBuf {
    let cleaned: String = app_name
        .chars()
        .map(|c| if matches!(c, '/' | ':' | '\\' | '*' | '?' | '"' | '<' | '>' | '|') || c.is_control() { '-' } else { c })
        .collect();
    // Windows drops trailing dots and spaces from a name, so they go here.
    let cleaned = cleaned.trim().trim_end_matches('.').trim_end();
    let folder = if cleaned.is_empty() || cleaned == "." || cleaned == ".." { "extension" } else { cleaned };
    root.join(folder)
}

pub fn convert_args(input: &Path, output_dir: &Path) -> Vec<OsString> {
    vec![
        input.as_os_str().to_owned(),
        "-o".into(),
        output_dir.as_os_str().to_owned(),
        "--native-hosts".into(),
        "--force".into(),
    ]
}

/// The converted extension, or none when the run didn't leave a manifest.
pub fn staged_extension(output_dir: &Path) -> Option<PathBuf> {
    let staged = output_dir.join("staged_extension");
    staged.join("manifest.json").is_file().then_some(staged)
}

/// Clears a previous run's output so a stale manifest can't pass for a new one.
pub fn clear_output(output_dir: &Path) {
    let _ = std::fs::remove_dir_all(output_dir);
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Stage {
    Downloading,
    Converting,
    Installing,
    Done,
}

/// The "convert-progress" event's payload.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Progress {
    pub stage: Stage,
    pub fraction: f64,
    pub message: String,
}

impl Progress {
    /// The Mac app's track: unpacking, reading, staging, packaging, building,
    /// installing, each at (index + 1) / 7 of the bar.
    fn of(stage: Stage, step: u8, message: &str) -> Progress {
        Progress {
            stage,
            fraction: f64::from(step) / 7.0,
            message: message.into(),
        }
    }

    fn downloading(message: &str) -> Progress {
        Progress {
            stage: Stage::Downloading,
            fraction: 0.0,
            message: message.into(),
        }
    }

    fn phase(phase: Phase) -> Progress {
        match phase {
            Phase::Extracting => Progress::of(Stage::Converting, 1, "Unpacking extension"),
            Phase::Staging => Progress::of(Stage::Converting, 3, "Converting for Firefox"),
        }
    }

    fn installing() -> Progress {
        Progress::of(Stage::Installing, 6, "Adding to Firefox")
    }

    fn done() -> Progress {
        Progress::of(Stage::Done, 7, "Installed")
    }
}

// MARK: - Sources

/// The Chrome Web Store id in a store link or a bare id.
pub fn store_id(source: &str) -> Option<String> {
    let source = source.trim();
    if is_chrome_id(source) {
        return Some(source.to_string());
    }
    let rest = source.strip_prefix("https://").or_else(|| source.strip_prefix("http://"))?;
    let (host, path) = rest.split_once('/')?;
    let store = host == "chromewebstore.google.com" || (host == "chrome.google.com" && path.starts_with("webstore/"));
    if !store {
        return None;
    }
    let path = path.split(['?', '#']).next().unwrap_or("");
    path.split('/').find(|segment| is_chrome_id(segment)).map(String::from)
}

pub fn is_chrome_id(s: &str) -> bool {
    s.len() == 32 && s.bytes().all(|b| (b'a'..=b'p').contains(&b))
}

/// Chrome's id is the first 128 bits of SHA-256 over the public key, written
/// with the letters a–p standing in for hex digits 0–f.
pub fn chrome_id_from_key(base64_key: &str) -> Option<String> {
    use base64::Engine as _;
    use sha2::Digest;
    let cleaned: String = base64_key.chars().filter(|c| !c.is_whitespace()).collect();
    let der = base64::engine::general_purpose::STANDARD.decode(cleaned).ok()?;
    let hash = sha2::Sha256::digest(der);
    Some(hash[..16].iter().flat_map(|b| [b >> 4, b & 0xf]).map(|v| (b'a' + v) as char).collect())
}

/// The Chrome id from a path that carries one (a browser profile's
/// Extensions/<id>/<version>, a store download named <id>.crx), else from
/// the manifest's key.
pub fn chrome_id_for_source(path: &Path, manifest: Option<&ManifestInfo>) -> Option<String> {
    let stem = path.file_stem().map(|s| s.to_string_lossy().into_owned());
    let components = path.components().rev().take(3).map(|c| c.as_os_str().to_string_lossy().into_owned());
    components
        .chain(stem)
        .find(|c| is_chrome_id(c))
        .or_else(|| manifest.and_then(|m| m.key.as_deref()).and_then(chrome_id_from_key))
}

/// What a source's manifest says about it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ManifestInfo {
    pub name: Option<String>,
    pub version: Option<String>,
    pub key: Option<String>,
    /// The largest icon the manifest declares that reads as an image.
    pub icon: Option<Vec<u8>>,
}

/// The zip inside a .crx: CRX3 puts a header of `header_size` bytes after
/// its 12-byte preamble, CRX2 a public key and a signature after 16.
fn crx_zip(bytes: &[u8]) -> &[u8] {
    let u32_at = |at: usize| bytes.get(at..at + 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as usize);
    if !bytes.starts_with(b"Cr24") {
        return bytes;
    }
    let start = match u32_at(4) {
        Some(3) => u32_at(8).map(|header| 12 + header),
        Some(2) => u32_at(8).zip(u32_at(12)).map(|(key, sig)| 16 + key + sig),
        _ => None,
    };
    start.and_then(|s| bytes.get(s..)).unwrap_or(bytes)
}

/// An extension folder, or the zip inside a .zip or .crx, opened once for
/// reading several of its files.
enum SourceFiles {
    Folder(PathBuf),
    Zip(zip::ZipArchive<Cursor<Vec<u8>>>),
}

impl SourceFiles {
    fn open(source: &Path) -> Option<Self> {
        if source.is_dir() {
            return Some(SourceFiles::Folder(source.to_path_buf()));
        }
        let mut bytes = std::fs::read(source).ok()?;
        let header = bytes.len() - crx_zip(&bytes).len();
        bytes.drain(..header);
        zip::ZipArchive::new(Cursor::new(bytes)).ok().map(SourceFiles::Zip)
    }

    /// A file by its path from the extension's root. Paths that climb out
    /// of it read as missing.
    fn read(&mut self, name: &str) -> Option<Vec<u8>> {
        let name = name.trim_start_matches("./").trim_start_matches('/');
        if name.split(['/', '\\']).any(|part| part == "..") {
            return None;
        }
        match self {
            SourceFiles::Folder(root) => std::fs::read(root.join(name)).ok(),
            SourceFiles::Zip(archive) => {
                let mut entry = archive.by_name(name).ok()?;
                let mut out = Vec::new();
                entry.read_to_end(&mut out).ok()?;
                Some(out)
            }
        }
    }
}

/// The image type of an icon's bytes; None for anything a web view can't show.
fn image_mime(bytes: &[u8]) -> Option<&'static str> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("image/jpeg")
    } else if bytes.starts_with(b"GIF8") {
        Some("image/gif")
    } else if bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP" {
        Some("image/webp")
    } else if bytes.starts_with(b"BM") {
        Some("image/bmp")
    } else if bytes.starts_with(&[0, 0, 1, 0]) {
        Some("image/x-icon")
    } else {
        None
    }
}

/// An icon as a data: URL the UI can put in an <img>.
pub fn icon_url(bytes: &[u8]) -> Option<String> {
    use base64::Engine as _;
    let mime = image_mime(bytes)?;
    Some(format!("data:{mime};base64,{}", base64::engine::general_purpose::STANDARD.encode(bytes)))
}

/// Where a manifest's icons are, best first: `icons` largest first, then the
/// toolbar button's `default_icon` (a path or a map of sizes).
fn icon_paths(manifest: &serde_json::Value) -> Vec<&str> {
    fn by_size<'a>(value: Option<&'a serde_json::Value>, out: &mut Vec<&'a str>) {
        match value {
            Some(serde_json::Value::String(path)) => out.push(path),
            Some(serde_json::Value::Object(sizes)) => {
                let mut sized: Vec<(u32, &str)> = sizes
                    .iter()
                    .filter_map(|(size, path)| Some((size.parse().unwrap_or(0), path.as_str()?)))
                    .collect();
                sized.sort_by_key(|&(size, _)| std::cmp::Reverse(size));
                out.extend(sized.into_iter().map(|(_, path)| path));
            }
            _ => {}
        }
    }
    let mut paths = Vec::new();
    by_size(manifest.get("icons"), &mut paths);
    for button in ["action", "browser_action", "page_action"] {
        by_size(manifest.get(button).and_then(|b| b.get("default_icon")), &mut paths);
    }
    paths
}

fn parse_json(bytes: &[u8]) -> Option<serde_json::Value> {
    let bytes = bytes.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(bytes);
    serde_json::from_slice(bytes).ok()
}

/// The manifest's name, version, key and icon, with a `__MSG_name__` name
/// read from the default locale's messages.
pub fn inspect(source: &Path) -> Option<ManifestInfo> {
    let mut files = SourceFiles::open(source)?;
    let manifest = parse_json(&files.read("manifest.json")?)?;
    let text = |key: &str| manifest.get(key).and_then(|v| v.as_str()).map(String::from);
    let mut name = text("name");
    if let Some(key) = name.as_deref().and_then(|n| n.strip_prefix("__MSG_")).and_then(|n| n.strip_suffix("__")) {
        let locale = text("default_locale").unwrap_or_else(|| "en".into());
        name = files
            .read(&format!("_locales/{locale}/messages.json"))
            .and_then(|b| parse_json(&b))
            .and_then(|messages| {
                let messages = messages.as_object()?;
                let entry = messages.iter().find(|(k, _)| k.eq_ignore_ascii_case(key))?.1;
                entry.get("message")?.as_str().map(String::from)
            });
    }
    let icon = icon_paths(&manifest)
        .into_iter()
        .find_map(|path| files.read(path).filter(|bytes| image_mime(bytes).is_some()));
    Some(ManifestInfo {
        name: name.map(|n| n.trim().to_string()).filter(|n| !n.is_empty()),
        version: text("version"),
        key: text("key"),
        icon,
    })
}

/// The endpoint gates on prodversion: an extension whose
/// minimum_chrome_version is newer than the version claimed comes back 204
/// with an empty body. Ask as current-ish stable first, then as a version
/// nothing can gate past.
const PROD_VERSIONS: [&str; 2] = ["138.0", "9999.0"];

pub fn download_error(status: u16) -> String {
    format!(
        "Couldn't download that extension from the Chrome Web Store (status {status}). It may be delisted, region-blocked, or restricted to managed installs."
    )
}

/// Fetch the .crx for a store id into `dir`. Checks the "Cr24" magic: a
/// failed lookup follows the redirect to a 404 page, so the status alone
/// isn't enough.
pub async fn download_crx(id: &str, dir: &Path) -> Result<PathBuf, String> {
    let client = reqwest::Client::builder()
        .timeout(StdDuration::from_secs(120))
        .build()
        .map_err(|e| e.to_string())?;
    let mut last_status = 0;
    for prod in PROD_VERSIONS {
        let url = format!(
            "https://clients2.google.com/service/update2/crx?response=redirect&prodversion={prod}&acceptformat=crx2,crx3&x=id%3D{id}%26installsource%3Dondemand%26uc"
        );
        let response = client
            .get(&url)
            .send()
            .await
            .map_err(|_| "Couldn't reach the Chrome Web Store. Check your internet connection and try again.".to_string())?;
        let status = response.status().as_u16();
        let body = response.bytes().await.map_err(|e| e.to_string())?;
        if status != 200 || !body.starts_with(b"Cr24") {
            last_status = status;
            continue;
        }
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        let dest = dir.join(format!("{id}.crx"));
        std::fs::write(&dest, &body).map_err(|e| e.to_string())?;
        return Ok(dest);
    }
    Err(download_error(last_status))
}

/// Copy `source` into the archive, one slot per app name; a re-convert
/// overwrites it. Firefox's copies go in a folder of their own, as on the
/// Mac. Returns the archived path, or none when the copy failed.
pub fn archive_source(source: &Path, app_name: &str, root: &Path) -> Option<PathBuf> {
    if !source.exists() || app_name.is_empty() {
        return None;
    }
    let dir = root.join("firefox");
    std::fs::create_dir_all(&dir).ok()?;
    let ext = source.extension().map(|e| e.to_string_lossy().into_owned()).unwrap_or_default();
    let slot = output_dir(app_name, &dir);
    let dest = slot.with_file_name(format!(
        "{}.{}",
        slot.file_name()?.to_string_lossy(),
        if ext.is_empty() { "src" } else { &ext }
    ));
    // Convert Again converts the archived copy itself; deleting the
    // destination first would leave nothing to copy.
    if same_file(source, &dest) {
        return Some(dest);
    }
    remove_path(&dest);
    copy_path(source, &dest).ok()?;
    Some(dest)
}

fn same_file(a: &Path, b: &Path) -> bool {
    match (a.canonicalize(), b.canonicalize()) {
        (Ok(a), Ok(b)) => a == b,
        _ => false,
    }
}

fn remove_path(path: &Path) {
    if path.is_dir() {
        let _ = std::fs::remove_dir_all(path);
    } else {
        let _ = std::fs::remove_file(path);
    }
}

fn copy_path(from: &Path, to: &Path) -> std::io::Result<()> {
    if !from.is_dir() {
        return std::fs::copy(from, to).map(|_| ());
    }
    std::fs::create_dir_all(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        copy_path(&entry.path(), &to.join(entry.file_name()))?;
    }
    Ok(())
}

// MARK: - History

/// Swift's JSONEncoder writes a Date as seconds since 2001-01-01.
mod reference_date {
    use chrono::{DateTime, TimeZone, Utc};
    use serde::{Deserialize, Deserializer, Serializer};

    const REFERENCE: i64 = 978_307_200;

    pub fn to_seconds(date: &DateTime<Utc>) -> f64 {
        (date.timestamp_millis() - REFERENCE * 1000) as f64 / 1000.0
    }

    pub fn from_seconds(seconds: f64) -> Option<DateTime<Utc>> {
        Utc.timestamp_millis_opt(REFERENCE * 1000 + (seconds * 1000.0).round() as i64).single()
    }

    pub fn serialize<S: Serializer>(date: &DateTime<Utc>, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_f64(to_seconds(date))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<DateTime<Utc>, D::Error> {
        from_seconds(f64::deserialize(d)?).ok_or_else(|| serde::de::Error::custom("date out of range"))
    }

    pub mod option {
        use super::*;

        pub fn serialize<S: Serializer>(date: &Option<DateTime<Utc>>, s: S) -> Result<S::Ok, S::Error> {
            match date {
                Some(date) => super::serialize(date, s),
                None => s.serialize_none(),
            }
        }

        pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Option<DateTime<Utc>>, D::Error> {
            Option::<f64>::deserialize(d)?
                .map(|s| from_seconds(s).ok_or_else(|| serde::de::Error::custom("date out of range")))
                .transpose()
        }
    }
}

/// Swift writes a UUID in upper case, and Data as base64.
mod swift {
    use serde::{Deserialize, Deserializer, Serializer};
    use uuid::Uuid;

    pub fn serialize_uuid<S: Serializer>(id: &Uuid, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&id.hyphenated().to_string().to_uppercase())
    }

    pub fn deserialize_uuid<'de, D: Deserializer<'de>>(d: D) -> Result<Uuid, D::Error> {
        Uuid::parse_str(&String::deserialize(d)?).map_err(serde::de::Error::custom)
    }

    pub mod data {
        use base64::Engine as _;
        use serde::{Deserialize, Deserializer, Serializer};

        pub fn serialize<S: Serializer>(data: &Option<Vec<u8>>, s: S) -> Result<S::Ok, S::Error> {
            match data {
                Some(bytes) => s.serialize_str(&base64::engine::general_purpose::STANDARD.encode(bytes)),
                None => s.serialize_none(),
            }
        }

        pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Option<Vec<u8>>, D::Error> {
            Option::<String>::deserialize(d)?
                .map(|text| base64::engine::general_purpose::STANDARD.decode(text).map_err(serde::de::Error::custom))
                .transpose()
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Browser {
    /// Records from before Firefox have no browser key, and every one of
    /// them went to Safari.
    #[default]
    Safari,
    Firefox,
}

/// One converted extension, in the Mac app's ConversionRecord JSON.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConversionRecord {
    #[serde(serialize_with = "swift::serialize_uuid", deserialize_with = "swift::deserialize_uuid")]
    pub id: Uuid,
    pub name: String,
    pub source_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub app_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub installed_path: Option<String>,
    #[serde(with = "reference_date")]
    pub date: DateTime<Utc>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ad_hoc: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_update_failed: Option<bool>,
    #[serde(default, with = "swift::data", skip_serializing_if = "Option::is_none")]
    pub icon_data: Option<Vec<u8>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub store_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chrome_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
    #[serde(default, with = "reference_date::option", skip_serializing_if = "Option::is_none")]
    pub last_update_check: Option<DateTime<Utc>>,
    #[serde(default, with = "reference_date::option", skip_serializing_if = "Option::is_none")]
    pub free_removes_at: Option<DateTime<Utc>>,
    #[serde(default)]
    pub browser: Browser,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub addon_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile_path: Option<String>,
}

impl ConversionRecord {
    /// A Firefox record made now.
    pub fn firefox(name: &str, source_path: &str, app_name: &str) -> Self {
        ConversionRecord {
            id: Uuid::new_v4(),
            name: name.into(),
            source_path: source_path.into(),
            app_name: Some(app_name.into()),
            installed_path: None,
            date: Utc::now(),
            ad_hoc: None,
            last_update_failed: None,
            icon_data: None,
            store_id: None,
            chrome_id: None,
            version: None,
            last_update_check: None,
            free_removes_at: None,
            browser: Browser::Firefox,
            addon_id: None,
            profile_path: None,
        }
    }

    /// The app name rebuilds use.
    pub fn resolved_app_name(&self) -> &str {
        self.app_name.as_deref().unwrap_or(&self.name)
    }
}

/// How often each store install is polled for a new version.
pub fn weekly_gap() -> Duration {
    Duration::days(7)
}

/// Exact string inequality, not semver: store versions are monotonic and a
/// publisher's scheme may not parse. No stored version adopts what's live.
pub fn version_changed(stored: Option<&str>, latest: &str) -> bool {
    stored != Some(latest)
}

/// Never checked, or checked at least a week ago.
pub fn due_for_update_check(last_check: Option<DateTime<Utc>>, now: DateTime<Utc>) -> bool {
    last_check.is_none_or(|last| now - last >= weekly_gap())
}

/// The weekly store update looks after a store install under a license
/// that covers Firefox.
pub fn covers(record: &ConversionRecord, firefox_unlimited: bool) -> bool {
    record.store_id.is_some() && record.browser == Browser::Firefox && firefox_unlimited
}

/// The conversion history, kept as one JSON array of records in the order
/// the Mac app keeps them: newest first, at most 200.
pub struct History {
    path: Option<PathBuf>,
    pub records: Vec<ConversionRecord>,
}

impl History {
    pub fn load(path: PathBuf) -> Self {
        let records = std::fs::read(&path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        History {
            path: Some(path),
            records,
        }
    }

    #[cfg(test)]
    pub fn in_memory() -> Self {
        History {
            path: None,
            records: Vec::new(),
        }
    }

    fn save(&self) {
        let Some(path) = &self.path else { return };
        let Ok(json) = serde_json::to_vec(&self.records) else { return };
        if let Some(dir) = path.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let tmp = path.with_extension("json.tmp");
        if std::fs::write(&tmp, json).is_ok() {
            let _ = std::fs::rename(&tmp, path);
        }
    }

    /// Re-converting the same app replaces its record instead of stacking
    /// duplicates. Each browser keeps its own, and so does each Firefox
    /// profile: dropping one profile's record would orphan its add-on.
    pub fn add(&mut self, record: ConversionRecord) {
        self.records.retain(|r| {
            !(r.browser == record.browser
                && r.resolved_app_name() == record.resolved_app_name()
                && r.profile_path == record.profile_path)
        });
        self.records.insert(0, record);
        self.records.truncate(200);
        self.save();
    }

    pub fn get(&self, id: Uuid) -> Option<ConversionRecord> {
        self.records.iter().find(|r| r.id == id).cloned()
    }

    fn edit(&mut self, id: Uuid, change: impl FnOnce(&mut ConversionRecord)) {
        if let Some(record) = self.records.iter_mut().find(|r| r.id == id) {
            change(record);
            self.save();
        }
    }

    pub fn pending_free_removals(&self) -> Vec<ConversionRecord> {
        self.records.iter().filter(|r| r.free_removes_at.is_some()).cloned().collect()
    }

    /// A license keeps what it covers.
    pub fn keep_free_extensions(&mut self, covered: impl Fn(&ConversionRecord) -> bool) {
        let mut changed = false;
        for record in self.records.iter_mut().filter(|r| r.free_removes_at.is_some()) {
            if covered(record) {
                record.free_removes_at = None;
                changed = true;
            }
        }
        if changed {
            self.save();
        }
    }

    /// `icon`: the rebuilt source's icon; None keeps the one recorded.
    pub fn mark_updated(&mut self, id: Uuid, version: &str, icon: Option<Vec<u8>>) {
        self.edit(id, |r| {
            r.version = Some(version.into());
            r.ad_hoc = Some(false);
            r.last_update_check = Some(Utc::now());
            r.last_update_failed = Some(false);
            if icon.is_some() {
                r.icon_data = icon;
            }
        });
    }

    pub fn stamp_update_check(&mut self, id: Uuid) {
        self.edit(id, |r| r.last_update_check = Some(Utc::now()));
    }

    pub fn mark_update_failed(&mut self, id: Uuid) {
        self.edit(id, |r| r.last_update_failed = Some(true));
    }

    pub fn update_source(&mut self, id: Uuid, path: &str) {
        self.edit(id, |r| r.source_path = path.into());
    }

    /// Drop records and delete their archived sources, except a source
    /// another record still uses: an add-on kept in two profiles has one.
    pub fn drop_records(&mut self, gone: &[Uuid]) {
        if gone.is_empty() {
            return;
        }
        let sources: Vec<String> = self
            .records
            .iter()
            .filter(|r| gone.contains(&r.id))
            .map(|r| r.source_path.clone())
            .collect();
        self.records.retain(|r| !gone.contains(&r.id));
        for path in sources {
            if !self.records.iter().any(|r| r.source_path == path) {
                remove_path(Path::new(&path));
            }
        }
        self.save();
    }

    /// Bring over Viaduct for Mac's records of the add-ons persist still
    /// keeps, so the Installed list keeps their icons and store updates.
    /// Each archived source is copied into `sources`: dropping a record
    /// deletes its source, which must never be Viaduct's file. A record this
    /// history already has for the add-on stays. Returns how many came over.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub fn import(&mut self, records: Vec<ConversionRecord>, kept: &[persist::PersistAddon], sources: &Path) -> usize {
        let mut added = 0;
        for mut record in records.into_iter().filter(|r| r.browser == Browser::Firefox) {
            let (Some(addon), Some(profile)) = (&record.addon_id, &record.profile_path) else { continue };
            let still_kept = kept.iter().any(|a| &a.id == addon && &a.profile_path == profile);
            let known = self
                .records
                .iter()
                .any(|r| r.addon_id == record.addon_id && r.profile_path == record.profile_path);
            if !still_kept || known {
                continue;
            }
            let source = PathBuf::from(&record.source_path);
            if source.exists() {
                let Some(copy) = archive_source(&source, record.resolved_app_name(), sources) else { continue };
                record.source_path = copy.to_string_lossy().into_owned();
            }
            self.records.push(record);
            added += 1;
        }
        if added > 0 {
            self.records.sort_by(|a, b| b.date.cmp(&a.date));
            self.records.truncate(200);
            self.save();
        }
        added
    }
}

// MARK: - Viaduct handoff

/// Viaduct 1.5's Add to Firefox button: a kept add-on that talks to
/// Viaduct's native host, which Viaduct 1.6 deletes.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub const VIADUCT_STORE_BUTTON: &str = "store-button@viaduct.magicelklabs.com";

/// What taking over from Viaduct left: how many add-ons persist still keeps,
/// and the Viaduct buttons it removed, which Lavaduct's own replace.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub struct TakeOver {
    pub kept: usize,
    pub viaduct_buttons: Vec<persist::PersistAddon>,
}

/// Viaduct for Mac's conversion history (its `conversionHistory` default),
/// or nothing when there's none to read.
#[cfg(target_os = "macos")]
pub fn viaduct_history() -> Vec<ConversionRecord> {
    use std::io::Write;
    use std::process::{Command, Stdio};
    let Ok(export) = Command::new("/usr/bin/defaults")
        .args(["export", "com.magicelk235.viaduct", "-"])
        .stderr(Stdio::null())
        .output()
    else {
        return Vec::new();
    };
    if !export.status.success() {
        return Vec::new();
    }
    // plutil prints the data value as base64.
    let Ok(mut plutil) = Command::new("/usr/bin/plutil")
        .args(["-extract", "conversionHistory", "raw", "-o", "-", "-"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
    else {
        return Vec::new();
    };
    if let Some(mut stdin) = plutil.stdin.take() {
        let _ = stdin.write_all(&export.stdout);
    }
    match plutil.wait_with_output() {
        Ok(out) if out.status.success() => decode_viaduct_history(&String::from_utf8_lossy(&out.stdout)),
        _ => Vec::new(),
    }
}

/// Viaduct's history from its base64 JSON. Unreadable records are skipped
/// with the rest kept.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn decode_viaduct_history(base64: &str) -> Vec<ConversionRecord> {
    use base64::Engine;
    let Ok(json) = base64::engine::general_purpose::STANDARD.decode(base64.trim()) else { return Vec::new() };
    let Ok(values) = serde_json::from_slice::<Vec<serde_json::Value>>(&json) else { return Vec::new() };
    values.into_iter().filter_map(|v| serde_json::from_value(v).ok()).collect()
}

// MARK: - Settings

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// The Firefox binary chosen, or none for persist's pick.
    pub firefox: Option<String>,
    /// The profile path chosen, or none for Firefox's default.
    pub profile: Option<String>,
    /// The weekly store update; off until the user turns it on, as on the Mac.
    pub auto_update: bool,
}

impl Settings {
    pub fn load(path: &Path) -> Self {
        std::fs::read(path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, path: &Path) -> Result<(), String> {
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        }
        let json = serde_json::to_vec_pretty(self).map_err(|e| e.to_string())?;
        std::fs::write(path, json).map_err(|e| e.to_string())
    }
}

// MARK: - What the core runs on

/// Runs the lavaduct engine, behind a trait so tests can stand in a fake.
pub trait Converter: Send + Sync + 'static {
    /// Whether the engine is installed and new enough for Firefox.
    fn engine_current(&self) -> bool;
    /// Install or update the engine as far as Firefox needs.
    fn ensure_engine(&self, log: &mut (dyn FnMut(&str) + Send)) -> impl Future<Output = Result<(), String>> + Send;
    /// Bring the engine up to npm's latest; called at launch.
    fn update_engine(&self, log: &mut (dyn FnMut(&str) + Send)) -> impl Future<Output = Result<(), String>> + Send;
    fn run(
        &self,
        args: Vec<OsString>,
        cancel: CancellationToken,
        on_line: &mut (dyn FnMut(&str) + Send),
    ) -> impl Future<Output = Result<Ending, String>> + Send;
}

/// The engine `updater` keeps in the data folder, on the bundled Node.
pub struct NodeConverter {
    pub updater: Arc<Updater>,
    pub node: Option<PathBuf>,
}

impl Converter for NodeConverter {
    fn engine_current(&self) -> bool {
        updater::engine_gate(self.updater.installed_version().as_deref(), true).is_ok() && self.updater.script().is_some()
    }

    async fn ensure_engine(&self, log: &mut (dyn FnMut(&str) + Send)) -> Result<(), String> {
        if self.engine_current() {
            return Ok(());
        }
        let missing = self.updater.script().is_none();
        let updated = match self.updater.update(log).await {
            Ok(_) => true,
            Err(error) => {
                log(&format!("✗ {error}"));
                if missing {
                    return Err(updater::INSTALL_FAILED.into());
                }
                false
            }
        };
        updater::engine_gate(self.updater.installed_version().as_deref(), updated).map_err(String::from)
    }

    async fn update_engine(&self, log: &mut (dyn FnMut(&str) + Send)) -> Result<(), String> {
        self.updater.update(log).await.map(|_| ())
    }

    async fn run(&self, args: Vec<OsString>, cancel: CancellationToken, on_line: &mut (dyn FnMut(&str) + Send)) -> Result<Ending, String> {
        // No update swaps the engine while it runs.
        let _engine = self.updater.read().await;
        let node = self.node.as_ref().ok_or("Node.js isn't bundled with this copy of Lavaduct. Download Lavaduct again.")?;
        let script = self.updater.script().ok_or(updater::ENGINE_MISSING)?;
        // Run from the CLI folder so relative template paths resolve.
        let spec = Spec::node(node, &script, args).cwd(self.updater.dir());
        let watch = Watch {
            timeout: Some(CONVERT_TIMEOUT),
            cancel: Some(cancel),
            capture_stdout: false,
        };
        cli::run(&spec, watch, |_, line| on_line(line))
            .await
            .map(|f| f.ending)
            .map_err(|e| format!("Couldn't start the converter: {e}"))
    }
}

/// What the core tells the app and asks of the license.
pub trait Host: Send + Sync + 'static {
    fn progress(&self, progress: &Progress);
    fn installed_changed(&self);
    /// A weekly update found a new version and couldn't convert it.
    fn update_failed(&self, name: &str);
    fn can_convert(&self) -> bool;
    fn firefox_unlimited(&self) -> bool;
    fn spend_free_conversion(&self);
    /// Removal dates changed: the free plan reschedules.
    fn free_plan_changed(&self);
}

// MARK: - Core

/// Where an install goes.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Target {
    pub firefox: String,
    pub profile_path: String,
    /// The profile's name, while Firefox has another profile open: persist
    /// would start a second Firefox, so the add-on waits for it to open.
    pub waits_for_profile: Option<String>,
}

#[derive(Debug, PartialEq)]
pub enum RunError {
    Start(String),
    Cli(i32),
    Cancelled,
    TimedOut,
    NothingStaged,
    Persist(PersistError),
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ConvertResult {
    pub id: String,
    pub name: String,
    pub version: String,
    pub pending: bool,
    pub arrival_note: Option<String>,
    /// The extension's icon as a data: URL.
    pub icon: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InstalledAddon {
    pub id: String,
    pub name: String,
    pub version: String,
    pub profile_path: String,
    pub last_load: Option<String>,
    pub removes_at: Option<String>,
    /// The extension's icon as a data: URL, from its conversion record.
    pub icon: Option<String>,
}

pub struct Core<P: Client = NodePersist, C: Converter = NodeConverter> {
    pub(crate) paths: Paths,
    pub persist: Persist<P>,
    converter: C,
    host: Arc<dyn Host>,
    history: Mutex<History>,
    settings: Mutex<Settings>,
    /// A conversion the user started is running.
    user_run: AtomicBool,
    cancel: Mutex<Option<CancellationToken>>,
    /// One CLI run at a time: a background update and the user's conversion
    /// would race into the same output folder and persist.
    slot: tokio::sync::Mutex<()>,
    log: Mutex<VecDeque<String>>,
    /// What the Chrome Web Store page's Add to Firefox button reads back.
    pub(crate) store_status: store_button::Board,
    /// The store extension the running conversion is for, and when it started.
    store_run: Mutex<Option<(String, i64)>>,
    /// The button's last install, while it waits for Firefox to open the profile.
    pub(crate) button_arrival: Mutex<Option<store_button::Arrival>>,
}

/// Clears the user-run flag however the run ends.
struct UserRun<'a>(&'a AtomicBool);

impl Drop for UserRun<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

pub type AppCore = Core<NodePersist, NodeConverter>;

impl AppCore {
    /// The app's core, on the runtime in `resources`.
    pub fn new(paths: Paths, runtime: Runtime, host: Arc<dyn Host>) -> Self {
        let updater = Arc::new(Updater::new(paths.cli_dir(), runtime.clone()));
        let persist = NodePersist {
            node: runtime.node.clone(),
            script: runtime.persist.clone(),
        };
        let converter = NodeConverter {
            updater,
            node: runtime.node,
        };
        Core::with(paths, persist, converter, host)
    }

    pub fn updater(&self) -> &Arc<Updater> {
        &self.converter.updater
    }

    /// On a Mac, take over the add-ons Viaduct 1.5 kept in the shared state
    /// folder once its agent is gone, and set up Lavaduct's agent to load
    /// them. Viaduct's Add to Firefox button gives way to Lavaduct's. Runs at
    /// every launch; each step only does what's still missing. A test's
    /// state folder (`LAVADUCT_STATE_DIR`) never held Viaduct's add-ons, so
    /// it skips the history.
    #[cfg(target_os = "macos")]
    pub async fn take_over(&self, button: &store_button::ButtonFiles) {
        use crate::persist::agent;
        let checked = tauri::async_runtime::spawn_blocking(|| (agent::viaduct_running(), agent::overridden())).await;
        let Ok((false, overridden)) = checked else { return };
        let history = (!overridden).then_some(viaduct_history as fn() -> Vec<ConversionRecord>);
        let Ok(took) = self.take_over_from_viaduct(history).await else { return };
        let client = self.persist.client();
        if took.kept > 0
            && !agent::installed()
            && let (Some(node), Some(script)) = (&client.node, &client.script)
            && let Err(error) = agent::install(node, script)
        {
            self.push_log(&error);
        }
        self.replace_viaduct_buttons(button, &took.viaduct_buttons).await;
    }
}

impl<P: Client, C: Converter> Core<P, C> {
    pub fn with(paths: Paths, persist: P, converter: C, host: Arc<dyn Host>) -> Self {
        let history = History::load(paths.config.join("history.json"));
        let settings = Settings::load(&paths.config.join("settings.json"));
        Core {
            store_status: store_button::Board::new(&paths.config),
            paths,
            persist: Persist::new(persist),
            converter,
            host,
            history: Mutex::new(history),
            settings: Mutex::new(settings),
            user_run: AtomicBool::new(false),
            cancel: Mutex::new(None),
            slot: tokio::sync::Mutex::new(()),
            log: Mutex::new(VecDeque::new()),
            store_run: Mutex::new(None),
            button_arrival: Mutex::new(None),
        }
    }

    pub fn records(&self) -> Vec<ConversionRecord> {
        self.history.lock().unwrap().records.clone()
    }

    pub fn settings(&self) -> Settings {
        self.settings.lock().unwrap().clone()
    }

    pub fn set_settings(&self, firefox: Option<String>, profile: Option<String>, auto_update: Option<bool>) -> Result<(), String> {
        let mut settings = self.settings.lock().unwrap();
        if let Some(firefox) = firefox {
            // Another Firefox has profiles of its own.
            if settings.firefox.as_deref() != Some(&firefox) {
                settings.profile = None;
            }
            settings.firefox = Some(firefox);
        }
        if let Some(profile) = profile {
            settings.profile = Some(profile);
        }
        if let Some(auto_update) = auto_update {
            settings.auto_update = auto_update;
        }
        settings.save(&self.paths.config.join("settings.json"))
    }

    pub fn log_lines(&self) -> Vec<String> {
        self.log.lock().unwrap().iter().cloned().collect()
    }

    pub(crate) fn push_log(&self, line: &str) {
        let mut log = self.log.lock().unwrap();
        log.push_back(line.to_string());
        if log.len() > 5000 {
            log.pop_front();
        }
    }

    /// The Firefox binary: the chosen one while persist still finds it, else
    /// persist's pick, release first.
    fn choose_firefox(stored: Option<&str>, found: &[persist::FirefoxInstall]) -> Option<String> {
        found
            .iter()
            .find(|f| Some(f.path.as_str()) == stored)
            .or_else(|| found.iter().find(|f| f.channel == "release"))
            .or_else(|| found.first())
            .map(|f| f.path.clone())
    }

    /// The Firefox installs, the chosen one, and its profiles.
    pub async fn firefox_setup(&self) -> Result<(Vec<persist::FirefoxInstall>, Option<String>, Vec<persist::FirefoxProfile>), String> {
        let stored = self.settings().firefox;
        let found = self.persist.profiles(None).await.map_err(|e| e.to_string())?;
        let Some(chosen) = Self::choose_firefox(stored.as_deref(), &found.firefoxes) else {
            return Ok((found.firefoxes, None, Vec::new()));
        };
        let profiles = if Self::choose_firefox(None, &found.firefoxes).as_deref() == Some(chosen.as_str()) {
            found.profiles
        } else {
            self.persist.profiles(Some(&chosen)).await.map_err(|e| e.to_string())?.profiles
        };
        Ok((found.firefoxes, Some(chosen), profiles))
    }

    /// Where the next install goes.
    pub async fn target(&self) -> Result<Target, String> {
        let (_, firefox, profiles) = self.firefox_setup().await?;
        let firefox = firefox.ok_or(NO_FIREFOX)?;
        let stored = self.settings().profile;
        // A profile folder Firefox doesn't list, which persist takes by path.
        let folder = stored
            .as_deref()
            .filter(|path| !profiles.iter().any(|p| p.path == *path) && Path::new(path).is_dir())
            .map(|path| persist::FirefoxProfile {
                name: Path::new(path).file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
                path: path.to_string(),
                is_default: false,
                in_use: false,
            });
        let profile = match &folder {
            Some(folder) => folder,
            None => persist::resolve_profile(stored.as_deref(), &profiles).ok_or(persist::NO_PROFILE)?,
        };
        let others_open = profiles.iter().any(|p| p.in_use && p.path != profile.path);
        Ok(Target {
            firefox,
            profile_path: profile.path.clone(),
            waits_for_profile: persist::would_start_second_firefox(profile.in_use, others_open).then(|| profile.name.clone()),
        })
    }

    /// Convert `input` and hand the add-on to persist: FirefoxConversion.run.
    #[allow(clippy::too_many_arguments)]
    pub async fn convert_firefox(
        &self,
        input: &Path,
        app_name: &str,
        firefox: &str,
        profile: Option<&str>,
        restart: bool,
        launch: bool,
        cancel: CancellationToken,
        on_line: &mut (dyn FnMut(&str) + Send),
        log: Option<&(dyn Fn(&str) + Send + Sync)>,
    ) -> Result<PersistResult, RunError> {
        let out = output_dir(app_name, &self.paths.cache);
        clear_output(&out);
        let ending = self
            .converter
            .run(convert_args(input, &out), cancel, on_line)
            .await
            .map_err(RunError::Start)?;
        match ending {
            Ending::Exited(0) => {}
            Ending::Exited(code) => return Err(RunError::Cli(code)),
            Ending::Cancelled => return Err(RunError::Cancelled),
            Ending::TimedOut => return Err(RunError::TimedOut),
        }
        let staged = staged_extension(&out).ok_or(RunError::NothingStaged)?;
        self.report(&Progress::installing());
        self.persist
            .install(&staged, profile, firefox, restart, launch, log)
            .await
            .map_err(RunError::Persist)
    }

    /// A conversion the user started, from a store link or ID or a file.
    /// One from the Chrome Web Store also reports to the store page.
    pub async fn convert(&self, source: &str) -> Result<ConvertResult, String> {
        let store = store_id(source).map(|id| (id, store_button::now_ms()));
        if !self.host.can_convert() {
            if let Some((id, started)) = &store {
                self.store_status.set(id, store_button::install_outcome(&Err(FREE_LIMIT.into()), *started));
            }
            return Err(FREE_LIMIT.into());
        }
        if self.user_run.swap(true, Ordering::SeqCst) {
            return Err(ALREADY_RUNNING.into());
        }
        let _running = UserRun(&self.user_run);
        let cancel = CancellationToken::new();
        *self.cancel.lock().unwrap() = Some(cancel.clone());
        *self.store_run.lock().unwrap() = store.clone();
        self.log.lock().unwrap().clear();
        let result = self.convert_inner(source, cancel).await;
        *self.cancel.lock().unwrap() = None;
        *self.store_run.lock().unwrap() = None;
        if let Err(error) = &result {
            self.push_log(&format!("✗ {error}"));
        }
        if let Some((id, started)) = &store {
            self.store_status.set(id, store_button::install_outcome(&result, *started));
        }
        result
    }

    /// A conversion the user started is running.
    pub fn converting(&self) -> bool {
        self.user_run.load(Ordering::SeqCst)
    }

    /// A step of the user's conversion, for the window and, for a store
    /// extension, its store page.
    fn report(&self, progress: &Progress) {
        self.host.progress(progress);
        let run = self.store_run.lock().unwrap().clone();
        if let Some((id, started)) = run {
            self.store_status.set(&id, store_button::progress_status(progress, started));
        }
    }

    pub fn cancel(&self) {
        if let Some(token) = self.cancel.lock().unwrap().as_ref() {
            token.cancel();
        }
    }

    async fn convert_inner(&self, source: &str, cancel: CancellationToken) -> Result<ConvertResult, String> {
        let source = source.trim();
        if source.is_empty() {
            return Err(PICK_FIRST.into());
        }
        let store = store_id(source);
        let input = match &store {
            Some(id) => {
                self.report(&Progress::downloading("Downloading from the Chrome Web Store"));
                self.push_log(&format!("→ Downloading {id} from the Chrome Web Store…"));
                let downloads = self.paths.cache.join("downloads");
                tokio::select! {
                    crx = download_crx(id, &downloads) => crx?,
                    _ = cancel.cancelled() => return Err(CANCELLED.into()),
                }
            }
            None => {
                let path = PathBuf::from(source);
                if !path.exists() {
                    return Err(if source.contains("://") { NOT_A_SOURCE } else { PICK_FIRST }.into());
                }
                path
            }
        };
        let manifest = inspect(&input);
        let app_name = manifest
            .as_ref()
            .and_then(|m| m.name.clone())
            .or_else(|| input.file_stem().map(|s| s.to_string_lossy().into_owned()))
            .unwrap_or_else(|| "extension".into());

        if !self.converter.engine_current() {
            self.report(&Progress::downloading("Installing the converter"));
            self.push_log("→ Installing the lavaduct engine from npm…");
        }
        let mut engine_log = |line: &str| self.push_log(line);
        tokio::select! {
            ready = self.converter.ensure_engine(&mut engine_log) => ready?,
            _ = cancel.cancelled() => return Err(CANCELLED.into()),
        }

        let target = self.target().await?;
        // A background store update may hold the CLI; wait for it.
        let _slot = match self.slot.try_lock() {
            Ok(slot) => slot,
            Err(_) => {
                self.push_log("→ Waiting for a background update to finish…");
                tokio::select! {
                    slot = self.slot.lock() => slot,
                    _ = cancel.cancelled() => return Err(CANCELLED.into()),
                }
            }
        };

        self.report(&Progress::phase(Phase::Extracting));
        let args = convert_args(&input, &output_dir(&app_name, &self.paths.cache));
        self.push_log(&format!(
            "$ lavaduct {}",
            args.iter().map(|a| a.to_string_lossy()).collect::<Vec<_>>().join(" ")
        ));
        let mut last_error: Option<String> = None;
        let mut reached = Phase::Extracting;
        let mut on_line = |line: &str| {
            self.push_log(line);
            if let Some(reason) = cli::error_reason(line) {
                last_error = Some(reason.to_string());
            }
            if let Some(next) = Phase::detect(line)
                && next > reached
            {
                reached = next;
                self.report(&Progress::phase(next));
            }
        };
        let persist_log = |line: &str| self.push_log(line);
        // Firefox never restarts for a conversion: one that has the profile
        // open takes the add-on at its next start.
        let result = self
            .convert_firefox(
                &input,
                &app_name,
                &target.firefox,
                Some(&target.profile_path),
                false,
                target.waits_for_profile.is_none(),
                cancel,
                &mut on_line,
                Some(&persist_log),
            )
            .await;
        let result = match result {
            Ok(result) => result,
            Err(RunError::Start(message)) => return Err(message),
            Err(RunError::Cli(code)) => {
                self.push_log(&format!("✗ Exit {code}."));
                return Err(last_error.unwrap_or_else(|| STOPPED_PARTWAY.into()));
            }
            Err(RunError::Cancelled) => return Err(CANCELLED.into()),
            Err(RunError::TimedOut) | Err(RunError::NothingStaged) if last_error.is_some() => return Err(last_error.unwrap()),
            Err(RunError::TimedOut) => return Err(STOPPED_PARTWAY.into()),
            Err(RunError::NothingStaged) => return Err(NOTHING_STAGED.into()),
            Err(RunError::Persist(error)) => return Err(error.to_string()),
        };
        self.push_log("✓ Done.");

        // The add-on is in Firefox now, so it's recorded even if the run was
        // cancelled meanwhile.
        let archived = archive_source(&input, &app_name, &self.paths.sources());
        let mut record = ConversionRecord::firefox(
            &result.name,
            &archived.unwrap_or(input.clone()).to_string_lossy(),
            &app_name,
        );
        record.chrome_id = store.clone().or_else(|| chrome_id_for_source(&input, manifest.as_ref()));
        record.store_id = store;
        let (version, icon) = manifest.map(|m| (m.version, m.icon)).unwrap_or_default();
        record.version = version.or_else(|| Some(result.version.clone()));
        let icon_link = icon.as_deref().and_then(icon_url);
        record.icon_data = icon;
        record.free_removes_at = crate::free_plan::removal_date(self.host.firefox_unlimited(), Utc::now());
        record.addon_id = Some(result.id.clone());
        record.profile_path = Some(result.profile_path.clone());
        self.history.lock().unwrap().add(record);
        self.host.spend_free_conversion();
        self.host.free_plan_changed();
        self.host.installed_changed();
        self.report(&Progress::done());

        Ok(ConvertResult {
            arrival_note: result.pending.then(|| persist::arrival_note(target.waits_for_profile.as_deref())),
            icon: icon_link,
            id: result.id,
            name: result.name,
            version: result.version,
            pending: result.pending,
        })
    }

    /// The add-ons persist keeps, with the history's removal dates and each
    /// profile's last load. Records whose add-on persist dropped go.
    pub async fn installed(&self) -> Result<Vec<InstalledAddon>, String> {
        let asked = Utc::now();
        let kept: Vec<persist::PersistAddon> = self
            .persist
            .list()
            .await
            .map_err(|e| e.to_string())?
            .into_iter()
            // The Add to Firefox buttons are Lavaduct's own, not something it converted.
            .filter(|a| a.id != store_button::BUTTON_ID && a.id != VIADUCT_STORE_BUTTON)
            .collect();
        self.prune(&kept, asked);
        let loads = self.persist.status().await.map(|s| s.profiles).unwrap_or_default();
        let history = self.history.lock().unwrap();
        Ok(kept
            .into_iter()
            .map(|addon| {
                let record = history
                    .records
                    .iter()
                    .find(|r| r.addon_id.as_deref() == Some(&addon.id) && r.profile_path.as_deref() == Some(&addon.profile_path));
                InstalledAddon {
                    last_load: loads
                        .iter()
                        .find(|l| l.profile_path == addon.profile_path)
                        .and_then(|l| l.last_load)
                        .map(|d| d.to_rfc3339()),
                    removes_at: record.and_then(|r| r.free_removes_at).map(|d| d.to_rfc3339()),
                    icon: record.and_then(|r| r.icon_data.as_deref()).and_then(icon_url),
                    id: addon.id,
                    name: addon.name,
                    version: addon.version,
                    profile_path: addon.profile_path,
                }
            })
            .collect())
    }

    /// Drop Firefox records persist no longer keeps. A record added while
    /// persist answered can be newer than its list, so only older ones count.
    fn prune(&self, kept: &[persist::PersistAddon], asked: DateTime<Utc>) {
        let mut history = self.history.lock().unwrap();
        let gone: Vec<Uuid> = history
            .records
            .iter()
            .filter(|r| {
                r.browser == Browser::Firefox
                    && r.date < asked
                    && !kept
                        .iter()
                        .any(|a| Some(&a.id) == r.addon_id.as_ref() && Some(&a.profile_path) == r.profile_path.as_ref())
            })
            .map(|r| r.id)
            .collect();
        history.drop_records(&gone);
    }

    async fn prune_deleted(&self) {
        let asked = Utc::now();
        if let Ok(kept) = self.persist.list().await {
            self.prune(&kept, asked);
        }
    }

    /// Remove a record's add-on for good, then the record and its archived
    /// source. When persist can't uninstall, this fails and keeps the record.
    pub async fn remove_record(&self, id: Uuid, restart: bool) -> Result<(), PersistError> {
        let Some(record) = self.history.lock().unwrap().get(id) else { return Ok(()) };
        if record.browser == Browser::Firefox
            && let Some(addon) = &record.addon_id
        {
            self.persist.uninstall(addon, record.profile_path.as_deref(), restart).await?;
        }
        if let Some(path) = &record.installed_path {
            remove_path(Path::new(path));
        }
        self.history.lock().unwrap().drop_records(&[id]);
        Ok(())
    }

    /// Remove an add-on from every profile persist keeps it in. Firefox
    /// restarts for it only with `restart`, which the UI passes after the
    /// user saw the restart notice.
    pub async fn remove_addon(&self, id: &str, restart: bool) -> Result<(), String> {
        let restart_error = |e: PersistError| {
            if e.needs_firefox_restart() { persist::RESTART_NOTICE.to_string() } else { e.to_string() }
        };
        let records: Vec<ConversionRecord> = self
            .records()
            .into_iter()
            .filter(|r| r.addon_id.as_deref() == Some(id))
            .collect();
        let kept = self.persist.list().await.map_err(|e| e.to_string())?;
        let result = async {
            for record in &records {
                self.remove_record(record.id, restart).await.map_err(restart_error)?;
            }
            // Kept without a record: not every kept add-on has one.
            let orphans = kept
                .iter()
                .filter(|a| a.id == id && !records.iter().any(|r| r.profile_path.as_ref() == Some(&a.profile_path)));
            for addon in orphans {
                self.persist
                    .uninstall(id, Some(&addon.profile_path), restart)
                    .await
                    .map_err(restart_error)?;
            }
            Ok(())
        }
        .await;
        self.host.free_plan_changed();
        self.host.installed_changed();
        result
    }

    /// Rebuild an add-on from its store page or archived source.
    pub async fn update_addon(&self, id: &str) -> Result<InstalledAddon, String> {
        let record = self
            .records()
            .into_iter()
            .find(|r| r.addon_id.as_deref() == Some(id))
            .ok_or(NOT_CONVERTED_HERE)?;
        let mut log = |line: &str| self.push_log(line);
        self.converter.ensure_engine(&mut log).await?;
        let _slot = self.slot.lock().await;
        self.rebuild(&record, true).await?;
        self.host.installed_changed();
        self.installed()
            .await?
            .into_iter()
            .find(|a| a.id == id && Some(&a.profile_path) == record.profile_path.as_ref())
            .ok_or_else(|| NOTHING_STAGED.into())
    }

    /// The weekly update for one record: fetch the store's latest and rebuild
    /// when its version changed. `manual` also rebuilds a local source.
    async fn rebuild(&self, record: &ConversionRecord, manual: bool) -> Result<(), String> {
        let firefox = match self.target().await {
            Ok(target) => target.firefox,
            Err(error) => {
                // Without Firefox, the weekly pass tries again next week.
                self.history.lock().unwrap().stamp_update_check(record.id);
                return Err(error);
            }
        };
        let source = match &record.store_id {
            Some(store) => {
                let crx = match download_crx(store, &self.paths.cache.join("downloads")).await {
                    Ok(crx) => crx,
                    Err(error) => {
                        // A store hiccup waits for next week rather than spin.
                        self.history.lock().unwrap().stamp_update_check(record.id);
                        return Err(error);
                    }
                };
                let manifest = inspect(&crx).unwrap_or_default();
                let Some(latest) = manifest.version.filter(|v| version_changed(record.version.as_deref(), v)) else {
                    self.history.lock().unwrap().stamp_update_check(record.id);
                    return Ok(());
                };
                let archived = archive_source(&crx, record.resolved_app_name(), &self.paths.sources()).unwrap_or(crx);
                self.history
                    .lock()
                    .unwrap()
                    .update_source(record.id, &archived.to_string_lossy());
                (archived, latest, manifest.icon)
            }
            None if manual => {
                let path = PathBuf::from(&record.source_path);
                let manifest = inspect(&path).unwrap_or_default();
                let version = manifest.version.or(record.version.clone()).unwrap_or_default();
                (path, version, manifest.icon)
            }
            None => return Ok(()),
        };
        let (input, latest, icon) = source;
        let mut ignore = |_: &str| {};
        // Never started or restarted: a profile that's open takes it at its
        // next start, and persist replaces the copy Firefox runs in place.
        let result = self
            .convert_firefox(
                &input,
                record.resolved_app_name(),
                &firefox,
                record.profile_path.as_deref(),
                false,
                false,
                CancellationToken::new(),
                &mut ignore,
                None,
            )
            .await;
        let mut history = self.history.lock().unwrap();
        match result {
            Ok(_) => {
                history.mark_updated(record.id, &latest, icon);
                Ok(())
            }
            Err(error) => {
                history.stamp_update_check(record.id);
                history.mark_update_failed(record.id);
                Err(match error {
                    RunError::Persist(e) => e.to_string(),
                    RunError::Start(m) => m,
                    RunError::NothingStaged => NOTHING_STAGED.into(),
                    _ => STOPPED_PARTWAY.into(),
                })
            }
        }
    }

    /// Poll the store for the covered records due this week and rebuild the
    /// ones that changed. Silent; a failure posts a notification.
    pub async fn auto_update_pass(&self) {
        if !self.settings().auto_update || self.user_run.load(Ordering::SeqCst) || !self.converter.engine_current() {
            return;
        }
        // A conversion the user starts meanwhile waits for this.
        let Ok(_slot) = self.slot.try_lock() else { return };
        self.prune_deleted().await;
        let now = Utc::now();
        let unlimited = self.host.firefox_unlimited();
        let due: Vec<ConversionRecord> = self
            .records()
            .into_iter()
            .filter(|r| covers(r, unlimited) && due_for_update_check(r.last_update_check, now))
            .collect();
        let mut changed = false;
        for record in due {
            let before = self.history.lock().unwrap().get(record.id).and_then(|r| r.version);
            match self.rebuild(&record, false).await {
                Ok(()) => changed |= self.history.lock().unwrap().get(record.id).and_then(|r| r.version) != before,
                Err(_) if self.history.lock().unwrap().get(record.id).and_then(|r| r.last_update_failed) == Some(true) => {
                    self.host.update_failed(record.resolved_app_name());
                }
                Err(_) => {}
            }
        }
        if changed {
            self.host.installed_changed();
        }
    }

    /// At launch: bring the engine up to date, then run the weekly store
    /// update now and once a day. The per-record weekly gate makes most
    /// days a no-op.
    pub async fn run_background(self: Arc<Self>) {
        let mut log = |line: &str| self.push_log(line);
        let _ = self.converter.update_engine(&mut log).await;
        loop {
            self.auto_update_pass().await;
            tokio::time::sleep(StdDuration::from_secs(24 * 3600)).await;
        }
    }

    // MARK: Viaduct handoff

    /// Take over what Viaduct for Mac left in the shared state folder: drop
    /// its Add to Firefox button, which reaches nothing once Viaduct 1.6
    /// deletes its native host, then bring over its records once (`viaduct`
    /// reads them; none skips this). A button persist can't remove now stays
    /// for the next launch.
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    pub async fn take_over_from_viaduct(&self, viaduct: Option<impl FnOnce() -> Vec<ConversionRecord>>) -> Result<TakeOver, PersistError> {
        let mut kept = self.persist.list().await?;
        let buttons: Vec<persist::PersistAddon> = kept.iter().filter(|a| a.id == VIADUCT_STORE_BUTTON).cloned().collect();
        let mut removed = Vec::new();
        for button in buttons {
            match self.persist.uninstall(&button.id, Some(&button.profile_path), false).await {
                Ok(()) => {
                    kept.retain(|a| !(a.id == button.id && a.profile_path == button.profile_path));
                    removed.push(button);
                }
                Err(error) => self.push_log(&format!("Couldn't remove Viaduct's Add to Firefox button yet: {error}")),
            }
        }
        let marker = self.paths.config.join("viaduct-history-imported");
        if let Some(read) = viaduct
            && !marker.exists()
        {
            let records = read();
            self.history.lock().unwrap().import(records, &kept, &self.paths.sources());
            let _ = std::fs::create_dir_all(&self.paths.config);
            let _ = std::fs::write(&marker, "");
        }
        Ok(TakeOver {
            kept: kept.len(),
            viaduct_buttons: removed,
        })
    }

    // MARK: Free plan

    pub fn pending_free_removals(&self) -> Vec<ConversionRecord> {
        self.history.lock().unwrap().pending_free_removals()
    }

    pub fn keep_free_extensions(&self, covered: impl Fn(&ConversionRecord) -> bool) {
        self.history.lock().unwrap().keep_free_extensions(covered);
    }

    /// Remove the free-plan add-ons whose time is up and return them. One
    /// that doesn't go keeps its record and date for the next sweep.
    pub async fn remove_expired_free_extensions(&self, now: DateTime<Utc>) -> Vec<ConversionRecord> {
        let due: Vec<Uuid> = self
            .records()
            .iter()
            .filter(|r| r.free_removes_at.is_some_and(|at| at <= now))
            .map(|r| r.id)
            .collect();
        let mut removed = Vec::new();
        for id in due {
            // Each removal can wait on Firefox; meanwhile a license can keep
            // the rest, so go by the record as it is now.
            let Some(record) = self.history.lock().unwrap().get(id) else { continue };
            if !record.free_removes_at.is_some_and(|at| at <= now) {
                continue;
            }
            if self.remove_record(id, false).await.is_ok() {
                removed.push(record);
            }
        }
        if !removed.is_empty() {
            self.host.installed_changed();
        }
        removed
    }
}

/// The history as the free plan sees it.
pub struct FreeHistory<P: Client = NodePersist, C: Converter = NodeConverter>(pub Arc<Core<P, C>>);

fn free_addon(record: &ConversionRecord) -> Option<crate::free_plan::FreeAddon> {
    Some(crate::free_plan::FreeAddon {
        id: record.id.to_string(),
        name: record.name.clone(),
        removes_at: record.free_removes_at?,
    })
}

impl<P: Client, C: Converter> crate::free_plan::FreeConversions for FreeHistory<P, C> {
    fn pending_removals(&self) -> crate::free_plan::BoxFuture<'_, Vec<crate::free_plan::FreeAddon>> {
        Box::pin(async move { self.0.pending_free_removals().iter().filter_map(free_addon).collect() })
    }

    fn keep_all(&self) -> crate::free_plan::BoxFuture<'_, ()> {
        Box::pin(async move { self.0.keep_free_extensions(|r| r.browser == Browser::Firefox) })
    }

    fn remove_expired(&self, now: DateTime<Utc>) -> crate::free_plan::BoxFuture<'_, Vec<crate::free_plan::FreeAddon>> {
        Box::pin(async move {
            let removed = self.0.remove_expired_free_extensions(now).await;
            // A removed record has no date left to read; it had one that was due.
            removed
                .iter()
                .map(|r| crate::free_plan::FreeAddon {
                    id: r.id.to_string(),
                    name: r.name.clone(),
                    removes_at: r.free_removes_at.unwrap_or(now),
                })
                .collect()
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::persist::tests::{FakePersist, addon, profile, result};
    use std::sync::atomic::AtomicUsize;

    type Args = Vec<OsString>;

    /// The CLI as a closure over its arguments, returning the exit code.
    struct FakeConverter {
        run: Box<dyn Fn(&Args) -> i32 + Send + Sync>,
        runs: Mutex<Vec<Args>>,
    }

    impl Converter for FakeConverter {
        fn engine_current(&self) -> bool {
            true
        }
        async fn ensure_engine(&self, _log: &mut (dyn FnMut(&str) + Send)) -> Result<(), String> {
            Ok(())
        }
        async fn update_engine(&self, _log: &mut (dyn FnMut(&str) + Send)) -> Result<(), String> {
            Ok(())
        }
        async fn run(&self, args: Args, _cancel: CancellationToken, on_line: &mut (dyn FnMut(&str) + Send)) -> Result<Ending, String> {
            self.runs.lock().unwrap().push(args.clone());
            on_line("› Extracting Dark Reader.crx …");
            Ok(Ending::Exited((self.run)(&args)))
        }
    }

    #[derive(Default)]
    struct FakeHost {
        limit_reached: AtomicBool,
        unlimited: AtomicBool,
        spent: AtomicUsize,
        changed: AtomicUsize,
        failed: Mutex<Vec<String>>,
        progress: Mutex<Vec<Progress>>,
    }

    impl Host for FakeHost {
        fn progress(&self, progress: &Progress) {
            self.progress.lock().unwrap().push(progress.clone());
        }
        fn installed_changed(&self) {
            self.changed.fetch_add(1, Ordering::SeqCst);
        }
        fn update_failed(&self, name: &str) {
            self.failed.lock().unwrap().push(name.into());
        }
        fn can_convert(&self) -> bool {
            !self.limit_reached.load(Ordering::SeqCst)
        }
        fn firefox_unlimited(&self) -> bool {
            self.unlimited.load(Ordering::SeqCst)
        }
        fn spend_free_conversion(&self) {
            self.spent.fetch_add(1, Ordering::SeqCst);
        }
        fn free_plan_changed(&self) {}
    }

    struct Fixture {
        _tmp: tempfile::TempDir,
        paths: Paths,
        fake: FakePersist,
        host: Arc<FakeHost>,
    }

    fn fixture() -> Fixture {
        let tmp = tempfile::tempdir().unwrap();
        let paths = Paths {
            config: tmp.path().join("config"),
            cache: tmp.path().join("cache"),
            data: tmp.path().join("data"),
        };
        let fake = FakePersist::default();
        fake.state.lock().unwrap().profiles = vec![profile("default-release", "/profiles/a", true, false)];
        Fixture {
            _tmp: tmp,
            paths,
            fake,
            host: Arc::new(FakeHost::default()),
        }
    }

    fn write_staged_manifest(out: &Path) {
        let staged = out.join("staged_extension");
        std::fs::create_dir_all(&staged).unwrap();
        std::fs::write(
            staged.join("manifest.json"),
            r#"{"manifest_version": 2, "browser_specific_settings": {"gecko": {"id": "dr@lavaduct"}}}"#,
        )
        .unwrap();
    }

    /// A CLI that stages an add-on in its -o folder and exits `code`.
    fn staging_cli(code: i32) -> FakeConverter {
        FakeConverter {
            run: Box::new(move |args| {
                write_staged_manifest(Path::new(&args[2]));
                code
            }),
            runs: Mutex::new(Vec::new()),
        }
    }

    fn core(f: &Fixture, cli: FakeConverter) -> Core<FakePersist, FakeConverter> {
        Core::with(f.paths.clone(), f.fake.clone(), cli, f.host.clone())
    }

    fn crx_dir(f: &Fixture, name: &str, version: &str) -> PathBuf {
        let dir = f.paths.data.join("input").join(name);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("manifest.json"), format!(r#"{{"name":"{name}","version":"{version}"}}"#)).unwrap();
        dir
    }

    fn strings(args: &[OsString]) -> Vec<String> {
        args.iter().map(|a| a.to_string_lossy().into_owned()).collect()
    }

    // FirefoxConversionTests

    #[test]
    fn convert_arguments_follow_the_spec() {
        let out = Path::new("/cache/Dark Reader");
        assert_eq!(
            strings(&convert_args(Path::new("/downloads/Dark Reader.crx"), out)),
            ["/downloads/Dark Reader.crx", "-o", "/cache/Dark Reader", "--native-hosts", "--force"]
        );
    }

    #[test]
    fn output_dir_is_one_safe_folder_per_name() {
        let root = Path::new("/root");
        assert_eq!(output_dir("Dark Reader", root), root.join("Dark Reader"));
        assert_eq!(output_dir("Save/Share: Pro", root).file_name().unwrap(), "Save-Share- Pro");
        assert_eq!(output_dir("a\\b*c?d", root).file_name().unwrap(), "a-b-c-d");
        assert_eq!(output_dir("..", root).file_name().unwrap(), "extension");
        assert_eq!(output_dir("  ", root).file_name().unwrap(), "extension");
        assert_eq!(output_dir("Trailing. ", root).file_name().unwrap(), "Trailing");
    }

    #[test]
    fn only_a_fresh_manifest_counts_as_staged_output() {
        let tmp = tempfile::tempdir().unwrap();
        let out = tmp.path().join("out");
        assert_eq!(staged_extension(&out), None);
        write_staged_manifest(&out);
        assert_eq!(staged_extension(&out), Some(out.join("staged_extension")));
        clear_output(&out);
        assert_eq!(staged_extension(&out), None);
    }

    // FirefoxAutoUpdateTests

    #[tokio::test]
    async fn a_firefox_rebuild_never_starts_or_restarts_firefox() {
        let f = fixture();
        f.fake.state.lock().unwrap().install_result = Some(Ok(result("dr@lavaduct", "/p/default-release", false)));
        let core = core(&f, staging_cli(0));
        let out = output_dir("Dark Reader", &f.paths.cache);
        let done = core
            .convert_firefox(
                Path::new("/tmp/x.crx"),
                "Dark Reader",
                "/usr/bin/firefox",
                Some("/p/default-release"),
                false,
                false,
                CancellationToken::new(),
                &mut |_| {},
                None,
            )
            .await
            .unwrap();
        assert_eq!(done.id, "dr@lavaduct");
        assert_eq!(*core.converter.runs.lock().unwrap(), vec![convert_args(Path::new("/tmp/x.crx"), &out)]);
        let s = f.fake.state.lock().unwrap();
        assert_eq!(s.installs.len(), 1);
        let call = &s.installs[0];
        assert_eq!(call.staged, out.join("staged_extension"));
        assert_eq!(call.profile.as_deref(), Some("/p/default-release"));
        assert_eq!(call.firefox, "/usr/bin/firefox");
        assert!(!call.restart);
        assert!(!call.launch);
    }

    #[tokio::test]
    async fn a_firefox_rebuild_needs_a_staged_manifest() {
        let f = fixture();
        let out = output_dir("Dark Reader", &f.paths.cache);
        write_staged_manifest(&out); // left over from an earlier run
        let cli = FakeConverter {
            run: Box::new(|_| 0),
            runs: Mutex::new(Vec::new()),
        };
        let core = core(&f, cli);
        let error = core
            .convert_firefox(Path::new("/tmp/x.crx"), "Dark Reader", "/usr/bin/firefox", None, false, false, CancellationToken::new(), &mut |_| {}, None)
            .await
            .unwrap_err();
        assert_eq!(error, RunError::NothingStaged);
        assert!(f.fake.state.lock().unwrap().installs.is_empty());
        assert_eq!(staged_extension(&out), None);
    }

    #[tokio::test]
    async fn a_firefox_rebuild_stops_on_a_cli_error() {
        let f = fixture();
        let core = core(&f, staging_cli(1));
        let error = core
            .convert_firefox(Path::new("/tmp/x.crx"), "Dark Reader", "/usr/bin/firefox", None, false, false, CancellationToken::new(), &mut |_| {}, None)
            .await
            .unwrap_err();
        assert_eq!(error, RunError::Cli(1));
        assert!(f.fake.state.lock().unwrap().installs.is_empty());
    }

    #[test]
    fn covers_follows_the_license_and_the_store() {
        let mut store = ConversionRecord::firefox("Dark Reader", "/s", "Dark Reader");
        store.store_id = Some("eimadpbcbfnmbkopoojfekhnkhdbieeh".into());
        let local = ConversionRecord::firefox("Local", "/s", "Local");
        assert!(covers(&store, true));
        assert!(!covers(&store, false));
        assert!(!covers(&local, true));
    }

    // UpdatePolicyTests

    #[test]
    fn version_changed_is_plain_inequality() {
        assert!(version_changed(Some("1.2.0"), "1.3.0"));
        assert!(!version_changed(Some("1.2.0"), "1.2.0"));
        assert!(version_changed(None, "1.0.0"), "nil stored → unknown → treat as changed");
    }

    #[test]
    fn the_weekly_gate() {
        let now = Utc::now();
        assert!(due_for_update_check(None, now));
        assert!(!due_for_update_check(Some(now - Duration::days(3)), now));
        assert!(due_for_update_check(Some(now - Duration::days(8)), now));
    }

    // ConversionHistoryTests

    #[test]
    fn records_written_before_firefox_decode_as_safari() {
        let json = r#"[{"id":"5C1F9E9A-0B5D-4E8B-9C59-3F2A1D7E6B10","name":"Dark Reader","sourcePath":"/sources/Dark Reader.crx","appName":"Dark Reader","installedPath":"/Applications/Dark Reader.app","date":783820800,"adHoc":false,"lastUpdateFailed":true,"iconData":"iVBORw0KGgo=","storeId":"eimadpbcbfnmbkopoojfekhnkhdbieeh","chromeId":"eimadpbcbfnmbkopoojfekhnkhdbieeh","version":"4.9.99","lastUpdateCheck":783907200,"freeRemovesAt":784425600}]"#;
        let records: Vec<ConversionRecord> = serde_json::from_str(json).unwrap();
        let rec = &records[0];
        assert_eq!(rec.browser, Browser::Safari);
        assert_eq!(rec.addon_id, None);
        assert_eq!(rec.profile_path, None);
        assert_eq!(rec.id.to_string().to_uppercase(), "5C1F9E9A-0B5D-4E8B-9C59-3F2A1D7E6B10");
        assert_eq!(rec.installed_path.as_deref(), Some("/Applications/Dark Reader.app"));
        assert_eq!(rec.date.timestamp(), 978_307_200 + 783_820_800);
        assert_eq!((rec.ad_hoc, rec.last_update_failed), (Some(false), Some(true)));
        assert_eq!(rec.icon_data.as_deref(), Some(&[0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a][..]));
        assert_eq!(rec.chrome_id.as_deref(), Some("eimadpbcbfnmbkopoojfekhnkhdbieeh"));
        assert_eq!(rec.version.as_deref(), Some("4.9.99"));
        assert_eq!(rec.last_update_check.unwrap().timestamp(), 978_307_200 + 783_907_200);
        assert_eq!(rec.free_removes_at.unwrap().timestamp(), 978_307_200 + 784_425_600);

        // And back the way Swift wrote it.
        let again = serde_json::to_value(rec).unwrap();
        assert_eq!(again["id"], "5C1F9E9A-0B5D-4E8B-9C59-3F2A1D7E6B10");
        assert_eq!(again["date"], 783_820_800.0);
        assert_eq!(again["iconData"], "iVBORw0KGgo=");
        assert_eq!(again["browser"], "safari");
        assert!(again.get("addonId").is_none());
    }

    #[test]
    fn firefox_fields_survive_a_save_and_reload() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("history.json");
        let mut rec = ConversionRecord::firefox("Dark Reader", "/s/Dark Reader.crx", "Dark Reader");
        rec.addon_id = Some("darkreader@viaduct".into());
        rec.profile_path = Some("/profiles/a".into());
        History::load(path.clone()).add(rec.clone());
        let loaded = History::load(path).records;
        assert_eq!(loaded.len(), 1);
        assert_eq!(loaded[0].browser, Browser::Firefox);
        assert_eq!(loaded[0].addon_id.as_deref(), Some("darkreader@viaduct"));
        assert_eq!(loaded[0].profile_path.as_deref(), Some("/profiles/a"));
        assert_eq!(loaded[0].date.timestamp_millis(), rec.date.timestamp_millis());
    }

    #[test]
    fn convert_again_replaces_only_that_browser_and_profile() {
        let mut history = History::in_memory();
        let mut safari = ConversionRecord::firefox("Dark Reader", "/s", "Dark Reader");
        safari.browser = Browser::Safari;
        history.add(safari);
        let firefox = |version: &str, profile: &str| {
            let mut r = ConversionRecord::firefox("Dark Reader", "/s", "Dark Reader");
            r.version = Some(version.into());
            r.profile_path = Some(profile.into());
            r
        };
        history.add(firefox("4.9.99", "/profiles/a"));
        history.add(firefox("4.9.100", "/profiles/a"));
        assert_eq!(history.records.iter().map(|r| r.browser).collect::<Vec<_>>(), [Browser::Firefox, Browser::Safari]);
        assert_eq!(history.records[0].version.as_deref(), Some("4.9.100"));
        history.add(firefox("4.9.100", "/profiles/b"));
        assert_eq!(history.records.len(), 3);
    }

    #[test]
    fn archiving_keeps_one_slot_per_name_and_convert_again_keeps_it() {
        let tmp = tempfile::tempdir().unwrap();
        let crx = tmp.path().join("x.crx");
        std::fs::write(&crx, "crx").unwrap();
        let root = tmp.path().join("sources");
        let first = archive_source(&crx, "Dark Reader", &root).unwrap();
        assert_eq!(first, root.join("firefox").join("Dark Reader.crx"));
        assert_eq!(archive_source(&first, "Dark Reader", &root), Some(first.clone()));
        assert_eq!(std::fs::read(&first).unwrap(), b"crx");
    }

    fn with_two_profiles(f: &Fixture, core: &Core<FakePersist, FakeConverter>) -> PathBuf {
        let crx = f.paths.data.join("x.crx");
        std::fs::create_dir_all(&f.paths.data).unwrap();
        std::fs::write(&crx, "crx").unwrap();
        let source = archive_source(&crx, "Dark Reader", &f.paths.sources()).unwrap();
        for p in ["/profiles/a", "/profiles/b"] {
            let mut r = ConversionRecord::firefox("Dark Reader", &source.to_string_lossy(), "Dark Reader");
            r.addon_id = Some("darkreader@viaduct".into());
            r.profile_path = Some(p.into());
            r.date = Utc::now() - Duration::seconds(5);
            core.history.lock().unwrap().add(r);
        }
        source
    }

    #[tokio::test]
    async fn removing_a_firefox_record_uninstalls_it_through_persist() {
        let f = fixture();
        f.fake.state.lock().unwrap().kept = vec![addon("darkreader@viaduct", "/profiles/a")];
        let core = core(&f, staging_cli(0));
        let mut rec = ConversionRecord::firefox("Dark Reader", "/s", "Dark Reader");
        rec.addon_id = Some("darkreader@viaduct".into());
        rec.profile_path = Some("/profiles/a".into());
        core.history.lock().unwrap().add(rec.clone());
        core.remove_record(rec.id, false).await.unwrap();
        // A plain Remove never restarts Firefox.
        assert_eq!(
            f.fake.state.lock().unwrap().uninstalls,
            vec![crate::persist::tests::Uninstall {
                id: "darkreader@viaduct".into(),
                profile: Some("/profiles/a".into()),
                restart: false
            }]
        );
        assert!(core.records().is_empty());
    }

    #[tokio::test]
    async fn a_record_stays_when_firefox_refuses_the_removal_and_restart_is_offered() {
        let f = fixture();
        {
            let mut s = f.fake.state.lock().unwrap();
            s.kept = vec![addon("darkreader@viaduct", "/profiles/a")];
            s.uninstall_error = Some(PersistError::Failed(
                "Firefox has /profiles/a open and has to restart before the add-on's data can be removed. Quit it first, or drop --no-firefox-restart.".into(),
            ));
        }
        let core = core(&f, staging_cli(0));
        let mut rec = ConversionRecord::firefox("Dark Reader", "/s", "Dark Reader");
        rec.addon_id = Some("darkreader@viaduct".into());
        rec.profile_path = Some("/profiles/a".into());
        core.history.lock().unwrap().add(rec);
        assert_eq!(core.remove_addon("darkreader@viaduct", false).await, Err(persist::RESTART_NOTICE.into()));
        assert_eq!(core.records().len(), 1);

        f.fake.state.lock().unwrap().uninstall_error = None; // what Restart Firefox runs
        core.remove_addon("darkreader@viaduct", true).await.unwrap();
        assert_eq!(
            f.fake.state.lock().unwrap().uninstalls.iter().map(|u| u.restart).collect::<Vec<_>>(),
            [false, true]
        );
        assert!(core.records().is_empty());
    }

    #[tokio::test]
    async fn removing_one_profiles_addon_keeps_the_source_the_other_uses() {
        let f = fixture();
        f.fake.state.lock().unwrap().kept = vec![addon("darkreader@viaduct", "/profiles/a"), addon("darkreader@viaduct", "/profiles/b")];
        let core = core(&f, staging_cli(0));
        let source = with_two_profiles(&f, &core);
        let first = core.records()[0].id;
        core.remove_record(first, false).await.unwrap();
        assert!(source.exists());
        let second = core.records()[0].id;
        core.remove_record(second, false).await.unwrap();
        assert!(!source.exists());
    }

    #[tokio::test]
    async fn the_installed_list_prunes_what_persist_no_longer_keeps() {
        let f = fixture();
        f.fake.state.lock().unwrap().kept = vec![addon("darkreader@viaduct", "/profiles/b")];
        let core = core(&f, staging_cli(0));
        let source = with_two_profiles(&f, &core);
        let listed = core.installed().await.unwrap();
        assert_eq!(listed.iter().map(|a| a.profile_path.as_str()).collect::<Vec<_>>(), ["/profiles/b"]);
        assert_eq!(
            core.records().iter().map(|r| r.profile_path.clone().unwrap()).collect::<Vec<_>>(),
            ["/profiles/b"]
        );
        assert!(source.exists());
    }

    #[tokio::test]
    async fn prune_keeps_records_when_persist_cant_be_asked() {
        let f = fixture();
        let core = core(&f, staging_cli(0));
        with_two_profiles(&f, &core);
        f.fake.state.lock().unwrap().list_error = Some(PersistError::Failed("node: bad option".into()));
        core.prune_deleted().await;
        assert_eq!(core.records().len(), 2);
    }

    // The conversion itself

    #[tokio::test]
    async fn a_conversion_records_spends_and_never_restarts_firefox() {
        let f = fixture();
        f.fake.state.lock().unwrap().install_result = Some(Ok(result("dr@lavaduct", "/profiles/a", false)));
        let core = core(&f, staging_cli(0));
        let input = crx_dir(&f, "Dark Reader", "4.9.99");
        let done = core.convert(&input.to_string_lossy()).await.unwrap();
        assert_eq!((done.id.as_str(), done.pending, done.arrival_note.clone()), ("dr@lavaduct", false, None));
        let install = f.fake.state.lock().unwrap().installs[0].clone();
        assert!(!install.restart);
        assert!(install.launch);
        let records = core.records();
        assert_eq!(records.len(), 1);
        assert_eq!(records[0].addon_id.as_deref(), Some("dr@lavaduct"));
        assert_eq!(records[0].version.as_deref(), Some("4.9.99"));
        assert!(records[0].free_removes_at.is_some(), "the free plan keeps it a week");
        assert!(Path::new(&records[0].source_path).starts_with(f.paths.sources()));
        assert_eq!(f.host.spent.load(Ordering::SeqCst), 1);
        let stages: Vec<Stage> = f.host.progress.lock().unwrap().iter().map(|p| p.stage).collect();
        assert_eq!(stages.first(), Some(&Stage::Converting));
        assert_eq!(stages.last(), Some(&Stage::Done));
        assert!(stages.contains(&Stage::Installing));
    }

    #[tokio::test]
    async fn a_licensed_conversion_is_kept() {
        let f = fixture();
        f.host.unlimited.store(true, Ordering::SeqCst);
        let core = core(&f, staging_cli(0));
        core.convert(&crx_dir(&f, "Dark Reader", "1").to_string_lossy()).await.unwrap();
        assert_eq!(core.records()[0].free_removes_at, None);
    }

    #[tokio::test]
    async fn the_free_limit_stops_before_anything_runs() {
        let f = fixture();
        f.host.limit_reached.store(true, Ordering::SeqCst);
        let core = core(&f, staging_cli(0));
        assert_eq!(core.convert(&crx_dir(&f, "Dark Reader", "1").to_string_lossy()).await, Err(FREE_LIMIT.into()));
        assert!(core.converter.runs.lock().unwrap().is_empty());
        assert_eq!(f.host.spent.load(Ordering::SeqCst), 0);
    }

    #[tokio::test]
    async fn a_failed_conversion_spends_nothing_and_says_the_clis_reason() {
        let f = fixture();
        let cli = FakeConverter {
            run: Box::new(|_| 1),
            runs: Mutex::new(Vec::new()),
        };
        let core = core(&f, cli);
        let input = crx_dir(&f, "Dark Reader", "1");
        assert_eq!(core.convert(&input.to_string_lossy()).await, Err(STOPPED_PARTWAY.into()));
        assert_eq!(f.host.spent.load(Ordering::SeqCst), 0);
        assert!(core.records().is_empty());
    }

    #[tokio::test]
    async fn a_profile_firefox_doesnt_have_open_waits_while_another_is_open() {
        let f = fixture();
        f.fake.state.lock().unwrap().profiles = vec![
            profile("default-release", "/profiles/a", true, true),
            profile("default", "/profiles/b", false, false),
        ];
        let core = core(&f, staging_cli(0));
        core.set_settings(None, Some("/profiles/b".into()), None).unwrap();
        let target = core.target().await.unwrap();
        assert_eq!(target.profile_path, "/profiles/b");
        assert_eq!(target.waits_for_profile.as_deref(), Some("default"));
        f.fake.state.lock().unwrap().install_result = Some(Ok(result("dr@lavaduct", "/profiles/b", true)));
        let done = core.convert(&crx_dir(&f, "Dark Reader", "1").to_string_lossy()).await.unwrap();
        assert!(!f.fake.state.lock().unwrap().installs[0].launch);
        assert_eq!(done.arrival_note.as_deref(), Some("Arrives the next time you open Firefox with the default profile."));
    }

    #[tokio::test]
    async fn firefox_without_a_profile_stops_before_converting() {
        let f = fixture();
        f.fake.state.lock().unwrap().profiles = vec![];
        let core = core(&f, staging_cli(0));
        assert_eq!(core.convert(&crx_dir(&f, "Dark Reader", "1").to_string_lossy()).await, Err(persist::NO_PROFILE.into()));
        assert!(core.converter.runs.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn expired_free_extensions_go_and_failures_stay_for_the_retry() {
        let f = fixture();
        f.fake.state.lock().unwrap().kept = vec![addon("a@x", "/profiles/a"), addon("b@x", "/profiles/a")];
        let core = core(&f, staging_cli(0));
        let now = Utc::now();
        for (name, id, at) in [("Due", "a@x", now - Duration::hours(1)), ("Later", "b@x", now + Duration::days(2))] {
            let mut r = ConversionRecord::firefox(name, &format!("/s/{name}"), name);
            r.addon_id = Some(id.into());
            r.profile_path = Some("/profiles/a".into());
            r.free_removes_at = Some(at);
            core.history.lock().unwrap().add(r);
        }
        let removed = core.remove_expired_free_extensions(now).await;
        assert_eq!(removed.iter().map(|r| r.name.as_str()).collect::<Vec<_>>(), ["Due"]);
        assert_eq!(core.records().iter().map(|r| r.name.as_str()).collect::<Vec<_>>(), ["Later"]);
        core.keep_free_extensions(|_| true);
        assert!(core.pending_free_removals().is_empty());
    }

    // Sources

    #[test]
    fn store_links_and_ids() {
        let id = "gebbhagfogifgggkldgodflihgfeippi";
        assert_eq!(store_id(id).as_deref(), Some(id));
        assert_eq!(
            store_id(&format!("https://chromewebstore.google.com/detail/return-youtube-dislike/{id}?hl=en")).as_deref(),
            Some(id)
        );
        assert_eq!(store_id(&format!("https://chrome.google.com/webstore/detail/x/{id}")).as_deref(), Some(id));
        assert_eq!(store_id("https://example.com/gebbhagfogifgggkldgodflihgfeippi"), None);
        assert_eq!(store_id("/Users/me/Downloads/ext.crx"), None);
        assert_eq!(store_id("GEBBHAGFOGIFGGGKLDGODFLIHGFEIPPI"), None);
    }

    #[test]
    fn chrome_ids_come_from_the_path_or_the_key() {
        let id = "eimadpbcbfnmbkopoojfekhnkhdbieeh";
        assert_eq!(chrome_id_for_source(Path::new(&format!("/cache/{id}.crx")), None).as_deref(), Some(id));
        assert_eq!(chrome_id_for_source(Path::new(&format!("/Chrome/Extensions/{id}/4.9.99_0")), None).as_deref(), Some(id));
        assert_eq!(chrome_id_for_source(Path::new("/Downloads/ext.zip"), None), None);
        // Three zero bytes as the key: SHA-256 starts 709e80c8…, written a–p.
        let derived = chrome_id_from_key("AAAA").unwrap();
        assert_eq!(derived, "hajoiamiieihkcebbobooenpljpcckig");
        let key = "AAAA";
        let info = ManifestInfo {
            key: Some(key.into()),
            ..ManifestInfo::default()
        };
        assert_eq!(chrome_id_for_source(Path::new("/Downloads/ext.zip"), Some(&info)), Some(derived));
    }

    fn zip_bytes(files: &[(&str, &str)]) -> Vec<u8> {
        let mut out = Cursor::new(Vec::new());
        let mut zip = zip::ZipWriter::new(&mut out);
        for (name, body) in files {
            zip.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            std::io::Write::write_all(&mut zip, body.as_bytes()).unwrap();
        }
        zip.finish().unwrap();
        out.into_inner()
    }

    #[test]
    fn manifests_are_read_from_crx_zip_and_folder_with_locale_names() {
        let tmp = tempfile::tempdir().unwrap();
        let files = [
            ("manifest.json", "\u{feff}{\"name\":\"__MSG_appName__\",\"version\":\"6.1.2\",\"default_locale\":\"en\"}"),
            ("_locales/en/messages.json", r#"{"AppName":{"message":"Return YouTube Dislike"}}"#),
        ];
        let zip = zip_bytes(&files);
        let zip_path = tmp.path().join("ext.zip");
        std::fs::write(&zip_path, &zip).unwrap();
        // CRX3: magic, version 3, a 4-byte header, then the zip.
        let mut crx = b"Cr24".to_vec();
        crx.extend(3u32.to_le_bytes());
        crx.extend(4u32.to_le_bytes());
        crx.extend([0u8; 4]);
        crx.extend(&zip);
        let crx_path = tmp.path().join("ext.crx");
        std::fs::write(&crx_path, crx).unwrap();
        let folder = tmp.path().join("folder");
        std::fs::create_dir_all(folder.join("_locales/en")).unwrap();
        for (name, body) in files {
            std::fs::write(folder.join(name), body).unwrap();
        }
        for source in [&zip_path, &crx_path, &folder] {
            let info = inspect(source).unwrap();
            assert_eq!(info.name.as_deref(), Some("Return YouTube Dislike"), "{source:?}");
            assert_eq!(info.version.as_deref(), Some("6.1.2"));
        }
        assert_eq!(inspect(&tmp.path().join("missing.zip")), None);
    }

    #[test]
    fn the_largest_icon_that_is_an_image_wins() {
        let tmp = tempfile::tempdir().unwrap();
        let png = |marker: u8| [b"\x89PNG\r\n\x1a\n".as_slice(), &[marker]].concat();
        let write = |dir: &Path, manifest: &str, files: &[(&str, &[u8])]| {
            std::fs::create_dir_all(dir.join("icons")).unwrap();
            std::fs::write(dir.join("manifest.json"), manifest).unwrap();
            for (name, body) in files {
                std::fs::write(dir.join(name), body).unwrap();
            }
        };

        // 128 isn't an image, so 48 beats 16; a leading slash means the extension's root.
        let sized = tmp.path().join("sized");
        write(
            &sized,
            r#"{"name":"A","icons":{"16":"icons/16.png","128":"icons/128.png","48":"/icons/48.png"}}"#,
            &[("icons/16.png", &png(16)), ("icons/128.png", b"not an image"), ("icons/48.png", &png(48))],
        );
        assert_eq!(inspect(&sized).unwrap().icon, Some(png(48)));

        // A path out of the folder never reads, so the toolbar button's icon wins.
        let button = tmp.path().join("button");
        std::fs::write(tmp.path().join("outside.png"), png(1)).unwrap();
        write(
            &button,
            r#"{"name":"B","icons":{"128":"../outside.png"},"action":{"default_icon":"./icons/b.png"}}"#,
            &[("icons/b.png", &png(2))],
        );
        let icon = inspect(&button).unwrap().icon.unwrap();
        assert_eq!(icon, png(2));
        assert!(icon_url(&icon).unwrap().starts_with("data:image/png;base64,"));

        let bare = tmp.path().join("bare");
        write(&bare, r#"{"name":"C"}"#, &[]);
        assert_eq!(inspect(&bare).unwrap().icon, None);
    }

    #[test]
    fn settings_round_trip_and_a_new_firefox_forgets_the_profile() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("settings.json");
        assert_eq!(Settings::load(&path), Settings::default());
        let settings = Settings {
            firefox: Some("/usr/bin/firefox".into()),
            profile: Some("/profiles/a".into()),
            auto_update: true,
        };
        settings.save(&path).unwrap();
        assert_eq!(Settings::load(&path), settings);
        let json: serde_json::Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert_eq!(json["autoUpdate"], true);

        let f = fixture();
        let core = core(&f, staging_cli(0));
        core.set_settings(Some("/usr/bin/firefox".into()), Some("/profiles/a".into()), Some(true)).unwrap();
        core.set_settings(Some("/opt/firefox-esr/firefox".into()), None, None).unwrap();
        assert_eq!(core.settings().profile, None);
        assert!(core.settings().auto_update);
    }

    /// A Firefox record as Viaduct for Mac wrote it.
    fn viaduct_record(addon: &str, profile: &str, source: &Path) -> ConversionRecord {
        let mut r = ConversionRecord::firefox("Dark Reader", &source.to_string_lossy(), "Dark Reader");
        r.addon_id = Some(addon.into());
        r.profile_path = Some(profile.into());
        r.store_id = Some("eimadpbcbfnmbkopoojfekhnkhdbieeh".into());
        r
    }

    #[test]
    fn reads_viaduct_history_as_swift_wrote_it() {
        use base64::Engine;
        // JSONEncoder's defaults: dates as seconds since 2001, data as base64.
        let json = r#"[{"id":"9F2C1A7E-1B3D-4C5E-8F90-A1B2C3D4E5F6","name":"Claude","sourcePath":"/v/Claude.src","date":786000000.5,"storeId":"fcoeoabgfenejglbffodgkkbkcdhcgfn"},
            {"id":"0A1B2C3D-4E5F-6071-8293-A4B5C6D7E8F9","name":"Dark Reader","sourcePath":"/v/firefox/Dark Reader.zip","appName":"Dark Reader","date":786000001,"iconData":"iVBORw==","browser":"firefox","addonId":"dr@lavaduct","profilePath":"/profiles/a","version":"4.9.99"},
            {"broken":true}]"#;
        let records = decode_viaduct_history(&base64::engine::general_purpose::STANDARD.encode(json));
        assert_eq!(records.len(), 2);
        assert_eq!(records[0].browser, Browser::Safari);
        assert_eq!(records[1].browser, Browser::Firefox);
        assert_eq!(records[1].addon_id.as_deref(), Some("dr@lavaduct"));
        assert_eq!(records[1].icon_data.as_deref(), Some(&[0x89, b'P', b'N', b'G'][..]));
        assert!(decode_viaduct_history("not base64").is_empty());
    }

    #[tokio::test]
    async fn taking_over_from_viaduct_drops_its_button_and_brings_its_records() {
        let f = fixture();
        f.fake.state.lock().unwrap().kept = vec![
            addon(VIADUCT_STORE_BUTTON, "/profiles/a"),
            addon("dr@lavaduct", "/profiles/a"),
            addon("ublock@lavaduct", "/profiles/a"),
        ];
        let core = core(&f, staging_cli(0));
        let viaduct_sources = f.paths.data.join("viaduct-sources");
        std::fs::create_dir_all(&viaduct_sources).unwrap();
        let zip = viaduct_sources.join("Dark Reader.zip");
        std::fs::write(&zip, "zip").unwrap();
        // uBlock already has a record of Lavaduct's own, which stays.
        let mut own = viaduct_record("ublock@lavaduct", "/profiles/a", Path::new("/own/uBlock.zip"));
        own.name = "uBlock Origin".into();
        core.history.lock().unwrap().add(own.clone());
        let mut safari = viaduct_record("dr@lavaduct", "/profiles/a", &zip);
        safari.browser = Browser::Safari;
        let viaduct = vec![
            viaduct_record("dr@lavaduct", "/profiles/a", &zip),
            viaduct_record("ublock@lavaduct", "/profiles/a", &zip),
            viaduct_record("gone@lavaduct", "/profiles/a", &zip),
            safari,
        ];

        let took = core.take_over_from_viaduct(Some(|| viaduct.clone())).await.unwrap();
        assert_eq!(took.kept, 2);
        assert_eq!(took.viaduct_buttons, vec![addon(VIADUCT_STORE_BUTTON, "/profiles/a")]);
        assert_eq!(
            f.fake.state.lock().unwrap().uninstalls,
            vec![crate::persist::tests::Uninstall {
                id: VIADUCT_STORE_BUTTON.into(),
                profile: Some("/profiles/a".into()),
                restart: false
            }]
        );
        let records = core.records();
        assert_eq!(records.len(), 2);
        assert!(records.iter().any(|r| r.id == own.id));
        let imported = records.iter().find(|r| r.addon_id.as_deref() == Some("dr@lavaduct")).unwrap();
        // Its source is a copy of Lavaduct's own, so dropping it never deletes Viaduct's.
        assert!(imported.source_path.starts_with(&*f.paths.sources().to_string_lossy()));
        core.remove_record(imported.id, false).await.unwrap();
        assert!(zip.exists());

        // The records come over once; the button check runs every time.
        let again = core.take_over_from_viaduct(Some(|| viaduct.clone())).await.unwrap();
        assert_eq!(again.kept, 1);
        assert!(again.viaduct_buttons.is_empty());
        assert_eq!(core.records().len(), 1);
    }

    #[tokio::test]
    async fn a_button_persist_cant_remove_waits_for_the_next_launch() {
        let f = fixture();
        {
            let mut s = f.fake.state.lock().unwrap();
            s.kept = vec![addon(VIADUCT_STORE_BUTTON, "/profiles/a")];
            s.uninstall_error = Some(PersistError::Failed("Firefox has /profiles/a open and has to restart".into()));
        }
        let core = core(&f, staging_cli(0));
        let none: Option<fn() -> Vec<ConversionRecord>> = None;
        let took = core.take_over_from_viaduct(none).await.unwrap();
        assert_eq!(took.kept, 1);
        assert!(took.viaduct_buttons.is_empty());
        assert!(!f.paths.config.join("viaduct-history-imported").exists());
        assert!(core.log_lines().iter().any(|l| l.contains("Add to Firefox button")));
    }

    // The Add to Firefox button

    const STORE_ID: &str = "eimadpbcbfnmbkopoojfekhnkhdbieeh";

    fn button_files(f: &Fixture) -> store_button::ButtonFiles {
        let addon = f.paths.data.join("bundled-store-button");
        std::fs::create_dir_all(&addon).unwrap();
        std::fs::write(addon.join("manifest.json"), r#"{"name":"Lavaduct","version":"0.0.0"}"#).unwrap();
        std::fs::write(addon.join("content.js"), "// page").unwrap();
        store_button::ButtonFiles {
            addon: Some(addon),
            host: Some(PathBuf::from("/apps/lavaduct-app")),
            manifest: Some(f.paths.data.join("hosts").join("com.wodiom.lavaduct.json")),
            registry: false,
            version: "2.1.0".into(),
        }
    }

    fn staged_version(staged: &Path) -> String {
        let manifest: serde_json::Value = serde_json::from_slice(&std::fs::read(staged.join("manifest.json")).unwrap()).unwrap();
        manifest["version"].as_str().unwrap().to_string()
    }

    #[tokio::test]
    async fn installing_the_button_stages_this_build_and_connects_the_host() {
        let f = fixture();
        f.fake.state.lock().unwrap().install_result = Some(Ok(result(store_button::BUTTON_ID, "/profiles/a", true)));
        let files = button_files(&f);
        let core = core(&f, staging_cli(0));

        let status = core.install_button(&files).await.unwrap();
        assert_eq!(status.state, store_button::ButtonState::On);
        assert_eq!(status.arrival_note.as_deref(), Some("Arrives the next time you open Firefox."));
        let install = f.fake.state.lock().unwrap().installs[0].clone();
        assert_eq!(staged_version(&install.staged), "2.1.0");
        assert!(install.staged.join("content.js").is_file());
        assert_eq!((install.profile.as_deref(), install.restart, install.launch), (Some("/profiles/a"), false, true));
        let manifest: serde_json::Value =
            serde_json::from_slice(&std::fs::read(files.manifest.as_ref().unwrap()).unwrap()).unwrap();
        assert_eq!(manifest["path"], "/apps/lavaduct-app");
        // It's Lavaduct's own, not something it converted.
        assert!(core.installed().await.unwrap().is_empty());
    }

    #[tokio::test]
    async fn removing_the_button_waits_for_a_yes_to_restart_firefox() {
        let f = fixture();
        let files = button_files(&f);
        store_button::register_host(&files).unwrap();
        {
            let mut s = f.fake.state.lock().unwrap();
            s.kept = vec![addon(store_button::BUTTON_ID, "/profiles/a")];
            s.uninstall_error = Some(PersistError::Failed("Firefox has /profiles/a open and has to restart".into()));
        }
        let core = core(&f, staging_cli(0));
        assert_eq!(core.remove_button(&files, false).await, Err(persist::RESTART_NOTICE.to_string()));
        assert!(files.manifest.as_ref().unwrap().exists());

        f.fake.state.lock().unwrap().uninstall_error = None;
        let status = core.remove_button(&files, true).await.unwrap();
        assert_eq!(status.state, store_button::ButtonState::Off);
        assert!(f.fake.state.lock().unwrap().uninstalls.last().unwrap().restart);
        assert!(!files.manifest.as_ref().unwrap().exists());
    }

    #[tokio::test]
    async fn a_launch_brings_old_copies_of_the_button_up_to_this_build() {
        let f = fixture();
        let files = button_files(&f);
        f.fake.state.lock().unwrap().kept = vec![addon(store_button::BUTTON_ID, "/profiles/b"), addon("dr@lavaduct", "/profiles/a")];
        let core = core(&f, staging_cli(0));
        core.sync_button(&files).await;
        let installs = f.fake.state.lock().unwrap().installs.clone();
        assert_eq!(installs.len(), 1);
        assert_eq!((installs[0].profile.as_deref(), installs[0].restart, installs[0].launch), (Some("/profiles/b"), false, false));
        assert!(files.manifest.as_ref().unwrap().exists());

        // No copy left anywhere: the host goes too.
        f.fake.state.lock().unwrap().kept.clear();
        core.sync_button(&files).await;
        assert!(!files.manifest.as_ref().unwrap().exists());
    }

    #[tokio::test]
    async fn a_store_install_past_the_free_limit_tells_the_store_page() {
        let f = fixture();
        f.host.limit_reached.store(true, Ordering::SeqCst);
        let core = core(&f, staging_cli(0));
        let link = format!("https://chromewebstore.google.com/detail/dark-reader/{STORE_ID}");
        assert_eq!(core.convert(&link).await, Err(FREE_LIMIT.to_string()));
        let status = core.store_status.get(STORE_ID).unwrap();
        assert_eq!((status.state, status.title.as_str()), (store_button::State::Failed, "Free conversions used up"));
    }

    #[tokio::test]
    async fn the_store_pages_remove_button_removes_what_lavaduct_made_from_it() {
        let f = fixture();
        f.fake.state.lock().unwrap().kept = vec![addon("dr@lavaduct", "/profiles/a")];
        let core = core(&f, staging_cli(0));
        core.history
            .lock()
            .unwrap()
            .add(viaduct_record("dr@lavaduct", "/profiles/a", Path::new("/own/Dark Reader.zip")));
        core.remove_from_store(STORE_ID, false).await;
        let status = core.store_status.get(STORE_ID).unwrap();
        assert_eq!((status.action, status.state), (store_button::Action::Remove, store_button::State::Done));
        assert!(f.fake.state.lock().unwrap().kept.is_empty());
        assert!(core.records().is_empty());
    }

    /// The real thing on this machine: needs Firefox, network, the bundled
    /// runtime and network access to npm. Converts Return YouTube Dislike into a
    /// throwaway Firefox profile, checks persist keeps it, then removes it.
    /// Persist's state goes to a temporary folder (its agent then gets a
    /// name of its own), so the add-ons and agent of a Lavaduct already on
    /// this machine are left alone.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore]
    async fn converts_a_store_extension_into_firefox_and_removes_it() {
        struct Quiet;
        impl Host for Quiet {
            fn progress(&self, p: &Progress) {
                eprintln!("progress: {:?} {:.2} {}", p.stage, p.fraction, p.message);
            }
            fn installed_changed(&self) {}
            fn update_failed(&self, _: &str) {}
            fn can_convert(&self) -> bool {
                true
            }
            fn firefox_unlimited(&self) -> bool {
                true
            }
            fn spend_free_conversion(&self) {}
            fn free_plan_changed(&self) {}
        }
        let tmp = tempfile::tempdir().unwrap();
        // SAFETY: an ignored test, run on its own; nothing reads the
        // environment concurrently.
        unsafe { std::env::set_var("LAVADUCT_STATE_DIR", tmp.path().join("lavaduct")) };
        let profile = tmp.path().join("profile");
        std::fs::create_dir_all(&profile).unwrap();
        let paths = Paths {
            config: tmp.path().join("config"),
            cache: tmp.path().join("cache"),
            data: tmp.path().join("data"),
        };
        let runtime = Runtime::locate(Some(&Path::new(env!("CARGO_MANIFEST_DIR")).join("resources")));
        let core = Core::new(paths, runtime, Arc::new(Quiet));
        core.set_settings(None, Some(profile.to_string_lossy().into_owned()), None).unwrap();
        let done = core.convert("gebbhagfogifgggkldgodflihgfeippi").await;
        for line in core.log_lines() {
            eprintln!("log: {line}");
        }
        let done = done.unwrap();
        eprintln!("converted: {done:?}");
        let listed = core.installed().await.unwrap();
        assert!(listed.iter().any(|a| a.id == done.id), "persist list: {listed:?}");
        let kept = core.persist.list().await.unwrap();
        assert!(kept.iter().any(|a| a.id == done.id));

        core.remove_addon(&done.id, false).await.unwrap();
        let kept = core.persist.list().await.unwrap();
        assert!(!kept.iter().any(|a| a.id == done.id), "still kept: {kept:?}");
        assert!(core.records().is_empty());
        // The Firefox persist started for the throwaway profile goes with it.
        let _ = std::process::Command::new("pkill").arg("-f").arg(&profile).status();
    }
}
