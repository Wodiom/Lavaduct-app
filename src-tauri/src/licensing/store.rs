//! The license key on this computer: the key itself in the OS keyring
//! (Windows Credential Manager, the Secret Service on Linux), and what it
//! unlocks in license.json next to the app's settings.

use std::fs;
use std::path::{Path, PathBuf};

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};

/// What a license key buys. The names are stored in license.json and sent to
/// the UI, so they never change.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LicenseTier {
    Firefox,
    Safari,
    Mixed,
}

impl LicenseTier {
    pub const ALL: [LicenseTier; 3] = [Self::Firefox, Self::Safari, Self::Mixed];

    pub fn display_name(self) -> &'static str {
        match self {
            Self::Firefox => "Firefox",
            Self::Safari => "Safari",
            Self::Mixed => "Mixed",
        }
    }

    /// Whether Firefox converts without the free-plan limits under this
    /// tier. Firefox is the only browser Lavaduct converts to.
    pub fn unlocks_firefox(self) -> bool {
        matches!(self, Self::Firefox | Self::Mixed)
    }

    pub fn parse(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|tier| tier.name() == name)
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Firefox => "firefox",
            Self::Safari => "safari",
            Self::Mixed => "mixed",
        }
    }

    /// Matches a Polar benefit ID to its tier. Keys from any other benefit
    /// (another product on the same organization) give `None`.
    pub fn from_benefit(benefit_id: &str, benefit_ids: &[(LicenseTier, String)]) -> Option<Self> {
        benefit_ids
            .iter()
            .find(|(_, id)| id == benefit_id)
            .map(|(tier, _)| *tier)
    }
}

/// The key on this computer, with the tier it unlocks and when it last
/// checked out with Polar.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredKey {
    pub key: String,
    /// Polar's activation for this computer.
    pub activation_id: String,
    pub tier: LicenseTier,
    pub last_validated: DateTime<Utc>,
}

impl StoredKey {
    /// How long a key keeps working without reaching Polar.
    pub fn offline_grace() -> Duration {
        Duration::days(14)
    }

    pub fn is_usable(&self, now: DateTime<Utc>) -> bool {
        now - self.last_validated < Self::offline_grace()
    }

    /// Enough of the key to tell it apart in Settings.
    pub fn masked_key(&self) -> String {
        let chars: Vec<char> = self.key.chars().collect();
        let tail: String = chars[chars.len().saturating_sub(6)..].iter().collect();
        format!("••••{tail}")
    }
}

/// Where the key itself lives.
pub trait SecretStore: Send + Sync {
    fn get(&self) -> Result<Option<String>, String>;
    fn set(&self, key: &str) -> Result<(), String>;
    fn delete(&self) -> Result<(), String>;
}

/// The OS keyring.
pub struct KeyringSecret {
    service: String,
    user: String,
}

impl KeyringSecret {
    pub fn new(service: impl Into<String>) -> Self {
        Self {
            service: service.into(),
            user: "license-key".into(),
        }
    }

    fn entry(&self) -> Result<keyring::Entry, String> {
        keyring::Entry::new(&self.service, &self.user).map_err(|e| e.to_string())
    }
}

impl SecretStore for KeyringSecret {
    fn get(&self) -> Result<Option<String>, String> {
        match self.entry()?.get_password() {
            Ok(key) => Ok(Some(key)),
            Err(keyring::Error::NoEntry) => Ok(None),
            Err(e) => Err(e.to_string()),
        }
    }

    fn set(&self, key: &str) -> Result<(), String> {
        self.entry()?.set_password(key).map_err(|e| e.to_string())
    }

    fn delete(&self) -> Result<(), String> {
        match self.entry()?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(e.to_string()),
        }
    }
}

/// license.json. The key is only written here when the keyring refused it
/// (a Linux desktop with no Secret Service running): the key is a purchase
/// receipt, not a password, and the Mac app keeps it in a plain file for
/// that reason, so a missing keyring mustn't cost a paying user their key.
#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct LicenseFile {
    tier: LicenseTier,
    activation_id: String,
    last_validated: DateTime<Utc>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    key: Option<String>,
}

pub struct LicenseStore {
    file: PathBuf,
    secrets: Box<dyn SecretStore>,
}

impl LicenseStore {
    pub fn new(file: PathBuf, secrets: Box<dyn SecretStore>) -> Self {
        Self { file, secrets }
    }

    /// The saved key, or `None`. Never writes. A file that can't be read is
    /// left on disk untouched rather than treated as no key and replaced.
    pub fn load(&self) -> Option<StoredKey> {
        let data = fs::read(&self.file).ok()?;
        let record: LicenseFile = serde_json::from_slice(&data).ok()?;
        let key = match record.key {
            Some(key) => key,
            None => self.secrets.get().ok().flatten()?,
        };
        Some(StoredKey {
            key,
            activation_id: record.activation_id,
            tier: record.tier,
            last_validated: record.last_validated,
        })
    }

