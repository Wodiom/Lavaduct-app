//! Polar license keys: activate, validate and deactivate, stored in the OS keyring.
//!
//! One key per computer. Its tier comes from the benefit Polar sold it under:
//! Firefox and Mixed unlock Firefox, the only browser converted here. Without
//! one, Firefox follows the free plan (see `free_plan`).
//!
//! Every launch checks the key with Polar. A key Polar turns down is dropped.
//! A key that can't be checked keeps working for 14 days from its last good
//! check, so a flaky network never locks a paying user out.

#[path = "licensing/config.rs"]
pub mod config;
#[path = "licensing/polar.rs"]
pub mod polar;
#[path = "licensing/quota.rs"]
pub mod quota;
#[path = "licensing/store.rs"]
pub mod store;

use std::collections::HashSet;
use std::sync::{Arc, Mutex};

use chrono::{DateTime, Utc};
use serde::Serialize;
use tauri::{AppHandle, Manager, Runtime};

pub use polar::{LicenseError, PolarClient, PolarLicensing};
pub use quota::{FREE_QUOTA, FreeQuota};
pub use store::{KeyringSecret, LicenseStore, LicenseTier, StoredKey};

pub type Clock = Arc<dyn Fn() -> DateTime<Utc> + Send + Sync>;

/// What the UI shows about the license. `problem` is what the launch check
/// wants the user to know: a key it dropped, or one it couldn't check for
/// too long.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LicenseStatus {
    pub tier: Option<LicenseTier>,
    pub key_hint: Option<String>,
    pub firefox_unlimited: bool,
    pub problem: Option<String>,
    /// Where activations are freed, for the activation-limit error.
    pub portal_url: String,
    /// Free conversions left before the paywall, and how many there were.
    pub free_left: u32,
    pub free_quota: u32,
    /// The License page's first line.
    pub summary: String,
    /// The note by the convert field, or `None` under a Firefox license.
    pub free_badge: Option<String>,
    /// The paywall's heading.
    pub paywall_title: String,
}

/// Tells a free-plan user how many free conversions remain, so the paywall
/// isn't a surprise.
pub fn free_badge(free_left: u32) -> String {
    match free_left {
        0 => "No free conversions left. Activate a license to keep going.".into(),
        1 => "1 free conversion left".into(),
        n => format!("{n} free conversions left"),
    }
}

/// The paywall's heading: it only says the quota is used when it is.
pub fn paywall_title(free_left: u32, quota: u32) -> String {
    if free_left > 0 {
        "Choose a license".into()
    } else {
        format!("You've used your {quota} free conversions")
    }
}

/// The License page's first line: whether Firefox is unlimited here, or how
/// many free conversions it has left.
pub fn summary(firefox_unlimited: bool, free_left: u32, quota: u32) -> String {
    if firefox_unlimited {
        "Firefox is unlimited on this computer.".into()
    } else {
        format!(
            "{free_left} of {quota} free conversions left. On the free plan, Lavaduct removes what you convert after 7 days."
        )
    }
}

/// The problem shown after an offline Remove: the key is gone from this
/// computer, but its Polar activation is still taken.
pub const ACTIVATION_NOT_FREED: &str = "Lavaduct couldn't reach Polar to free this computer's activation. You can free it from Manage Activations.";

const UNCHECKED_TOO_LONG: &str = "Couldn't check your license key for 14 days. Lavaduct checks again the next time it opens with an internet connection.";

#[derive(Default)]
struct State {
    key: Option<StoredKey>,
    problem: Option<String>,
    /// Whether the launch check has an answer yet. The free plan waits for
    /// it, so a paying user is never swept while it runs.
    has_launch_answer: bool,
    /// Keys on their way in, so pasting one twice can't use up a second
    /// activation.
    being_added: HashSet<String>,
}

/// What Polar said about a key.
enum Answer {
    Good(LicenseTier),
    /// It turned the key down, in its own words when it gave some.
    Refused(Option<String>),
    /// Nothing that settles it, so the key stays as it was.
    Unanswered,
}

pub struct LicenseManager {
    store: LicenseStore,
    polar: Box<dyn PolarLicensing>,
    benefit_ids: Vec<(LicenseTier, String)>,
    now: Clock,
    /// The label this computer's Polar activation goes by.
    label: String,
    quota: FreeQuota,
    state: Mutex<State>,
}

impl LicenseManager {
    pub fn new(
        store: LicenseStore,
        polar: Box<dyn PolarLicensing>,
        benefit_ids: Vec<(LicenseTier, String)>,
        now: Clock,
        label: String,
        quota: FreeQuota,
    ) -> Self {
        let key = store.load();
        Self {
            store,
            polar,
            benefit_ids,
            now,
            label,
            quota,
            state: Mutex::new(State {
                key,
                ..State::default()
            }),
        }
    }

    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn status(&self) -> LicenseStatus {
        let now = (self.now)();
        let state = self.state();
        let firefox_unlimited = Self::unlocks_firefox(state.key.as_ref(), now);
        let free_left = self.quota.remaining();
        LicenseStatus {
            tier: state.key.as_ref().map(|k| k.tier),
            key_hint: state.key.as_ref().map(StoredKey::masked_key),
            firefox_unlimited,
            problem: state.problem.clone(),
            portal_url: config::PORTAL_URL.into(),
            free_left,
            free_quota: FREE_QUOTA,
            summary: summary(firefox_unlimited, free_left, FREE_QUOTA),
            free_badge: (!firefox_unlimited).then(|| free_badge(free_left)),
            paywall_title: paywall_title(free_left, FREE_QUOTA),
        }
    }

