//! Local token telemetry, ported from the macOS `LocalUsageReader`.
//!
//! Reads OpenCode's database, Codex session logs and Hermes' database, then
//! de-duplicates across them. Never reads auth files, never logs payloads, and
//! never infers a provider from a model name.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

use rusqlite::Connection;
use serde_json::Value;

use crate::auth;

/// 30 days, matching the macOS reader's 719-hour window.
pub const WINDOW_HOURS: i64 = 719;

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Provider {
    OpenAi,
    DeepSeek,
}

impl Provider {
    pub fn key(&self) -> &'static str {
        match self {
            Provider::OpenAi => "openAI",
            Provider::DeepSeek => "deepseek",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum Source {
    OpenCode,
    Codex,
    Hermes,
}

impl Source {
    pub fn key(&self) -> &'static str {
        match self {
            Source::OpenCode => "openCode",
            Source::Codex => "codex",
            Source::Hermes => "hermes",
        }
    }

    fn priority(&self) -> u8 {
        match self {
            Source::OpenCode => 0,
            Source::Codex => 1,
            Source::Hermes => 2,
        }
    }
}

#[derive(Clone, Debug)]
pub struct Observation {
    pub source: Source,
    pub id: String,
    pub provider: Provider,
    pub session: String,
    pub request: String,
    pub hour: i64,
    pub tokens: i64,
}

/// Only declared hosts count; a proxy or custom base URL must not be billed to
/// a provider we did not verify.
fn provider(name: Option<&str>, base_url: Option<&str>) -> Option<Provider> {
    let provider = match name?.to_lowercase().as_str() {
        "openai" | "openai-codex" => Provider::OpenAi,
        "deepseek" => Provider::DeepSeek,
        _ => return None,
    };
    if let Some(url) = base_url.filter(|value| !value.is_empty()) {
        let host = host_of(url)?;
        let allowed: &[&str] = match provider {
            Provider::OpenAi => &["api.openai.com", "chatgpt.com"],
            Provider::DeepSeek => &["api.deepseek.com"],
        };
        if !allowed.contains(&host.as_str()) {
            return None;
        }
    }
    Some(provider)
}

fn host_of(url: &str) -> Option<String> {
    let after_scheme = url.split("://").nth(1).unwrap_or(url);
    let host = after_scheme.split('/').next()?;
    let host = host.split(':').next()?;
    Some(host.to_lowercase())
}

fn home_path(relative: &str) -> Option<PathBuf> {
    home().map(|base| base.join(relative))
}

fn home() -> Option<PathBuf> {
    auth::home()
}

/// Reads every source and returns de-duplicated observations, newest last.
pub fn read_all(now: i64) -> Vec<Observation> {
    let cutoff = now - WINDOW_HOURS * 3_600;
    let mut observations = Vec::new();
    observations.extend(read_opencode(cutoff, now));
    observations.extend(read_codex(cutoff, now));
    observations.extend(read_hermes(cutoff, now));
    deduplicate(observations)
}

/// Exact session mirrors and explicit request IDs only. The same account is not
/// an identity, so a shared account never suppresses another client's rows.
fn deduplicate(observations: Vec<Observation>) -> Vec<Observation> {
    let mut sorted = observations;
    sorted.sort_by(|a, b| {
        a.source
            .priority()
            .cmp(&b.source.priority())
            .then_with(|| a.id.cmp(&b.id))
    });

    let direct_sessions: HashSet<(Provider, String)> = sorted
        .iter()
        .filter(|row| row.source != Source::Hermes && !row.session.is_empty())
        .map(|row| (row.provider, row.session.clone()))
        .collect();

    let mut seen_ids: HashSet<(Source, String)> = HashSet::new();
    let mut seen_requests: HashSet<(Provider, String)> = HashSet::new();
    let mut kept = Vec::new();

    for row in sorted {
        if row.source == Source::Hermes
            && !row.session.is_empty()
            && direct_sessions.contains(&(row.provider, row.session.clone()))
        {
            continue;
        }
        if !seen_ids.insert((row.source, row.id.clone())) {
            continue;
        }
        if !row.request.is_empty() && !seen_requests.insert((row.provider, row.request.clone())) {
            continue;
        }
        kept.push(row);
    }
    kept
}

fn open_readonly(path: &Path) -> Option<Connection> {
    if !path.exists() {
        return None;
    }
    Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY).ok()
}

