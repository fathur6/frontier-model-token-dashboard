//! Daily update check against the same `version.json` the macOS app uses.
//!
//! The manifest is read from `main`, so pushing the file is what notifies users.
//! Nothing installs itself: the UI shows a row that opens the release page.

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::ledger;

const MANIFEST_URL: &str =
    "https://raw.githubusercontent.com/fathur6/frontier-model-token-dashboard/main/version.json";
const INTERVAL_SECONDS: i64 = 24 * 3_600;

/// Bumped alongside the crate version; the manifest compares marketing version
/// first and this build number second.
pub const WINDOWS_BUILD: i64 = 29;

#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct UpdateInfo {
    pub latest: String,
    pub build: i64,
    pub url: String,
    pub notes: String,
}

#[derive(Deserialize, Default)]
struct Manifest {
    #[serde(default)]
    windows: Option<Block>,
}

#[derive(Deserialize)]
struct Block {
    latest: String,
    build: i64,
    url: String,
    #[serde(default)]
    notes: String,
}

#[derive(Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct State {
    last_check: i64,
    skipped: String,
}

fn state_path() -> Option<PathBuf> {
    Some(ledger::data_dir()?.join("update-state.json"))
}

fn read_state(path: &PathBuf) -> State {
    std::fs::read_to_string(path)
        .ok()
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or_default()
}

fn write_state(path: &PathBuf, state: &State) {
    if let Ok(text) = serde_json::to_string(state) {
        let _ = std::fs::write(path, text);
    }
}

fn components(version: &str) -> Option<Vec<i64>> {
    if version.is_empty() || version.len() > 32 {
        return None;
    }
    version
        .split('.')
        .map(|part| {
            if part.is_empty() || part.len() > 9 || !part.chars().all(|c| c.is_ascii_digit()) {
                None
            } else {
                part.parse::<i64>().ok()
            }
        })
        .collect()
}

/// Marketing version first; the same version needs a higher build to count.
pub fn is_newer(latest: &str, build: i64, current: &str, current_build: i64) -> bool {
    let (Some(remote), Some(local)) = (components(latest), components(current)) else {
        return false;
    };
    for index in 0..remote.len().max(local.len()) {
        let a = remote.get(index).copied().unwrap_or(0);
        let b = local.get(index).copied().unwrap_or(0);
        if a != b {
            return a > b;
        }
    }
    build > current_build
}

/// Returns an update when one is due, newer, and not dismissed.
pub async fn check(
    client: &reqwest::Client,
    current_version: &str,
    current_build: i64,
    now: i64,
) -> Option<UpdateInfo> {
    let path = state_path()?;
    let mut state = read_state(&path);

    if state.last_check > 0 && now - state.last_check < INTERVAL_SECONDS {
        return None;
    }

    let response = client.get(MANIFEST_URL).send().await.ok()?;
    if !response.status().is_success() {
        return None;
    }
    let manifest: Manifest = response.json().await.ok()?;

    // A successful read is stamped even when nothing is newer, so a quiet
    // manifest is not re-fetched every refresh.
    state.last_check = now;
    write_state(&path, &state);

    let block = manifest.windows?;
    if !block.url.starts_with("https://github.com/") {
        return None;
    }
    if !is_newer(&block.latest, block.build, current_version, current_build) {
        return None;
    }
    if block.latest == state.skipped {
        return None;
    }

    Some(UpdateInfo {
        latest: block.latest,
        build: block.build,
        url: block.url,
        notes: block.notes.trim().to_string(),
    })
}

/// Remembers a dismissed version. A later version still appears.
pub fn dismiss(version: &str) {
    let Some(path) = state_path() else { return };
    let mut state = read_state(&path);
    state.skipped = version.to_string();
    write_state(&path, &state);
}

/// Opens a release page without pulling in a shell plugin. Only GitHub HTTPS
/// URLs are accepted, so a tampered manifest cannot launch anything else.
pub fn open_release(url: &str) {
    if !url.starts_with("https://github.com/") {
        return;
    }
    #[cfg(target_os = "windows")]
    {
        let _ = std::process::Command::new("cmd")
            .args(["/C", "start", "", url])
            .spawn();
    }
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("open").arg(url).spawn();
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let _ = std::process::Command::new("xdg-open").arg(url).spawn();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn newer_marketing_version_wins() {
        assert!(is_newer("0.3.0", 1, "0.2.0", 9));
        assert!(!is_newer("0.1.9", 99, "0.2.0", 1));
    }

    #[test]
    fn same_version_needs_a_higher_build() {
        assert!(is_newer("0.2.0", 3, "0.2.0", 2));
        assert!(!is_newer("0.2.0", 2, "0.2.0", 2));
        assert!(!is_newer("0.2.0", 1, "0.2.0", 2));
    }

    #[test]
    fn malformed_versions_never_win() {
        assert!(!is_newer("", 1, "0.2.0", 2));
        assert!(!is_newer("v0.3.0", 1, "0.2.0", 2));
        assert!(!is_newer("0.3.0-beta", 1, "0.2.0", 2));
        assert!(!is_newer("0.3.0", 1, "not-a-version", 2));
    }

    #[test]
    fn missing_components_count_as_zero() {
        assert!(is_newer("0.3", 1, "0.2.9", 1));
        assert!(!is_newer("0.2", 1, "0.2.0", 1));
    }
}