    /// The gate a conversion checks: a Firefox license always passes, the
    /// free plan until its conversions are spent.
    pub fn can_convert(&self) -> bool {
        self.firefox_unlimited() || self.quota.remaining() > 0
    }

    /// Spends one free conversion, after one went through. Does nothing
    /// under a Firefox license.
    pub fn spend_free_conversion(&self) {
        if !self.firefox_unlimited() {
            self.quota.spend();
        }
    }

    pub fn free_conversions_used(&self) -> u32 {
        self.quota.used()
    }

    /// Whether the key, while within its grace, unlocks Firefox. Read from
    /// the saved key at launch, so a paying user is right before the check
    /// answers; the check can only take it away.
    pub fn firefox_unlimited(&self) -> bool {
        Self::unlocks_firefox(self.state().key.as_ref(), (self.now)())
    }

    pub fn has_launch_answer(&self) -> bool {
        self.state().has_launch_answer
    }

    fn unlocks_firefox(key: Option<&StoredKey>, now: DateTime<Utc>) -> bool {
        key.is_some_and(|k| k.tier.unlocks_firefox() && k.is_usable(now))
    }

    /// The launch check.
    pub async fn validate_stored_key(&self) {
        let checked = {
            let mut state = self.state();
            state.problem = None;
            state.key.clone()
        };
        let Some(checked) = checked else {
            self.state().has_launch_answer = true;
            return;
        };
        let answer = self.check(&checked).await;

        let date = (self.now)();
        let mut state = self.state();
        // A key added or removed while the check ran is left alone.
        if state.key.as_ref().is_some_and(|k| k.key == checked.key) {
            match answer {
                Answer::Good(tier) => {
                    let key = state.key.as_mut().expect("checked above");
                    key.tier = tier;
                    key.last_validated = date;
                    self.store.save(state.key.as_ref());
                }
                Answer::Refused(reason) => {
                    let message = format!(
                        "Your {} license key no longer works on this computer.",
                        checked.tier.display_name()
                    );
                    state.key = None;
                    state.problem = Some(match reason {
                        Some(reason) => format!("{message} {reason}"),
                        None => message,
                    });
                    self.store.save(None);
                }
                Answer::Unanswered => {
                    if !checked.is_usable(date) {
                        state.problem = Some(UNCHECKED_TOO_LONG.into());
                    }
                }
            }
        }
        state.has_launch_answer = true;
    }

    /// Asks Polar about a key. A benefit that isn't in `benefit_ids` counts
    /// as no answer: drift in the settings mustn't cost a paying user their
    /// key.
    async fn check(&self, key: &StoredKey) -> Answer {
        match self
            .polar
            .validate(&key.key, Some(&key.activation_id))
            .await
        {
            Ok(benefit) => LicenseTier::from_benefit(&benefit, &self.benefit_ids)
                .map_or(Answer::Unanswered, Answer::Good),
            Err(LicenseError::Rejected(message)) => Answer::Refused(Some(message)),
            Err(LicenseError::UnknownKey) => Answer::Refused(None),
            Err(_) => Answer::Unanswered,
        }
    }

    /// Adds a key the user typed or pasted. Polar activates it for this
    /// computer. The key already here, past its grace, is checked again
    /// instead, which needs no activation. A new key replaces the old one,
    /// whose activation is given back.
    pub async fn activate(&self, typed: &str) -> Result<(), LicenseError> {
        let key = typed.trim().to_string();
        if key.is_empty() {
            return Err(LicenseError::UnknownKey);
        }
        let stale = {
            let mut state = self.state();
            let stored = state.key.clone().filter(|k| k.key == key);
            if stored.as_ref().is_some_and(|k| k.is_usable((self.now)())) {
                return Err(LicenseError::AlreadyAdded);
            }
            if !state.being_added.insert(key.clone()) {
                return Err(LicenseError::AlreadyAdded);
            }
            stored
        };
        let result = match stale {
            Some(stale) => self.check_again(&stale).await,
            None => self.activate_new(&key).await,
        };
        self.state().being_added.remove(&key);
        result
    }

