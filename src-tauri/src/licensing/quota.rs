//! The free conversions spent on this computer, kept in free-conversions.json.
//!
//! Soft on purpose, like the Mac app's UserDefaults count: deleting the file
//! only buys two more free conversions before the paywall returns.

use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;

use serde::{Deserialize, Serialize};

/// Free conversions per computer.
pub const FREE_QUOTA: u32 = 2;

#[derive(Default, Serialize, Deserialize)]
struct Saved {
    used: u32,
}

pub struct FreeQuota {
    file: PathBuf,
    used: Mutex<u32>,
}

impl FreeQuota {
    pub fn new(file: PathBuf) -> Self {
        let used = fs::read(&file)
            .ok()
            .and_then(|data| serde_json::from_slice::<Saved>(&data).ok())
            .unwrap_or_default()
            .used;
        Self {
            file,
            used: Mutex::new(used),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, u32> {
        self.used.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Conversions spent on the free plan. Only ever goes up.
    pub fn used(&self) -> u32 {
        *self.lock()
    }

    /// Free conversions left before the paywall (0 once spent).
    pub fn remaining(&self) -> u32 {
        FREE_QUOTA.saturating_sub(self.used())
    }

    pub fn spend(&self) {
        let mut used = self.lock();
        *used = used.saturating_add(1);
        if let Some(dir) = self.file.parent() {
            let _ = fs::create_dir_all(dir);
        }
        if let Ok(data) = serde_json::to_vec(&Saved { used: *used }) {
            super::store::write_atomically(&self.file, &data);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::license::store::tests::temp_dir;

    #[test]
    fn spent_conversions_survive_a_relaunch() {
        let file = temp_dir().join("free-conversions.json");
        let quota = FreeQuota::new(file.clone());
        assert_eq!((quota.used(), quota.remaining()), (0, 2));
        quota.spend();
        assert_eq!(FreeQuota::new(file.clone()).remaining(), 1);
        quota.spend();
        quota.spend();
        let again = FreeQuota::new(file);
        assert_eq!((again.used(), again.remaining()), (3, 0));
    }

    #[test]
    fn an_unreadable_count_starts_over() {
        let file = temp_dir().join("free-conversions.json");
        fs::write(&file, "{").unwrap();
        assert_eq!(FreeQuota::new(file).remaining(), 2);
    }
}