    /// Writes the key, or forgets it with `None`. An existing file that can't
    /// be read is moved aside first, and when that fails nothing is written,
    /// so it's never overwritten.
    pub fn save(&self, key: Option<&StoredKey>) {
        if let Some(dir) = self.file.parent() {
            let _ = fs::create_dir_all(dir);
        }
        if self.file.exists() && !self.is_readable() && !self.move_aside() {
            return;
        }
        let Some(stored) = key else {
            let _ = self.secrets.delete();
            let _ = fs::remove_file(&self.file);
            return;
        };
        let in_keyring = self.secrets.set(&stored.key).is_ok();
        let record = LicenseFile {
            tier: stored.tier,
            activation_id: stored.activation_id.clone(),
            last_validated: stored.last_validated,
            key: (!in_keyring).then(|| stored.key.clone()),
        };
        if let Ok(data) = serde_json::to_vec_pretty(&record) {
            write_atomically(&self.file, &data);
        }
    }

    fn is_readable(&self) -> bool {
        fs::read(&self.file)
            .ok()
            .and_then(|data| serde_json::from_slice::<LicenseFile>(&data).ok())
            .is_some()
    }

    fn move_aside(&self) -> bool {
        let name = self
            .file
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        let aside = self
            .file
            .with_file_name(format!("{name}.unreadable-{}", Utc::now().timestamp()));
        if aside.exists() {
            return false;
        }
        fs::rename(&self.file, aside).is_ok()
    }
}