    async fn activate_new(&self, key: &str) -> Result<(), LicenseError> {
        let activation = self.polar.activate(key, &self.label).await?;
        let Some(tier) = LicenseTier::from_benefit(&activation.benefit_id, &self.benefit_ids)
        else {
            // A key for another product on the same Polar account.
            let _ = self.polar.deactivate(key, &activation.activation_id).await;
            return Err(LicenseError::NotForThisApp);
        };
        if !tier.unlocks_firefox() {
            let _ = self.polar.deactivate(key, &activation.activation_id).await;
            return Err(LicenseError::NotForFirefox);
        }
        let added = StoredKey {
            key: key.to_string(),
            activation_id: activation.activation_id,
            tier,
            last_validated: (self.now)(),
        };
        let replaced = {
            let mut state = self.state();
            let replaced = state.key.replace(added);
            self.store.save(state.key.as_ref());
            state.problem = None;
            replaced
        };
        if let Some(old) = replaced.filter(|old| old.key != key)
            && let Err(LicenseError::Unreachable) =
                self.polar.deactivate(&old.key, &old.activation_id).await
        {
            self.state().problem = Some(ACTIVATION_NOT_FREED.into());
        }
        Ok(())
    }

    /// Checks the stored key past its grace and keeps what Polar says, like
    /// the launch check does. Errors when the key isn't back.
    async fn check_again(&self, stored: &StoredKey) -> Result<(), LicenseError> {
        let answer = self.check(stored).await;
        let date = (self.now)();
        let mut state = self.state();
        // Removed while the check ran.
        if !state.key.as_ref().is_some_and(|k| k.key == stored.key) {
            return Ok(());
        }
        match answer {
            Answer::Good(tier) => {
                let key = state.key.as_mut().expect("checked above");
                key.tier = tier;
                key.last_validated = date;
                self.store.save(state.key.as_ref());
                state.problem = None;
                Ok(())
            }
            Answer::Refused(reason) => {
                state.key = None;
                state.problem = None;
                self.store.save(None);
                Err(reason.map_or(LicenseError::UnknownKey, LicenseError::Rejected))
            }
            Answer::Unanswered => Err(LicenseError::Unreachable),
        }
    }

    /// Forgets the key on this computer. Its activation is given back first,
    /// so it can go on another computer, and the key goes anyway when Polar
    /// can't be reached; `problem` then says the activation is still taken.
    pub async fn deactivate(&self) {
        let Some(key) = self.state().key.clone() else {
            return;
        };
        let freed = !matches!(
            self.polar.deactivate(&key.key, &key.activation_id).await,
            Err(LicenseError::Unreachable)
        );
        let mut state = self.state();
        if state.key.as_ref().is_some_and(|k| k.key == key.key) {
            state.key = None;
            self.store.save(None);
        }
        state.problem = if freed {
            let now = (self.now)();
            state
                .key
                .as_ref()
                .filter(|k| !k.is_usable(now))
                .map(|_| UNCHECKED_TOO_LONG.into())
        } else {
            Some(ACTIVATION_NOT_FREED.into())
        };
    }
}

/// Where a Buy link was clicked, reported with the purchase.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CheckoutSource {
    Paywall,
    Settings,
}

/// What goes into a checkout's utm_content: free conversions spent, add-ons
/// converted, and days since Lavaduct was installed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CheckoutUsage {
    pub free_used: u32,
    pub installed: u32,
    pub days: i64,
}

/// The tier's Polar checkout. The utm_* items are anonymous usage counts;
/// Polar attaches them to the checkout's metadata, which carries over to the
/// order. Keep this list in sync with the privacy page.
pub fn tracked_checkout_url(
    tier: LicenseTier,
    source: CheckoutSource,
    usage: CheckoutUsage,
    app_version: &str,
) -> String {
    let link = config::checkout_link(tier);
    let Ok(mut url) = reqwest::Url::parse(link) else {
        return link.to_string();
    };
    let medium = match source {
        CheckoutSource::Paywall => "paywall",
        CheckoutSource::Settings => "settings",
    };
    url.query_pairs_mut()
        .append_pair("utm_source", "app")
        .append_pair("utm_medium", medium)
        .append_pair(
            "utm_content",
            &format!(
                "conversions-{}_installed-{}_days-{}",
                usage.free_used,
                usage.installed,
                usage.days.max(0)
            ),
        )
        .append_pair(
            "utm_term",
            &format!("app-{app_version}_{}", std::env::consts::OS),
        );
    url.into()
}

/// The computer's name, the label its Polar activation goes by.
pub fn computer_name() -> String {
    let from_env = std::env::var("COMPUTERNAME").ok();
    let from_file = || {
        ["/proc/sys/kernel/hostname", "/etc/hostname"]
            .iter()
            .find_map(|path| std::fs::read_to_string(path).ok())
    };
    let from_command = || {
        std::process::Command::new("hostname")
            .output()
            .ok()
            .and_then(|out| String::from_utf8(out.stdout).ok())
    };
    from_env
        .or_else(from_file)
        .or_else(from_command)
        .map(|name| name.trim().to_string())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| {
            if cfg!(windows) {
                "Windows PC"
            } else {
                "Linux PC"
            }
            .to_string()
        })
}

pub type SharedLicense = Arc<LicenseManager>;

