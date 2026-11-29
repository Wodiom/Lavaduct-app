//! Free plan: keeps a converted add-on for 7 days, warns at 3 and 1 days left, then removes it.
//!
//! A Firefox (or Mixed) license keeps it. This owns that clock: the removal,
//! the warnings before it, and a note once it's gone. The add-ons themselves
//! live in the conversion history, reached through `FreeConversions`.

use std::collections::HashSet;
use std::fs;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, Weak};

use chrono::{DateTime, Duration, Utc};
use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter, Manager, Runtime};

use crate::license::{Clock, LicenseManager};

pub use crate::license::polar::BoxFuture;

/// How long a free conversion is kept.
pub fn keep_for() -> Duration {
    Duration::days(7)
}

/// How long a removal that didn't go through waits for its next try. Firefox
/// can hold on to an add-on until it quits, so trying again at once would
/// only fail again.
pub fn retry_after_failure() -> Duration {
    Duration::hours(1)
}

/// Days before the removal that a free user gets warned. Few on purpose: a
/// notification every day trains people to switch them off, and then the one
/// that matters doesn't arrive.
const WARN_DAYS_LEFT: [i64; 2] = [3, 1];

/// An add-on converted on the free plan, with the time it goes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FreeAddon {
    pub id: String,
    pub name: String,
    pub removes_at: DateTime<Utc>,
}

/// The conversion history, as far as the free plan needs it.
pub trait FreeConversions: Send + Sync + 'static {
    /// Every add-on that still has a removal date, due or not.
    fn pending_removals(&self) -> BoxFuture<'_, Vec<FreeAddon>>;
    /// Clears every removal date: a Firefox license keeps them all.
    fn keep_all(&self) -> BoxFuture<'_, ()>;
    /// Uninstalls every add-on due by `now`, without restarting Firefox, and
    /// forgets it. One that doesn't go keeps its record and date, for the
    /// retry. Returns the ones removed.
    fn remove_expired(&self, now: DateTime<Utc>) -> BoxFuture<'_, Vec<FreeAddon>>;
}

/// What the free plan needs to know about the license.
pub trait Entitlement: Send + Sync {
    /// False while the launch check runs, so a paying user is never swept
    /// before it answers.
    fn has_launch_answer(&self) -> bool;
    fn firefox_unlimited(&self) -> bool;
}

impl Entitlement for LicenseManager {
    fn has_launch_answer(&self) -> bool {
        LicenseManager::has_launch_answer(self)
    }
    fn firefox_unlimited(&self) -> bool {
        LicenseManager::firefox_unlimited(self)
    }
}

/// A warning before a removal; also the "free-plan-warning" event's payload.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Warning {
    pub id: String,
    pub name: String,
    pub days_left: i64,
}

impl Warning {
    pub fn title(&self) -> String {
        if self.days_left == 1 {
            format!("{} will be removed tomorrow", self.name)
        } else {
            format!("{} will be removed in {} days", self.name, self.days_left)
        }
    }

    pub const BODY: &'static str = "Upgrade to keep it.";
}

pub trait Notifier: Send + Sync {
    fn warn(&self, warning: &Warning);
    fn removed(&self, addon: &FreeAddon);
    /// Removal dates changed without anything being removed.
    fn changed(&self);
}

/// When a conversion made right now gets removed, or `None` if it's kept.
pub fn removal_date(unlimited: bool, now: DateTime<Utc>) -> Option<DateTime<Utc>> {
    (!unlimited).then(|| now + keep_for())
}

/// When the next sweep is due: the first removal still ahead, or a retry for
/// one whose time came but that didn't go through.
pub fn next_sweep_date(
    removal_dates: &[DateTime<Utc>],
    now: DateTime<Utc>,
) -> Option<DateTime<Utc>> {
    removal_dates
        .iter()
        .map(|&date| {
            if date > now {
                date
            } else {
                now + retry_after_failure()
            }
        })
        .min()
}

fn warning_key(id: &str, days: i64) -> String {
    format!("{id}-{days}")
}

/// Whole days left, rounded up, so a removal 30 hours away is 2 days.
fn days_left(removes_at: DateTime<Utc>, now: DateTime<Utc>) -> i64 {
    let seconds = (removes_at - now).num_seconds().max(1);
    (seconds + 86_399) / 86_400
}