fn table_exists(connection: &Connection, table: &str) -> bool {
    connection
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1",
            [table],
            |_| Ok(()),
        )
        .is_ok()
}

fn read_opencode(cutoff: i64, now: i64) -> Vec<Observation> {
    let Some(path) = home_path(".local/share/opencode/opencode.db") else {
        return Vec::new();
    };
    let Some(connection) = open_readonly(&path) else {
        return Vec::new();
    };

    let mut by_id: HashMap<String, Observation> = HashMap::new();
    let (from_ms, to_ms) = (cutoff * 1_000, now * 1_000);

    let legacy = "SELECT id, session_id, time_created,
            json_extract(data, '$.providerID'), json_extract(data, '$.modelID'),
            COALESCE(json_extract(data, '$.tokens.input'), 0),
            COALESCE(json_extract(data, '$.tokens.cache.read'), 0),
            COALESCE(json_extract(data, '$.tokens.cache.write'), 0),
            COALESCE(json_extract(data, '$.tokens.output'), 0),
            ''
        FROM message
        WHERE json_extract(data, '$.role') = 'assistant'
          AND time_created >= ?1 AND time_created <= ?2";

    let modern = "SELECT id, session_id, time_created,
            json_extract(data, '$.model.providerID'), json_extract(data, '$.model.id'),
            COALESCE(json_extract(data, '$.tokens.input'), 0),
            COALESCE(json_extract(data, '$.tokens.cache.read'), 0),
            COALESCE(json_extract(data, '$.tokens.cache.write'), 0),
            COALESCE(json_extract(data, '$.tokens.output'), 0),
            COALESCE(json_extract(data, '$.requestID'), json_extract(data, '$.request_id'), '')
        FROM session_message
        WHERE type = 'assistant'
          AND time_created >= ?1 AND time_created <= ?2";

    for (table, sql) in [("message", legacy), ("session_message", modern)] {
        if !table_exists(&connection, table) {
            continue;
        }
        let Ok(mut statement) = connection.prepare(sql) else {
            continue;
        };
        let rows = statement.query_map([from_ms, to_ms], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, Option<String>>(1)?.unwrap_or_default(),
                row.get::<_, i64>(2)?,
                row.get::<_, Option<String>>(3)?,
                row.get::<_, Option<String>>(4)?,
                row.get::<_, i64>(5)?,
                row.get::<_, i64>(6)?,
                row.get::<_, i64>(7)?,
                row.get::<_, i64>(8)?,
                row.get::<_, Option<String>>(9)?.unwrap_or_default(),
            ))
        });
        let Ok(rows) = rows else { continue };
        for row in rows.flatten() {
            let (
                id,
                session,
                created_ms,
                provider_name,
                _model,
                input,
                cache_read,
                cache_write,
                _output,
                request,
            ) = row;
            // A V2 record replaces the migrated V1 record with the same id.
            by_id.remove(&id);
            let Some(provider) = provider(provider_name.as_deref(), None) else {
                continue;
            };
            let tokens = match provider {
                Provider::OpenAi => input,
                Provider::DeepSeek => input + cache_read + cache_write,
            };
            if tokens <= 0 {
                continue;
            }
            by_id.insert(
                id.clone(),
                Observation {
                    source: Source::OpenCode,
                    id,
                    provider,
                    session,
                    request,
                    hour: created_ms.div_euclid(1_000),
                    tokens,
                },
            );
        }
    }

    by_id
        .into_values()
        .map(|mut row| {
            row.hour -= row.hour.rem_euclid(3_600);
            row
        })
        .collect()
}