/// Loads the saved key and manages the license as `SharedLicense`. The
/// launch check is started by `free_plan::start`, which sweeps once it
/// answers.
pub(crate) fn start<R: Runtime>(app: &AppHandle<R>) -> SharedLicense {
    if let Some(license) = app.try_state::<SharedLicense>() {
        return license.inner().clone();
    }
    let dir = app
        .path()
        .app_config_dir()
        .unwrap_or_else(|_| std::env::temp_dir().join("lavaduct-app"));
    let store = LicenseStore::new(
        dir.join("license.json"),
        Box::new(KeyringSecret::new(app.config().identifier.clone())),
    );
    let quota = FreeQuota::new(dir.join("free-conversions.json"));
    let license = Arc::new(LicenseManager::new(
        store,
        Box::new(PolarClient::live()),
        config::benefit_ids(),
        Arc::new(Utc::now),
        computer_name(),
        quota,
    ));
    app.manage(license.clone());
    license
}

/// Whether Firefox converts without the free-plan limits. False until
/// `free_plan::start` has loaded the saved key.
pub fn firefox_unlimited<R: Runtime>(app: &AppHandle<R>) -> bool {
    app.try_state::<SharedLicense>()
        .is_some_and(|license| license.firefox_unlimited())
}

/// The free-plan gate the engine checks before a conversion: a Firefox
/// license always passes, the free plan until its 2 conversions are spent.
/// True until `free_plan::start` has loaded the license, so a conversion
/// is never refused for want of an answer.
pub fn can_convert<R: Runtime>(app: &AppHandle<R>) -> bool {
    app.try_state::<SharedLicense>()
        .is_none_or(|license| license.can_convert())
}

/// Spends one free conversion. The engine calls it after a conversion went
/// through; it does nothing under a Firefox license.
pub fn spend_free_conversion<R: Runtime>(app: &AppHandle<R>) {
    if let Some(license) = app.try_state::<SharedLicense>() {
        license.spend_free_conversion();
    }
}

/// Days since the app's config directory was made, standing in for the
/// install date the way the Mac app uses its support folder's.
fn days_installed<R: Runtime>(app: &AppHandle<R>) -> i64 {
    app.path()
        .app_config_dir()
        .ok()
        .and_then(|dir| std::fs::metadata(dir).ok()?.created().ok())
        .and_then(|created| created.elapsed().ok())
        .map_or(0, |age| (age.as_secs() / 86_400) as i64)
}

fn managed<R: Runtime>(app: &AppHandle<R>) -> Result<SharedLicense, String> {
    app.try_state::<SharedLicense>()
        .map(|license| license.inner().clone())
        .ok_or_else(|| "The license isn't loaded yet.".to_string())
}

#[tauri::command]
pub fn license_status<R: Runtime>(app: AppHandle<R>) -> Result<LicenseStatus, String> {
    Ok(managed(&app)?.status())
}

#[tauri::command]
pub async fn license_activate<R: Runtime>(
    app: AppHandle<R>,
    key: String,
) -> Result<LicenseStatus, String> {
    let license = managed(&app)?;
    let result = license.activate(&key).await;
    crate::free_plan::sync(&app);
    result.map_err(|e| e.to_string())?;
    Ok(license.status())
}

#[tauri::command]
pub async fn license_deactivate<R: Runtime>(app: AppHandle<R>) -> Result<(), String> {
    managed(&app)?.deactivate().await;
    crate::free_plan::sync(&app);
    Ok(())
}