/// The warnings due now, and the warnings sent once these go out. Several
/// due for one add-on (the app was closed for days) make one warning, with
/// the days actually left, so a sync never fires a burst of them at once.
/// Entries for add-ons no longer pending are dropped.
fn due_warnings(
    pending: &[FreeAddon],
    now: DateTime<Utc>,
    warned: &HashSet<String>,
) -> (Vec<Warning>, HashSet<String>) {
    let mut sent = HashSet::new();
    let mut due = Vec::new();
    for addon in pending {
        for days in WARN_DAYS_LEFT {
            let key = warning_key(&addon.id, days);
            if warned.contains(&key) {
                sent.insert(key);
            }
        }
        if addon.removes_at <= now {
            continue;
        }
        let mut fresh = false;
        for days in WARN_DAYS_LEFT {
            if now >= addon.removes_at - Duration::days(days) {
                fresh |= sent.insert(warning_key(&addon.id, days));
            }
        }
        if fresh {
            due.push(Warning {
                id: addon.id.clone(),
                name: addon.name.clone(),
                days_left: days_left(addon.removes_at, now),
            });
        }
    }
    (due, sent)
}

/// The next time a warning not yet sent comes due.
fn next_warning_date(
    pending: &[FreeAddon],
    now: DateTime<Utc>,
    warned: &HashSet<String>,
) -> Option<DateTime<Utc>> {
    pending
        .iter()
        .flat_map(|addon| {
            WARN_DAYS_LEFT.iter().filter_map(move |&days| {
                let at = addon.removes_at - Duration::days(days);
                (at > now && !warned.contains(&warning_key(&addon.id, days))).then_some(at)
            })
        })
        .min()
}

#[derive(Default, Serialize, Deserialize)]
struct SavedState {
    /// `<id>-<days>` for every warning sent.
    warned: HashSet<String>,
}

#[derive(Default)]
struct Sweep {
    running: bool,
    /// Another sync came in while a sweep was running.
    again: bool,
}

pub struct FreePlan {
    conversions: Arc<dyn FreeConversions>,
    license: Arc<dyn Entitlement>,
    now: Clock,
    notifier: Arc<dyn Notifier>,
    state_file: PathBuf,
    sweep: Mutex<Sweep>,
    timer: Mutex<Option<tauri::async_runtime::JoinHandle<()>>>,
    next_wake: Mutex<Option<DateTime<Utc>>>,
}

impl FreePlan {
    pub fn new(
        conversions: Arc<dyn FreeConversions>,
        license: Arc<dyn Entitlement>,
        now: Clock,
        notifier: Arc<dyn Notifier>,
        state_file: PathBuf,
    ) -> Self {
        Self {
            conversions,
            license,
            now,
            notifier,
            state_file,
            sweep: Mutex::default(),
            timer: Mutex::default(),
            next_wake: Mutex::default(),
        }
    }

    fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
        mutex.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Brings removals, warnings and the timer in line with the license.
    /// Returns the add-ons it removed. Does nothing until the license check
    /// has an answer. A call while a sweep runs makes that sweep go once more
    /// instead of starting a second one.
    pub async fn run_sync(self: &Arc<Self>) -> Vec<FreeAddon> {
        if !self.license.has_launch_answer() {
            return Vec::new();
        }
        {
            let mut sweep = Self::lock(&self.sweep);
            if sweep.running {
                sweep.again = true;
                return Vec::new();
            }
            sweep.running = true;
        }
        let mut removed = Vec::new();
        let mut kept = false;
        let swept_at = loop {
            Self::lock(&self.sweep).again = false;
            let swept_at = (self.now)();
            if self.license.firefox_unlimited()
                && !self.conversions.pending_removals().await.is_empty()
            {
                self.conversions.keep_all().await;
                kept = true;
            }
            removed.extend(self.conversions.remove_expired(swept_at).await);
            let mut sweep = Self::lock(&self.sweep);
            if !sweep.again {
                sweep.running = false;
                break swept_at;
            }
        };
        for addon in &removed {
            self.notifier.removed(addon);
        }
        if kept && removed.is_empty() {
            self.notifier.changed();
        }

        let pending = self.conversions.pending_removals().await;
        let now = (self.now)();
        let saved = self.load_state();
        let (warnings, warned) = due_warnings(&pending, now, &saved.warned);
        for warning in &warnings {
            self.notifier.warn(warning);
        }
        if warned != saved.warned {
            self.save_state(&SavedState {
                warned: warned.clone(),
            });
        }

        let dates: Vec<_> = pending.iter().map(|a| a.removes_at).collect();
        // Only a removal due by the time the sweep went by can have failed;
        // one that came due as the sweep waited on Firefox is simply next.
        let next = [
            next_sweep_date(&dates, swept_at),
            next_warning_date(&pending, now, &warned),
        ]
        .into_iter()
        .flatten()
        .min();
        self.arm(next, now);
        removed
    }