fn read_hermes(cutoff: i64, now: i64) -> Vec<Observation> {
    let Some(path) = home_path(".hermes/state.db") else {
        return Vec::new();
    };
    let Some(connection) = open_readonly(&path) else {
        return Vec::new();
    };
    if !table_exists(&connection, "session_model_usage") {
        return Vec::new();
    }

    let sql = "SELECT session_id, billing_provider, model, last_seen,
            COALESCE(input_tokens, 0), COALESCE(cache_read_tokens, 0),
            COALESCE(cache_write_tokens, 0), COALESCE(output_tokens, 0),
            COALESCE(billing_base_url, ''), COALESCE(billing_mode, ''), COALESCE(task, '')
        FROM session_model_usage WHERE last_seen >= ?1 AND last_seen <= ?2";
    let Ok(mut statement) = connection.prepare(sql) else {
        return Vec::new();
    };
    let rows = statement.query_map([cutoff, now], |row| {
        Ok((
            row.get::<_, Option<String>>(0)?.unwrap_or_default(),
            row.get::<_, Option<String>>(1)?,
            row.get::<_, Option<String>>(2)?.unwrap_or_default(),
            row.get::<_, f64>(3)?,
            row.get::<_, i64>(4)?,
            row.get::<_, i64>(5)?,
            row.get::<_, i64>(6)?,
            row.get::<_, i64>(7)?,
            row.get::<_, Option<String>>(8)?.unwrap_or_default(),
            row.get::<_, Option<String>>(9)?.unwrap_or_default(),
            row.get::<_, Option<String>>(10)?.unwrap_or_default(),
        ))
    });
    let Ok(rows) = rows else {
        return Vec::new();
    };

    rows.flatten()
        .filter_map(
            |(
                session,
                provider_name,
                model,
                last_seen,
                input,
                cache_read,
                cache_write,
                _output,
                base_url,
                mode,
                task,
            )| {
                if !last_seen.is_finite() || last_seen > now as f64 {
                    return None;
                }
                let provider = provider(provider_name.as_deref(), Some(&base_url))?;
                let tokens = match provider {
                    Provider::OpenAi => input,
                    Provider::DeepSeek => input + cache_read + cache_write,
                };
                if tokens <= 0 {
                    return None;
                }
                // A cumulative Hermes row keeps one identity per session/model/mode/task.
                let id = format!("{session}|{model}|{mode}|{task}|{base_url}");
                Some(Observation {
                    source: Source::Hermes,
                    id,
                    provider,
                    session,
                    request: String::new(),
                    hour: (last_seen as i64) - (last_seen as i64).rem_euclid(3_600),
                    tokens,
                })
            },
        )
        .collect()
}

// MARK: - Codex session logs

#[derive(Default)]
struct CodexEvent {
    session: String,
    timestamp: i64,
    provider: Option<Provider>,
    request: String,
    total: Option<[i64; 4]>,
    last: Option<[i64; 4]>,
}

impl CodexEvent {
    fn signature(&self) -> String {
        if self.total.is_none() && !self.request.is_empty() {
            return format!("{}|req|{}", self.session, self.request);
        }
        let numbers: Vec<String> = self
            .total
            .or(self.last)
            .unwrap_or_default()
            .iter()
            .map(i64::to_string)
            .collect();
        format!(
            "{}|{}|{}|{}",
            self.session,
            if self.total.is_some() {
                "total"
            } else {
                "last"
            },
            self.timestamp,
            numbers.join(",")
        )
    }
}