/// `source` is "paywall" or "settings" (the default); `installed` is how
/// many add-ons the window lists.
#[tauri::command]
pub fn checkout_url<R: Runtime>(
    app: AppHandle<R>,
    tier: String,
    source: Option<String>,
    installed: Option<u32>,
) -> Result<String, String> {
    let tier =
        LicenseTier::parse(&tier).ok_or_else(|| format!("Unknown license tier \"{tier}\"."))?;
    let source = match source.as_deref() {
        Some("paywall") => CheckoutSource::Paywall,
        _ => CheckoutSource::Settings,
    };
    let usage = CheckoutUsage {
        free_used: managed(&app).map_or(0, |license| license.free_conversions_used()),
        installed: installed.unwrap_or(0),
        days: days_installed(&app),
    };
    Ok(tracked_checkout_url(
        tier,
        source,
        usage,
        &app.package_info().version.to_string(),
    ))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::polar::{BoxFuture, PolarActivation};
    use super::store::tests::{MemorySecret, temp_dir};
    use super::*;
    use chrono::Duration;
    use std::collections::HashMap;

    pub(crate) fn now() -> DateTime<Utc> {
        DateTime::from_timestamp(1_793_664_000, 0).unwrap() // 2026-11-03
    }

    fn day() -> Duration {
        Duration::days(1)
    }

    fn benefit_ids() -> Vec<(LicenseTier, String)> {
        vec![
            (LicenseTier::Firefox, "benefit-firefox".into()),
            (LicenseTier::Safari, "benefit-safari".into()),
            (LicenseTier::Mixed, "benefit-mixed".into()),
        ]
    }

    fn benefit(tier: LicenseTier) -> String {
        format!("benefit-{}", tier.name())
    }

    pub(crate) fn key(tier: LicenseTier, validated: DateTime<Utc>) -> StoredKey {
        static N: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let n = N.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        StoredKey {
            key: format!("TEST-{n}"),
            activation_id: format!("activation-{n}"),
            tier,
            last_validated: validated,
        }
    }

    /// Polar, answering from the results set on it.
    #[derive(Default)]
    pub(crate) struct FakePolar {
        /// `None` is unreachable.
        activate_result: Mutex<Option<Result<PolarActivation, LicenseError>>>,
        /// Keyed by license key; a key without an entry is unreachable.
        validate_results: Mutex<HashMap<String, Result<String, LicenseError>>>,
        deactivate_result: Mutex<Option<LicenseError>>,
        /// Keys whose validation answers only after a pause.
        slow_keys: Mutex<HashSet<String>>,
        activated_labels: Mutex<Vec<String>>,
        deactivated: Mutex<Vec<String>>,
    }

    impl FakePolar {
        fn activates(&self, result: Result<PolarActivation, LicenseError>) {
            *self.activate_result.lock().unwrap() = Some(result);
        }
        fn validates(&self, key: &str, result: Result<String, LicenseError>) {
            self.validate_results
                .lock()
                .unwrap()
                .insert(key.into(), result);
        }
    }

    impl PolarLicensing for Arc<FakePolar> {
        fn activate<'a>(
            &'a self,
            _key: &'a str,
            label: &'a str,
        ) -> BoxFuture<'a, Result<PolarActivation, LicenseError>> {
            self.activated_labels.lock().unwrap().push(label.into());
            let result = self
                .activate_result
                .lock()
                .unwrap()
                .clone()
                .unwrap_or(Err(LicenseError::Unreachable));
            Box::pin(async move { result })
        }

        fn validate<'a>(
            &'a self,
            key: &'a str,
            _activation_id: Option<&'a str>,
        ) -> BoxFuture<'a, Result<String, LicenseError>> {
            let slow = self.slow_keys.lock().unwrap().contains(key);
            Box::pin(async move {
                if slow {
                    tokio::time::sleep(std::time::Duration::from_millis(200)).await;
                }
                self.validate_results
                    .lock()
                    .unwrap()
                    .get(key)
                    .cloned()
                    .unwrap_or(Err(LicenseError::Unreachable))
            })
        }

        fn deactivate<'a>(
            &'a self,
            _key: &'a str,
            activation_id: &'a str,
        ) -> BoxFuture<'a, Result<(), LicenseError>> {
            self.deactivated.lock().unwrap().push(activation_id.into());
            let result = self.deactivate_result.lock().unwrap().clone();
            Box::pin(async move { result.map_or(Ok(()), Err) })
        }
    }

    pub(crate) struct Fixture {
        pub license: Arc<LicenseManager>,
        pub polar: Arc<FakePolar>,
        pub secrets: Arc<MemorySecret>,
        pub dir: std::path::PathBuf,
    }

    impl Fixture {
        fn store(&self) -> LicenseStore {
            LicenseStore::new(
                self.dir.join("license.json"),
                Box::new(self.secrets.clone()),
            )
        }
    }

    /// A manager over `key`, before its launch check. With the default fake
    /// Polar no check connects.
    pub(crate) fn fixture(key: Option<StoredKey>, polar: Arc<FakePolar>) -> Fixture {
        let dir = temp_dir();
        let secrets = Arc::new(MemorySecret::default());
        let store = LicenseStore::new(dir.join("license.json"), Box::new(secrets.clone()));
        store.save(key.as_ref());
        let t = now();
        let license = Arc::new(LicenseManager::new(
            store,
            Box::new(polar.clone()),
            benefit_ids(),
            Arc::new(move || t),
            "Test PC".into(),
            FreeQuota::new(dir.join("free-conversions.json")),
        ));
        Fixture {
            license,
            polar,
            secrets,
            dir,
        }
    }

    /// A manager over `key`, after its launch check.
    pub(crate) async fn checked(key: Option<StoredKey>, polar: Arc<FakePolar>) -> Fixture {
        let f = fixture(key, polar);
        f.license.validate_stored_key().await;
        f
    }

    fn offline() -> Arc<FakePolar> {
        Arc::new(FakePolar::default())
    }

    #[tokio::test]
    async fn firefox_and_mixed_keys_unlock_firefox_and_safari_doesnt() {
        for (tier, unlimited) in [
            (LicenseTier::Firefox, true),
            (LicenseTier::Mixed, true),
            (LicenseTier::Safari, false),
        ] {
            let f = checked(Some(key(tier, now())), offline()).await;
            assert_eq!(f.license.firefox_unlimited(), unlimited, "{tier:?}");
            assert_eq!(f.license.status().tier, Some(tier));
        }
        let f = checked(None, offline()).await;
        assert!(!f.license.firefox_unlimited());
        assert!(f.license.has_launch_answer());
    }

    #[tokio::test]
    async fn the_saved_key_counts_before_the_launch_check_answers() {
        let f = fixture(Some(key(LicenseTier::Firefox, now())), offline());
        assert!(!f.license.has_launch_answer());
        assert!(f.license.firefox_unlimited());
    }

    #[tokio::test]
    async fn offline_launch_keeps_a_key_for_fourteen_days() {
        let fresh = key(LicenseTier::Firefox, now() - day() * 13);
        let f = checked(Some(fresh.clone()), offline()).await;
        assert!(f.license.firefox_unlimited());
        assert_eq!(f.license.status().problem, None);

        let stale = key(LicenseTier::Firefox, now() - day() * 15);
        let f = checked(Some(stale.clone()), offline()).await;
        assert!(!f.license.firefox_unlimited());
        assert_eq!(
            f.store().load(),
            Some(stale),
            "nothing is deleted while offline"
        );
        assert_eq!(
            f.license.status().problem.as_deref(),
            Some(UNCHECKED_TOO_LONG)
        );
    }

    #[tokio::test]
    async fn rejected_key_is_dropped_with_polars_words() {
        let stored = key(LicenseTier::Mixed, now());
        let polar = offline();
        polar.validates(
            &stored.key,
            Err(LicenseError::Rejected(
                "License key is no longer active.".into(),
            )),
        );
        let f = checked(Some(stored), polar).await;
        let status = f.license.status();
        assert_eq!(status.tier, None);
        assert!(!status.firefox_unlimited);
        assert_eq!(
            status.problem.as_deref(),
            Some(
                "Your Mixed license key no longer works on this computer. License key is no longer active."
            )
        );
        assert_eq!(f.store().load(), None);
        assert_eq!(*f.secrets.key.lock().unwrap(), None);
    }

    #[tokio::test]
    async fn unknown_key_on_launch_is_dropped() {
        let stored = key(LicenseTier::Firefox, now());
        let polar = offline();
        polar.validates(&stored.key, Err(LicenseError::UnknownKey));
        let f = checked(Some(stored), polar).await;
        assert_eq!(
            f.license.status().problem.as_deref(),
            Some("Your Firefox license key no longer works on this computer.")
        );
    }

    #[tokio::test]
    async fn good_check_restarts_the_grace_and_is_saved() {
        let stored = key(LicenseTier::Firefox, now() - day() * 10);
        let polar = offline();
        polar.validates(&stored.key, Ok(benefit(LicenseTier::Mixed)));
        let f = checked(Some(stored.clone()), polar).await;
        let saved = f.store().load().unwrap();
        assert_eq!(saved.last_validated, now());
        assert_eq!(saved.tier, LicenseTier::Mixed);
    }

    #[tokio::test]
    async fn unknown_benefit_on_launch_keeps_the_key_as_it_was() {
        let stored = key(LicenseTier::Firefox, now() - day() * 10);
        let polar = offline();
        polar.validates(&stored.key, Ok("benefit-nobody-configured".into()));
        let f = checked(Some(stored.clone()), polar).await;
        assert_eq!(
            f.store().load(),
            Some(stored),
            "kept, with its last good check unchanged"
        );
        assert!(f.license.firefox_unlimited());
        assert_eq!(f.license.status().problem, None);
    }

    #[tokio::test]
    async fn key_added_during_the_launch_check_is_kept() {
        let slow = key(LicenseTier::Firefox, now());
        let polar = offline();
        polar.slow_keys.lock().unwrap().insert(slow.key.clone());
        polar.validates(&slow.key, Err(LicenseError::Rejected("Revoked.".into())));
        polar.activates(Ok(PolarActivation {
            activation_id: "act-new".into(),
            benefit_id: benefit(LicenseTier::Mixed),
        }));
        let f = fixture(Some(slow), polar);

        let license = f.license.clone();
        let check = tokio::spawn(async move { license.validate_stored_key().await });
        tokio::task::yield_now().await;
        f.license.activate("NEW-KEY").await.unwrap();
        assert!(
            !f.license.has_launch_answer(),
            "the key went in while the launch check was still running"
        );
        check.await.unwrap();

        assert_eq!(f.store().load().map(|k| k.key).as_deref(), Some("NEW-KEY"));
        assert_eq!(f.license.status().tier, Some(LicenseTier::Mixed));
        assert_eq!(f.license.status().problem, None);
    }

    #[tokio::test]
    async fn adding_a_key_activates_this_computer() {
        let polar = offline();
        polar.activates(Ok(PolarActivation {
            activation_id: "act-9".into(),
            benefit_id: benefit(LicenseTier::Firefox),
        }));
        let f = checked(None, polar).await;
        f.license.activate("  NEW-KEY\n").await.unwrap();
        assert_eq!(*f.polar.activated_labels.lock().unwrap(), ["Test PC"]);
        assert_eq!(
            f.store().load(),
            Some(StoredKey {
                key: "NEW-KEY".into(),
                activation_id: "act-9".into(),
                tier: LicenseTier::Firefox,
                last_validated: now(),
            })
        );
        let status = f.license.status();
        assert!(status.firefox_unlimited);
        assert_eq!(status.key_hint.as_deref(), Some("••••EW-KEY"));
    }

    #[tokio::test]
    async fn key_for_another_product_gives_its_activation_back() {
        let polar = offline();
        polar.activates(Ok(PolarActivation {
            activation_id: "act-x".into(),
            benefit_id: "another-apps-benefit".into(),
        }));
        let f = checked(None, polar).await;
        assert_eq!(
            f.license.activate("OTHER-APP-KEY").await,
            Err(LicenseError::NotForThisApp)
        );
        assert_eq!(*f.polar.deactivated.lock().unwrap(), ["act-x"]);
        assert_eq!(f.license.status().tier, None);
    }

    #[tokio::test]
    async fn safari_key_gives_its_activation_back() {
        let polar = offline();
        polar.activates(Ok(PolarActivation {
            activation_id: "act-sa".into(),
            benefit_id: benefit(LicenseTier::Safari),
        }));
        let f = checked(None, polar).await;
        assert_eq!(
            f.license.activate("SAFARI-KEY").await,
            Err(LicenseError::NotForFirefox)
        );
        assert_eq!(*f.polar.deactivated.lock().unwrap(), ["act-sa"]);
        assert_eq!(f.store().load(), None);
    }

    #[tokio::test]
    async fn activation_limit_stops_with_polars_message() {
        let polar = offline();
        polar.activates(Err(LicenseError::ActivationLimitReached(
            "License key activation limit already reached".into(),
        )));
        let f = checked(None, polar).await;
        let error = f.license.activate("FULL-KEY").await.unwrap_err();
        assert_eq!(
            error.to_string(),
            "License key activation limit already reached"
        );
        assert_eq!(f.license.status().tier, None);
    }

    #[tokio::test]
    async fn key_nobody_knows_is_reported_as_not_found() {
        let polar = offline();
        polar.activates(Err(LicenseError::UnknownKey));
        let f = checked(None, polar).await;
        assert_eq!(
            f.license.activate("TYPO").await,
            Err(LicenseError::UnknownKey)
        );
        assert_eq!(
            f.license.activate("   ").await,
            Err(LicenseError::UnknownKey)
        );
    }

    #[tokio::test]
    async fn same_key_twice_uses_no_second_activation() {
        let stored = key(LicenseTier::Firefox, now());
        let f = checked(Some(stored.clone()), offline()).await;
        assert_eq!(
            f.license.activate(&stored.key).await,
            Err(LicenseError::AlreadyAdded)
        );
        assert!(f.polar.activated_labels.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_new_key_replaces_the_old_one_and_frees_its_activation() {
        let old = key(LicenseTier::Firefox, now());
        let polar = offline();
        polar.activates(Ok(PolarActivation {
            activation_id: "act-mx".into(),
            benefit_id: benefit(LicenseTier::Mixed),
        }));
        let f = checked(Some(old.clone()), polar).await;
        f.license.activate("MIXED-KEY").await.unwrap();
        assert_eq!(*f.polar.deactivated.lock().unwrap(), [old.activation_id]);
        assert_eq!(f.store().load().unwrap().key, "MIXED-KEY");
        assert_eq!(f.license.status().problem, None);
    }

    #[tokio::test]
    async fn pasted_key_past_its_grace_is_checked_again() {
        let stale = key(LicenseTier::Firefox, now() - day() * 15);
        let f = checked(Some(stale.clone()), offline()).await;
        assert!(!f.license.firefox_unlimited());
        f.polar
            .validates(&stale.key, Ok(benefit(LicenseTier::Firefox)));
        f.license.activate(&stale.key).await.unwrap();
        assert_eq!(f.store().load().unwrap().last_validated, now());
        assert!(f.license.firefox_unlimited());
        assert_eq!(f.license.status().problem, None);
        assert!(
            f.polar.activated_labels.lock().unwrap().is_empty(),
            "a check, not a second activation"
        );
    }

    #[tokio::test]
    async fn pasted_key_past_its_grace_is_dropped_when_polar_says_no() {
        let stale = key(LicenseTier::Firefox, now() - day() * 15);
        let f = checked(Some(stale.clone()), offline()).await;
        f.polar.validates(
            &stale.key,
            Err(LicenseError::Rejected(
                "License key is no longer active.".into(),
            )),
        );
        assert_eq!(
            f.license.activate(&stale.key).await,
            Err(LicenseError::Rejected(
                "License key is no longer active.".into()
            ))
        );
        assert_eq!(f.store().load(), None);
        assert_eq!(f.license.status().tier, None);
    }

    #[tokio::test]
    async fn pasted_key_past_its_grace_stays_when_still_offline() {
        let stale = key(LicenseTier::Firefox, now() - day() * 15);
        let f = checked(Some(stale.clone()), offline()).await;
        assert_eq!(
            f.license.activate(&stale.key).await,
            Err(LicenseError::Unreachable)
        );
        assert_eq!(f.store().load(), Some(stale));
    }

    #[tokio::test]
    async fn removing_the_key_offline_drops_it_and_says_the_activation_wasnt_freed() {
        let stored = key(LicenseTier::Firefox, now());
        let polar = offline();
        *polar.deactivate_result.lock().unwrap() = Some(LicenseError::Unreachable);
        let f = checked(Some(stored.clone()), polar).await;
        f.license.deactivate().await;
        assert_eq!(*f.polar.deactivated.lock().unwrap(), [stored.activation_id]);
        let status = f.license.status();
        assert_eq!(status.tier, None);
        assert!(!status.firefox_unlimited);
        assert_eq!(status.problem.as_deref(), Some(ACTIVATION_NOT_FREED));
        assert_eq!(f.store().load(), None);
    }

    #[tokio::test]
    async fn removing_the_stale_key_clears_its_problem() {
        let stale = key(LicenseTier::Firefox, now() - day() * 15);
        let f = checked(Some(stale), offline()).await;
        assert!(f.license.status().problem.is_some());
        f.license.deactivate().await;
        assert_eq!(f.license.status().problem, None);
    }

    #[test]
    fn checkout_carries_the_usage_counts() {
        let usage = CheckoutUsage {
            free_used: 2,
            installed: 5,
            days: 9,
        };
        let url = tracked_checkout_url(
            LicenseTier::Firefox,
            CheckoutSource::Paywall,
            usage,
            "1.0.0",
        );
        assert!(url.starts_with(config::checkout_link(LicenseTier::Firefox)));
        assert!(url.contains("utm_source=app"));
        assert!(url.contains("utm_medium=paywall"));
        assert!(url.contains("utm_content=conversions-2_installed-5_days-9"));
        assert!(url.contains(&format!("utm_term=app-1.0.0_{}", std::env::consts::OS)));
        let clock_skew = CheckoutUsage { days: -1, ..usage };
        let url = tracked_checkout_url(
            LicenseTier::Mixed,
            CheckoutSource::Settings,
            clock_skew,
            "1.0.0",
        );
        assert!(url.contains("utm_medium=settings"));
        assert!(url.contains("days-0"));
    }

    #[tokio::test]
    async fn free_quota_is_two_conversions() {
        let f = checked(None, offline()).await;
        assert_eq!(
            (f.license.status().free_left, f.license.status().free_quota),
            (2, 2)
        );
        f.license.spend_free_conversion();
        assert_eq!(f.license.status().free_left, 1);
        assert!(f.license.can_convert());
        f.license.spend_free_conversion();
        assert!(!f.license.can_convert());
        assert_eq!(f.license.status().free_left, 0);
    }

    #[tokio::test]
    async fn a_firefox_key_converts_without_spending() {
        let f = checked(Some(key(LicenseTier::Firefox, now())), offline()).await;
        f.license.spend_free_conversion();
        f.license.spend_free_conversion();
        f.license.spend_free_conversion();
        assert_eq!(
            f.license.free_conversions_used(),
            0,
            "an unlimited browser spends nothing"
        );
        assert!(f.license.can_convert());
    }

    #[tokio::test]
    async fn a_safari_key_leaves_firefox_on_the_free_plan() {
        let f = checked(Some(key(LicenseTier::Safari, now())), offline()).await;
        f.license.spend_free_conversion();
        f.license.spend_free_conversion();
        assert!(!f.license.can_convert());
        assert_eq!(
            crate::free_plan::removal_date(f.license.firefox_unlimited(), now()),
            Some(now() + day() * 7)
        );
    }

    #[tokio::test]
    async fn a_stale_key_past_its_grace_falls_back_to_the_quota() {
        let f = checked(Some(key(LicenseTier::Mixed, now() - day() * 15)), offline()).await;
        f.license.spend_free_conversion();
        f.license.spend_free_conversion();
        assert!(!f.license.can_convert());
    }

    #[test]
    fn summary_says_whether_firefox_is_unlimited() {
        assert_eq!(
            summary(true, 2, 2),
            "Firefox is unlimited on this computer."
        );
        assert_eq!(
            summary(false, 1, 2),
            "1 of 2 free conversions left. On the free plan, Lavaduct removes what you convert after 7 days."
        );
        assert_eq!(
            summary(false, 0, 2),
            "0 of 2 free conversions left. On the free plan, Lavaduct removes what you convert after 7 days."
        );
    }

    #[test]
    fn badge_and_paywall_copy_match_the_mac_app() {
        assert_eq!(free_badge(2), "2 free conversions left");
        assert_eq!(free_badge(1), "1 free conversion left");
        assert_eq!(
            free_badge(0),
            "No free conversions left. Activate a license to keep going."
        );
        assert_eq!(paywall_title(0, 2), "You've used your 2 free conversions");
        assert_eq!(paywall_title(1, 2), "Choose a license");
    }

    #[tokio::test]
    async fn a_firefox_license_hides_the_badge() {
        let f = checked(Some(key(LicenseTier::Mixed, now())), offline()).await;
        assert_eq!(f.license.status().free_badge, None);
        let f = checked(None, offline()).await;
        assert_eq!(
            f.license.status().free_badge.as_deref(),
            Some("2 free conversions left")
        );
    }

    #[test]
    fn computer_name_is_never_empty() {
        assert!(!computer_name().is_empty());
    }
}