    /// Wakes for the next sweep due. Re-armed on every sync.
    fn arm(self: &Arc<Self>, next: Option<DateTime<Utc>>, now: DateTime<Utc>) {
        *Self::lock(&self.next_wake) = next;
        let mut timer = Self::lock(&self.timer);
        if let Some(previous) = timer.take() {
            previous.abort();
        }
        let Some(next) = next else { return };
        let delay = (next - now + Duration::seconds(1))
            .to_std()
            .unwrap_or_default()
            .max(std::time::Duration::from_secs(1));
        let plan: Weak<Self> = Arc::downgrade(self);
        *timer = Some(tauri::async_runtime::spawn(async move {
            tokio::time::sleep(delay).await;
            if let Some(plan) = plan.upgrade() {
                // Detached, so this sync re-arming the timer can't abort itself.
                tauri::async_runtime::spawn(async move {
                    plan.run_sync().await;
                });
            }
        }));
    }

    fn load_state(&self) -> SavedState {
        fs::read(&self.state_file)
            .ok()
            .and_then(|data| serde_json::from_slice(&data).ok())
            .unwrap_or_default()
    }

    fn save_state(&self, state: &SavedState) {
        if let Some(dir) = self.state_file.parent() {
            let _ = fs::create_dir_all(dir);
        }
        if let Ok(data) = serde_json::to_vec(state) {
            crate::license::store::write_atomically(&self.state_file, &data);
        }
    }

    #[cfg(test)]
    fn next_wake(&self) -> Option<DateTime<Utc>> {
        *Self::lock(&self.next_wake)
    }
}

/// OS notifications through tauri-plugin-notification, plus the events the
/// window listens for.
struct TauriNotifier<R: Runtime>(AppHandle<R>);

impl<R: Runtime> TauriNotifier<R> {
    fn notify(&self, title: &str, body: &str) {
        use tauri_plugin_notification::NotificationExt;
        if self
            .0
            .try_state::<tauri_plugin_notification::Notification<R>>()
            .is_none()
        {
            return;
        }
        let _ = self
            .0
            .notification()
            .builder()
            .title(title)
            .body(body)
            .show();
    }
}

impl<R: Runtime> Notifier for TauriNotifier<R> {
    fn warn(&self, warning: &Warning) {
        let _ = self.0.emit("free-plan-warning", warning);
        self.notify(&warning.title(), Warning::BODY);
    }

    fn removed(&self, addon: &FreeAddon) {
        self.notify(
            &format!("Removed {}", addon.name),
            "Upgrade to keep the ones you convert.",
        );
    }

    fn changed(&self) {
        let _ = self.0.emit("installed-changed", ());
    }
}

/// The time removals go by. A debug build adds the
/// LAVADUCT_APP_FREE_PLAN_CLOCK_OFFSET environment variable, in seconds, so a
/// removal can be tried without waiting a week.
fn clock() -> Clock {
    if cfg!(debug_assertions)
        && let Some(offset) = std::env::var("LAVADUCT_APP_FREE_PLAN_CLOCK_OFFSET")
            .ok()
            .and_then(|s| s.trim().parse::<i64>().ok())
    {
        return Arc::new(move || Utc::now() + Duration::seconds(offset));
    }
    Arc::new(Utc::now)
}

pub type SharedFreePlan = Arc<FreePlan>;