fn read_codex(cutoff: i64, now: i64) -> Vec<Observation> {
    let Some(base) = home() else {
        return Vec::new();
    };
    let roots = [
        base.join(".codex/sessions"),
        base.join(".codex/archived_sessions"),
    ];

    let mut events: Vec<CodexEvent> = Vec::new();
    let mut visited: HashSet<PathBuf> = HashSet::new();

    for root in roots {
        if !root.is_dir() {
            continue;
        }
        collect_session_files(&root, &mut visited, &mut events, now);
    }

    events.sort_by(|a, b| {
        a.timestamp
            .cmp(&b.timestamp)
            .then_with(|| b.provider.is_some().cmp(&a.provider.is_some()))
            .then_with(|| a.signature().cmp(&b.signature()))
    });

    let mut high_water: HashMap<String, [i64; 4]> = HashMap::new();
    let mut seen = HashSet::new();
    let mut observations = Vec::new();

    for event in events {
        if !seen.insert(event.signature()) {
            continue;
        }
        let Some(provider) = event.provider else {
            continue;
        };

        let values: [i64; 4] = if let Some(total) = event.total {
            match high_water.get(&event.session) {
                Some(previous) => {
                    let delta = [
                        (total[0] - previous[0]).max(0),
                        (total[1] - previous[1]).max(0),
                        (total[2] - previous[2]).max(0),
                        (total[3] - previous[3]).max(0),
                    ];
                    high_water.insert(
                        event.session.clone(),
                        [
                            total[0].max(previous[0]),
                            total[1].max(previous[1]),
                            total[2].max(previous[2]),
                            total[3].max(previous[3]),
                        ],
                    );
                    delta
                }
                None => {
                    high_water.insert(event.session.clone(), total);
                    event.last.unwrap_or(total)
                }
            }
        } else {
            match event.last {
                Some(last) => last,
                None => continue,
            }
        };

        if event.timestamp < cutoff || !values.iter().any(|value| *value > 0) {
            continue;
        }
        // OpenAI bills input, cached and output separately; DeepSeek's cache
        // tokens are part of its input volume.
        let tokens = match provider {
            Provider::OpenAi => values[0],
            Provider::DeepSeek => values[0] + values[1] + values[2],
        };
        if tokens <= 0 {
            continue;
        }
        observations.push(Observation {
            source: Source::Codex,
            id: event.signature(),
            provider,
            session: event.session,
            request: event.request,
            hour: event.timestamp - event.timestamp.rem_euclid(3_600),
            tokens,
        });
    }

    observations
}

fn collect_session_files(
    root: &Path,
    visited: &mut HashSet<PathBuf>,
    events: &mut Vec<CodexEvent>,
    now: i64,
) {
    let Ok(entries) = std::fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            let canonical = path.canonicalize().unwrap_or_else(|_| path.clone());
            if visited.insert(canonical) {
                collect_session_files(&path, visited, events, now);
            }
        } else if path.extension().map(|ext| ext == "jsonl").unwrap_or(false) {
            let canonical = path.canonicalize().unwrap_or_else(|_| path.clone());
            if visited.insert(canonical) {
                parse_session_file(&path, events, now);
            }
        }
    }
}

fn parse_session_file(path: &Path, events: &mut Vec<CodexEvent>, now: i64) {
    let Ok(text) = std::fs::read_to_string(path) else {
        return;
    };
    let mut session = path
        .file_stem()
        .and_then(|stem| stem.to_str())
        .unwrap_or_default()
        .to_string();
    let mut declared_provider: Option<String> = None;
    let mut declared_base: Option<String> = None;
    let mut provider = None;

    for line in text.lines().filter(|line| !line.trim().is_empty()) {
        let Ok(object) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        let Some(payload) = object.get("payload") else {
            continue;
        };
        match object.get("type").and_then(Value::as_str) {
            Some("session_meta") => {
                if let Some(id) = payload.get("id").and_then(Value::as_str) {
                    session = id.to_string();
                }
                declared_provider = payload
                    .get("model_provider")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                declared_base = payload
                    .get("base_url")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                provider = provider_of(declared_provider.as_deref(), declared_base.as_deref());
            }
            Some("turn_context") => {
                if let Some(base) = payload.get("base_url").and_then(Value::as_str) {
                    declared_base = Some(base.to_string());
                }
                if let Some(name) = payload.get("model_provider").and_then(Value::as_str) {
                    declared_provider = Some(name.to_string());
                }
                provider = provider_of(declared_provider.as_deref(), declared_base.as_deref());
            }
            Some("event_msg") => {
                if payload.get("type").and_then(Value::as_str) != Some("token_count") {
                    continue;
                }
                let Some(info) = payload.get("info") else {
                    continue;
                };
                let Some(timestamp) = timestamp_of(&object) else {
                    continue;
                };
                if timestamp > now {
                    continue;
                }
                let total = tokens_of(info.get("total_token_usage"));
                let last = tokens_of(info.get("last_token_usage"));
                if total.is_none() && last.is_none() {
                    continue;
                }
                events.push(CodexEvent {
                    session: object
                        .get("session_id")
                        .and_then(Value::as_str)
                        .unwrap_or(&session)
                        .to_string(),
                    timestamp,
                    provider,
                    request: payload
                        .get("request_id")
                        .or_else(|| object.get("request_id"))
                        .and_then(Value::as_str)
                        .unwrap_or_default()
                        .to_string(),
                    total,
                    last,
                });
            }
            _ => {}
        }
    }
}