pub(crate) fn write_atomically(path: &Path, data: &[u8]) {
    let tmp = path.with_extension("tmp");
    if fs::write(&tmp, data).is_ok() && fs::rename(&tmp, path).is_err() {
        let _ = fs::remove_file(&tmp);
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicU64, Ordering};

    /// A fresh directory under the system temp dir.
    pub(crate) fn temp_dir() -> PathBuf {
        static COUNTER: AtomicU64 = AtomicU64::new(0);
        let dir = std::env::temp_dir().join(format!(
            "lavaduct-app-licensing-{}-{}-{}",
            std::process::id(),
            Utc::now().timestamp_nanos_opt().unwrap_or_default(),
            COUNTER.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    /// An in-memory keyring. `refuse` stands in for a desktop without one.
    #[derive(Default)]
    pub(crate) struct MemorySecret {
        pub key: Mutex<Option<String>>,
        pub refuse: bool,
    }

    impl SecretStore for std::sync::Arc<MemorySecret> {
        fn get(&self) -> Result<Option<String>, String> {
            if self.refuse {
                return Err("no keyring".into());
            }
            Ok(self.key.lock().unwrap().clone())
        }
        fn set(&self, key: &str) -> Result<(), String> {
            if self.refuse {
                return Err("no keyring".into());
            }
            *self.key.lock().unwrap() = Some(key.into());
            Ok(())
        }
        fn delete(&self) -> Result<(), String> {
            *self.key.lock().unwrap() = None;
            Ok(())
        }
    }

    fn stamp() -> DateTime<Utc> {
        DateTime::from_timestamp(1_790_000_000, 0).unwrap()
    }

    fn key(name: &str, tier: LicenseTier) -> StoredKey {
        StoredKey {
            key: name.into(),
            activation_id: format!("act-{name}"),
            tier,
            last_validated: stamp(),
        }
    }

    fn store(dir: &Path, secrets: &std::sync::Arc<MemorySecret>) -> LicenseStore {
        LicenseStore::new(dir.join("license.json"), Box::new(secrets.clone()))
    }

    #[test]
    fn keys_round_trip_with_the_key_in_the_keyring() {
        let dir = temp_dir();
        let secrets = std::sync::Arc::new(MemorySecret::default());
        let saved = key("S", LicenseTier::Firefox);
        store(&dir, &secrets).save(Some(&saved));
        assert_eq!(store(&dir, &secrets).load(), Some(saved));
        assert_eq!(secrets.key.lock().unwrap().as_deref(), Some("S"));
        let file = fs::read_to_string(dir.join("license.json")).unwrap();
        assert!(
            !file.contains("\"key\""),
            "the key stays out of the file: {file}"
        );
    }

    #[test]
    fn without_a_keyring_the_key_goes_in_the_file() {
        let dir = temp_dir();
        let secrets = std::sync::Arc::new(MemorySecret {
            refuse: true,
            ..Default::default()
        });
        let saved = key("F", LicenseTier::Mixed);
        store(&dir, &secrets).save(Some(&saved));
        assert_eq!(store(&dir, &secrets).load(), Some(saved));
    }

    #[test]
    fn removed_keys_stay_removed() {
        let dir = temp_dir();
        let secrets = std::sync::Arc::new(MemorySecret::default());
        store(&dir, &secrets).save(Some(&key("S", LicenseTier::Firefox)));
        store(&dir, &secrets).save(None);
        assert_eq!(store(&dir, &secrets).load(), None);
        assert_eq!(*secrets.key.lock().unwrap(), None);
    }

    #[test]
    fn a_file_without_its_keyring_entry_is_no_key() {
        let dir = temp_dir();
        let secrets = std::sync::Arc::new(MemorySecret::default());
        store(&dir, &secrets).save(Some(&key("S", LicenseTier::Firefox)));
        *secrets.key.lock().unwrap() = None;
        assert_eq!(store(&dir, &secrets).load(), None);
    }

    #[test]
    fn unreadable_license_file_is_left_alone() {
        let dir = temp_dir();
        let secrets = std::sync::Arc::new(MemorySecret::default());
        let broken = r#"{"tier":"firefox","activ"#;
        fs::write(dir.join("license.json"), broken).unwrap();
        assert_eq!(store(&dir, &secrets).load(), None);
        assert_eq!(
            fs::read_to_string(dir.join("license.json")).unwrap(),
            broken
        );
    }

    #[test]
    fn saving_over_an_unreadable_file_moves_it_aside_first() {
        let dir = temp_dir();
        let secrets = std::sync::Arc::new(MemorySecret::default());
        let broken = r#"{"tier":"firefox","activ"#;
        fs::write(dir.join("license.json"), broken).unwrap();
        let saved = key("S", LicenseTier::Firefox);
        store(&dir, &secrets).save(Some(&saved));
        assert_eq!(store(&dir, &secrets).load(), Some(saved));
        let aside: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with("license.json.unreadable-"))
            .collect();
        assert_eq!(aside.len(), 1);
        assert_eq!(fs::read_to_string(dir.join(&aside[0])).unwrap(), broken);
    }

    #[test]
    fn unreadable_file_stays_when_it_cant_be_moved_aside() {
        let dir = temp_dir();
        let secrets = std::sync::Arc::new(MemorySecret::default());
        let broken = r#"{"tier":"firefox","activ"#;
        fs::write(dir.join("license.json"), broken).unwrap();
        // Every name the move could pick over the next minute is taken.
        let second = Utc::now().timestamp();
        for t in second..=second + 60 {
            fs::write(dir.join(format!("license.json.unreadable-{t}")), b"").unwrap();
        }
        store(&dir, &secrets).save(Some(&key("S", LicenseTier::Firefox)));
        assert_eq!(
            fs::read_to_string(dir.join("license.json")).unwrap(),
            broken
        );
    }

    #[test]
    fn benefit_id_picks_the_tier() {
        let ids = vec![
            (LicenseTier::Firefox, "b-ff".to_string()),
            (LicenseTier::Safari, "b-sa".to_string()),
            (LicenseTier::Mixed, "b-mx".to_string()),
        ];
        assert_eq!(
            LicenseTier::from_benefit("b-sa", &ids),
            Some(LicenseTier::Safari)
        );
        assert_eq!(
            LicenseTier::from_benefit("b-mx", &ids),
            Some(LicenseTier::Mixed)
        );
        assert_eq!(
            LicenseTier::from_benefit("another-apps-benefit", &ids),
            None
        );
    }

    #[test]
    fn firefox_and_mixed_unlock_firefox() {
        assert!(LicenseTier::Firefox.unlocks_firefox());
        assert!(LicenseTier::Mixed.unlocks_firefox());
        assert!(!LicenseTier::Safari.unlocks_firefox());
    }

    #[test]
    fn offline_grace_ends_at_fourteen_days() {
        let checked = DateTime::from_timestamp(1_793_664_000, 0).unwrap();
        let mut stored = key("K", LicenseTier::Safari);
        stored.last_validated = checked;
        assert!(stored.is_usable(checked + Duration::days(14) - Duration::seconds(60)));
        assert!(!stored.is_usable(checked + Duration::days(14)));
    }

    #[test]
    fn masked_key_shows_the_last_six() {
        assert_eq!(
            key("ABCD-1234-EFGH", LicenseTier::Firefox).masked_key(),
            "••••4-EFGH"
        );
        assert_eq!(key("K", LicenseTier::Firefox).masked_key(), "••••K");
    }

    #[test]
    fn tier_names_are_stable() {
        for tier in LicenseTier::ALL {
            assert_eq!(LicenseTier::parse(tier.name()), Some(tier));
            assert_eq!(serde_json::to_value(tier).unwrap(), tier.name());
        }
        assert_eq!(LicenseTier::parse("pro"), None);
    }
}