/// Loads the license, manages it (`license::SharedLicense`) and the free plan
/// (`SharedFreePlan`), then runs the launch check and the first sweep in the
/// background. Call once from setup.
pub fn start<R: Runtime>(app: &AppHandle<R>, conversions: Arc<dyn FreeConversions>) {
    if app.try_state::<SharedFreePlan>().is_some() {
        return;
    }
    let license = crate::license::start(app);
    let dir = app
        .path()
        .app_config_dir()
        .unwrap_or_else(|_| std::env::temp_dir().join("lavaduct-app"));
    let plan = Arc::new(FreePlan::new(
        conversions,
        license.clone(),
        clock(),
        Arc::new(TauriNotifier(app.clone())),
        dir.join("free-plan.json"),
    ));
    app.manage(plan.clone());
    tauri::async_runtime::spawn(async move {
        license.validate_stored_key().await;
        plan.run_sync().await;
    });
}

/// Brings the free plan in line with the history and license, in the
/// background. Safe to call as often as anything changes; does nothing
/// before `start`.
pub fn sync<R: Runtime>(app: &AppHandle<R>) {
    if let Some(plan) = app.try_state::<SharedFreePlan>() {
        let plan = plan.inner().clone();
        tauri::async_runtime::spawn(async move {
            plan.run_sync().await;
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::license::store::tests::temp_dir;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

    fn now() -> DateTime<Utc> {
        crate::license::tests::now()
    }

    #[derive(Default)]
    struct FakeConversions {
        addons: Mutex<Vec<FreeAddon>>,
        /// Ids Firefox won't release.
        stuck: Mutex<HashSet<String>>,
        removals: AtomicUsize,
        /// The first removal pass waits this long, so a sync can land mid-sweep.
        first_pass_delay_ms: u64,
    }

    impl FreeConversions for FakeConversions {
        fn pending_removals(&self) -> BoxFuture<'_, Vec<FreeAddon>> {
            let addons = self.addons.lock().unwrap().clone();
            Box::pin(async move { addons })
        }

        fn keep_all(&self) -> BoxFuture<'_, ()> {
            self.addons.lock().unwrap().clear();
            Box::pin(async {})
        }

        fn remove_expired(&self, now: DateTime<Utc>) -> BoxFuture<'_, Vec<FreeAddon>> {
            Box::pin(async move {
                if self.removals.fetch_add(1, Ordering::SeqCst) == 0 && self.first_pass_delay_ms > 0
                {
                    tokio::time::sleep(std::time::Duration::from_millis(self.first_pass_delay_ms))
                        .await;
                }
                let stuck = self.stuck.lock().unwrap().clone();
                let mut addons = self.addons.lock().unwrap();
                let (gone, left): (Vec<_>, Vec<_>) = addons
                    .drain(..)
                    .partition(|a| a.removes_at <= now && !stuck.contains(&a.id));
                *addons = left;
                gone
            })
        }
    }

    struct FakeLicense {
        answered: AtomicBool,
        unlimited: AtomicBool,
    }

    impl Entitlement for FakeLicense {
        fn has_launch_answer(&self) -> bool {
            self.answered.load(Ordering::SeqCst)
        }
        fn firefox_unlimited(&self) -> bool {
            self.unlimited.load(Ordering::SeqCst)
        }
    }

    #[derive(Default)]
    struct RecordingNotifier {
        warnings: Mutex<Vec<Warning>>,
        removed: Mutex<Vec<String>>,
        changed: AtomicUsize,
    }

    impl Notifier for RecordingNotifier {
        fn warn(&self, warning: &Warning) {
            self.warnings.lock().unwrap().push(warning.clone());
        }
        fn removed(&self, addon: &FreeAddon) {
            self.removed.lock().unwrap().push(addon.name.clone());
        }
        fn changed(&self) {
            self.changed.fetch_add(1, Ordering::SeqCst);
        }
    }

    struct Harness {
        plan: Arc<FreePlan>,
        conversions: Arc<FakeConversions>,
        license: Arc<FakeLicense>,
        notifier: Arc<RecordingNotifier>,
        clock: Arc<Mutex<DateTime<Utc>>>,
    }

    impl Harness {
        fn new(conversions: FakeConversions) -> Self {
            Self::with_state_file(conversions, temp_dir().join("free-plan.json"))
        }

        fn with_state_file(conversions: FakeConversions, state_file: PathBuf) -> Self {
            let conversions = Arc::new(conversions);
            let license = Arc::new(FakeLicense {
                answered: AtomicBool::new(true),
                unlimited: AtomicBool::new(false),
            });
            let notifier = Arc::new(RecordingNotifier::default());
            let clock = Arc::new(Mutex::new(now()));
            let reading = clock.clone();
            let plan = Arc::new(FreePlan::new(
                conversions.clone(),
                license.clone(),
                Arc::new(move || *reading.lock().unwrap()),
                notifier.clone(),
                state_file,
            ));
            Self {
                plan,
                conversions,
                license,
                notifier,
                clock,
            }
        }

        fn set_time(&self, time: DateTime<Utc>) {
            *self.clock.lock().unwrap() = time;
        }

        fn warnings(&self) -> Vec<Warning> {
            std::mem::take(&mut *self.notifier.warnings.lock().unwrap())
        }
    }

    fn addon(id: &str, name: &str, removes_at: DateTime<Utc>) -> FreeAddon {
        FreeAddon {
            id: id.into(),
            name: name.into(),
            removes_at,
        }
    }

    fn with_addons(addons: Vec<FreeAddon>) -> FakeConversions {
        FakeConversions {
            addons: Mutex::new(addons),
            ..Default::default()
        }
    }

    #[test]
    fn a_licensed_conversion_is_kept_and_a_free_one_goes_in_a_week() {
        assert_eq!(removal_date(true, now()), None);
        assert_eq!(removal_date(false, now()), Some(now() + Duration::days(7)));
    }

    #[test]
    fn next_sweep_date_cases() {
        let at = |s: i64| now() + Duration::seconds(s);
        assert_eq!(next_sweep_date(&[at(-60)], now()), Some(at(3600)));
        assert_eq!(next_sweep_date(&[at(7200), at(60)], now()), Some(at(60)));
        assert_eq!(next_sweep_date(&[at(-1), at(120)], now()), Some(at(120)));
        assert_eq!(next_sweep_date(&[], now()), None);
    }

    #[tokio::test]
    async fn an_expired_free_addon_is_removed() {
        let h = Harness::new(with_addons(vec![addon(
            "darkreader@viaduct",
            "Dark Reader",
            now() - Duration::seconds(60),
        )]));
        let removed = h.plan.run_sync().await;
        assert_eq!(
            removed.iter().map(|a| a.name.as_str()).collect::<Vec<_>>(),
            ["Dark Reader"]
        );
        assert_eq!(*h.notifier.removed.lock().unwrap(), ["Dark Reader"]);
        assert!(h.conversions.addons.lock().unwrap().is_empty());
        assert_eq!(h.plan.next_wake(), None);
    }

    #[tokio::test]
    async fn an_addon_firefox_wont_release_is_kept_and_retried_in_an_hour() {
        let conversions = with_addons(vec![addon(
            "darkreader@viaduct",
            "Dark Reader",
            now() - Duration::seconds(60),
        )]);
        conversions
            .stuck
            .lock()
            .unwrap()
            .insert("darkreader@viaduct".into());
        let h = Harness::new(conversions);
        assert!(h.plan.run_sync().await.is_empty());
        assert_eq!(h.conversions.addons.lock().unwrap().len(), 1);
        assert!(h.notifier.removed.lock().unwrap().is_empty());
        assert_eq!(h.plan.next_wake(), Some(now() + Duration::hours(1)));
    }

    #[tokio::test]
    async fn a_firefox_license_keeps_every_addon() {
        let h = Harness::new(with_addons(vec![addon(
            "darkreader@viaduct",
            "Dark Reader",
            now() - Duration::seconds(60),
        )]));
        h.license.unlimited.store(true, Ordering::SeqCst);
        assert!(h.plan.run_sync().await.is_empty());
        assert!(h.notifier.removed.lock().unwrap().is_empty());
        assert_eq!(h.notifier.changed.load(Ordering::SeqCst), 1);
        assert_eq!(h.conversions.removals.load(Ordering::SeqCst), 1);
        assert_eq!(h.plan.next_wake(), None);
    }

    #[tokio::test]
    async fn nothing_is_swept_before_the_license_check_answers() {
        let h = Harness::new(with_addons(vec![addon(
            "a",
            "Dark Reader",
            now() - Duration::seconds(60),
        )]));
        h.license.answered.store(false, Ordering::SeqCst);
        assert!(h.plan.run_sync().await.is_empty());
        assert_eq!(h.conversions.removals.load(Ordering::SeqCst), 0);
        assert_eq!(h.conversions.addons.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn a_sync_during_a_sweep_makes_it_go_again() {
        let conversions = FakeConversions {
            first_pass_delay_ms: 150,
            ..with_addons(vec![])
        };
        let h = Harness::new(conversions);
        let plan = h.plan.clone();
        let first = tokio::spawn(async move { plan.run_sync().await });
        tokio::time::sleep(std::time::Duration::from_millis(30)).await;
        h.conversions.addons.lock().unwrap().push(addon(
            "late",
            "Late",
            now() - Duration::seconds(1),
        ));
        assert!(
            h.plan.run_sync().await.is_empty(),
            "the second call doesn't sweep itself"
        );
        let removed = first.await.unwrap();
        assert_eq!(
            removed.iter().map(|a| a.id.as_str()).collect::<Vec<_>>(),
            ["late"]
        );
        assert_eq!(h.conversions.removals.load(Ordering::SeqCst), 2);
    }

    #[tokio::test]
    async fn warnings_come_at_three_days_and_one_day_left_once_each() {
        let removes_at = now() + Duration::days(7);
        let h = Harness::new(with_addons(vec![addon("a", "Dark Reader", removes_at)]));

        h.plan.run_sync().await;
        assert!(h.warnings().is_empty());
        assert_eq!(h.plan.next_wake(), Some(removes_at - Duration::days(3)));

        h.set_time(removes_at - Duration::days(3));
        h.plan.run_sync().await;
        let warnings = h.warnings();
        assert_eq!(
            warnings,
            [Warning {
                id: "a".into(),
                name: "Dark Reader".into(),
                days_left: 3
            }]
        );
        assert_eq!(warnings[0].title(), "Dark Reader will be removed in 3 days");
        assert_eq!(h.plan.next_wake(), Some(removes_at - Duration::days(1)));

        h.set_time(removes_at - Duration::days(2));
        h.plan.run_sync().await;
        assert!(h.warnings().is_empty(), "sent once");

        h.set_time(removes_at - Duration::days(1) + Duration::minutes(5));
        h.plan.run_sync().await;
        let warnings = h.warnings();
        assert_eq!(warnings.len(), 1);
        assert_eq!(warnings[0].title(), "Dark Reader will be removed tomorrow");
        assert_eq!(h.plan.next_wake(), Some(removes_at));
    }

    #[tokio::test]
    async fn warnings_sent_stay_sent_across_launches() {
        let removes_at = now() + Duration::days(2);
        let file = temp_dir().join("free-plan.json");
        let first = Harness::with_state_file(
            with_addons(vec![addon("a", "Dark Reader", removes_at)]),
            file.clone(),
        );
        first.plan.run_sync().await;
        assert_eq!(first.warnings().len(), 1);
        let again = Harness::with_state_file(
            with_addons(vec![addon("a", "Dark Reader", removes_at)]),
            file,
        );
        again.plan.run_sync().await;
        assert!(again.warnings().is_empty());
    }

    #[tokio::test]
    async fn a_late_launch_sends_one_warning_with_the_days_actually_left() {
        let removes_at = now() + Duration::hours(20);
        let h = Harness::new(with_addons(vec![
            addon("a", "Dark Reader", removes_at),
            addon("b", "uBlock", now() + Duration::hours(50)),
        ]));
        h.plan.run_sync().await;
        let warnings = h.warnings();
        assert_eq!(
            warnings
                .iter()
                .map(|w| (w.id.as_str(), w.days_left))
                .collect::<Vec<_>>(),
            [("a", 1), ("b", 3)]
        );
    }

    #[test]
    fn no_warning_for_a_removal_already_due() {
        let pending = [addon("a", "Dark Reader", now() - Duration::minutes(1))];
        let (due, _) = due_warnings(&pending, now(), &HashSet::new());
        assert!(due.is_empty());
    }

    #[test]
    fn warnings_for_addons_gone_are_forgotten() {
        let warned: HashSet<String> = ["gone-3".to_string(), "a-3".to_string()].into();
        let pending = [addon("a", "Dark Reader", now() + Duration::days(2))];
        let (_, sent) = due_warnings(&pending, now(), &warned);
        assert_eq!(sent, ["a-3".to_string()].into());
    }

    #[test]
    fn days_left_round_up() {
        assert_eq!(days_left(now() + Duration::hours(30), now()), 2);
        assert_eq!(days_left(now() + Duration::days(3), now()), 3);
        assert_eq!(days_left(now() + Duration::minutes(1), now()), 1);
    }
}