fn provider_of(name: Option<&str>, base: Option<&str>) -> Option<Provider> {
    provider(name, base)
}

fn timestamp_of(object: &Value) -> Option<i64> {
    let raw = object.get("timestamp")?.as_str()?;
    // Accept both `2026-12-10T03:00:00Z` and the fractional form.
    if let Ok(moment) =
        time::OffsetDateTime::parse(raw, &time::format_description::well_known::Rfc3339)
    {
        return Some(moment.unix_timestamp());
    }
    let trimmed = raw.split('.').next()?;
    let with_zone = format!("{trimmed}Z");
    time::OffsetDateTime::parse(&with_zone, &time::format_description::well_known::Rfc3339)
        .ok()
        .map(|moment| moment.unix_timestamp())
}

fn tokens_of(value: Option<&Value>) -> Option<[i64; 4]> {
    let object = value?.as_object()?;
    let read = |key: &str| {
        object
            .get(key)
            .and_then(Value::as_i64)
            .filter(|value| *value >= 0)
            .unwrap_or(0)
    };
    Some([
        read("input_tokens"),
        read("cached_input_tokens"),
        read("cache_write_input_tokens"),
        read("output_tokens"),
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn observation(source: Source, id: &str, session: &str, provider: Provider) -> Observation {
        Observation {
            source,
            id: id.to_string(),
            provider,
            session: session.to_string(),
            request: String::new(),
            hour: 1_800_000_000,
            tokens: 100,
        }
    }

    #[test]
    fn direct_source_wins_over_the_mirrored_session() {
        let kept = deduplicate(vec![
            observation(Source::Hermes, "hermes-1", "shared", Provider::OpenAi),
            observation(Source::Codex, "codex-1", "shared", Provider::OpenAi),
        ]);
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].source, Source::Codex);
    }

    #[test]
    fn independent_hermes_sessions_are_kept() {
        let kept = deduplicate(vec![
            observation(Source::Hermes, "hermes-1", "hermes-only", Provider::OpenAi),
            observation(Source::Codex, "codex-1", "codex-only", Provider::OpenAi),
        ]);
        assert_eq!(kept.len(), 2);
    }

    #[test]
    fn duplicate_ids_and_requests_collapse() {
        let mut second = observation(Source::Codex, "codex-2", "s2", Provider::OpenAi);
        second.request = "req-1".into();
        let mut third = observation(Source::Codex, "codex-3", "s3", Provider::OpenAi);
        third.request = "req-1".into();
        let kept = deduplicate(vec![
            observation(Source::Codex, "codex-1", "s1", Provider::OpenAi),
            observation(Source::Codex, "codex-1", "s1", Provider::OpenAi),
            second,
            third,
        ]);
        assert_eq!(kept.len(), 2);
    }

    #[test]
    fn unknown_and_custom_endpoints_are_rejected() {
        assert!(provider(Some("custom"), None).is_none());
        assert!(provider(Some("openai"), Some("https://proxy.example/v1")).is_none());
        assert_eq!(
            provider(Some("openai"), Some("https://api.openai.com/v1")),
            Some(Provider::OpenAi)
        );
    }

    /// Manual probe against this machine's real databases and session logs.
    /// Run with `cargo test probe_local_sources -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn probe_local_sources() {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let rows = read_all(now);
        for source in [Source::OpenCode, Source::Codex, Source::Hermes] {
            let subset: Vec<&Observation> =
                rows.iter().filter(|row| row.source == source).collect();
            let tokens: i64 = subset.iter().map(|row| row.tokens).sum();
            println!(
                "{:?}: {} rows, {} tokens, {} openAI",
                source,
                subset.len(),
                tokens,
                subset
                    .iter()
                    .filter(|row| row.provider == Provider::OpenAi)
                    .count()
            );
        }
    }
}
