//! Credential resolution, mirroring the macOS precedence:
//! the widget's own store first, then the read-only legacy `auth.json`.

use std::path::PathBuf;

pub const SERVICE: &str = "FrontierWidget";

pub fn home() -> Option<PathBuf> {
    std::env::var_os("USERPROFILE")
        .or_else(|| std::env::var_os("HOME"))
        .map(PathBuf::from)
}

pub fn opencode_auth_path() -> Option<PathBuf> {
    home().map(|h| {
        h.join(".local")
            .join("share")
            .join("opencode")
            .join("auth.json")
    })
}

pub fn codex_auth_path() -> Option<PathBuf> {
    home().map(|h| h.join(".codex").join("auth.json"))
}

fn read_json(path: Option<PathBuf>) -> Option<serde_json::Value> {
    let text = std::fs::read_to_string(path?).ok()?;
    serde_json::from_str(&text).ok()
}

/// The provider's key in OpenCode's shared auth file, if present.
pub fn legacy_key(provider: &str) -> Option<String> {
    let json = read_json(opencode_auth_path())?;
    json.get(provider)?
        .get("key")?
        .as_str()
        .map(str::trim)
        .filter(|key| !key.is_empty())
        .map(str::to_string)
}

/// The key saved through the widget's own store (Credential Manager on Windows,
/// Keychain on macOS), if present.
pub fn stored_key(provider: &str) -> Option<String> {
    let entry = keyring::Entry::new(SERVICE, provider).ok()?;
    entry
        .get_password()
        .ok()
        .map(|key| key.trim().to_string())
        .filter(|key| !key.is_empty())
}

/// A secret from the widget store with no legacy fallback — used for the SMTP
/// password, which has no equivalent in OpenCode's auth file.
pub fn stored_secret(name: &str) -> Option<String> {
    stored_key(name)
}

pub enum KeySource {
    Widget,
    Legacy,
}

/// Resolves one provider key and reports where it came from, so the UI can say
/// `Configured · auth.json` instead of pretending it stored the key itself.
pub fn resolve_key(provider: &str) -> Option<(String, KeySource)> {
    if let Some(key) = stored_key(provider) {
        return Some((key, KeySource::Widget));
    }
    legacy_key(provider).map(|key| (key, KeySource::Legacy))
}

pub struct CodexAuth {
    pub access_token: String,
    pub account_id: Option<String>,
}

pub fn codex_auth() -> Option<CodexAuth> {
    let json = read_json(codex_auth_path())?;
    let tokens = json.get("tokens")?;
    let access_token = tokens.get("access_token")?.as_str()?.to_string();
    let account_id = tokens
        .get("account_id")
        .and_then(|value| value.as_str())
        .map(str::to_string);
    Some(CodexAuth {
        access_token,
        account_id,
    })
}
