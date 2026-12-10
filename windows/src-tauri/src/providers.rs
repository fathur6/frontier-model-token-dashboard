//! Provider reads. Every failure becomes a warning rather than an error, so one
//! unreachable provider never blanks the other cards.
//!
//! No credential, token or account identifier is ever logged.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::Deserialize;

use crate::auth::{self, KeySource};
use crate::ledger;
use crate::model::{OpenAICard, QuotaWindow, Snapshot};

const DEEPSEEK_BALANCE: &str = "https://api.deepseek.com/user/balance";
const MINIMAX_CREDIT: &str = "https://platform.minimax.io/account/query_balance";
const MINIMAX_USAGE: &str = "https://api.minimax.io/v1/api/openplatform/coding_plan/remains";
const OPENAI_USAGE: &str = "https://chatgpt.com/backend-api/wham/usage";

impl KeySource {
    fn label(&self) -> &'static str {
        match self {
            KeySource::Widget => "widget store",
            KeySource::Legacy => "auth.json",
        }
    }
}

fn now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

pub async fn build() -> Snapshot {
    let mut snapshot = Snapshot {
        mock: false,
        refreshed_at: now(),
        ..Default::default()
    };

    let client = match reqwest::Client::builder()
        .timeout(Duration::from_secs(12))
        .build()
    {
        Ok(client) => client,
        Err(error) => {
            snapshot.warnings.push(format!("http client: {error}"));
            return snapshot;
        }
    };

    // DeepSeek
    match auth::resolve_key("deepseek") {
        Some((key, source)) => match deepseek_balance(&client, &key).await {
            Ok(balance) => snapshot.deepseek.balance = Some(balance),
            Err(error) => snapshot
                .warnings
                .push(format!("deepseek ({}) {error}", source.label())),
        },
        None => snapshot
            .warnings
            .push("deepseek: no key in the widget store or auth.json".into()),
    }

    // MiniMax credit and plan prompts are separate products.
    match auth::resolve_key("minimax") {
        Some((key, source)) => {
            match minimax_credit(&client, &key).await {
                Ok(credit) => snapshot.minimax.credit = Some(credit),
                Err(error) => snapshot
                    .warnings
                    .push(format!("minimax credit ({}) {error}", source.label())),
            }
            // A balance-only account has no coding plan; that is not a fault.
            if let Ok((remaining, total)) = minimax_usage(&client, &key).await {
                snapshot.minimax.prompts_remaining = Some(remaining);
                snapshot.minimax.prompts_total = Some(total);
            }
        }
        None => snapshot
            .warnings
            .push("minimax: no key in the widget store or auth.json".into()),
    }

    // ChatGPT Plus quota through the Codex OAuth session.
    match auth::codex_auth() {
        Some(credentials) => match openai_quota(&client, &credentials).await {
            Ok(card) => snapshot.openai = card,
            Err(error) => snapshot.warnings.push(format!("openai {error}")),
        },
        None => snapshot
            .warnings
            .push("openai: no ~/.codex/auth.json session; run `codex login`".into()),
    }

    record_history(&mut snapshot);
    snapshot
}

/// Persists this reading and returns the retained window for the charts.
fn record_history(snapshot: &mut Snapshot) {
    let Some(path) = ledger::default_path() else {
        snapshot
            .warnings
            .push("ledger: no local data directory".into());
        return;
    };
    let store = match ledger::Ledger::open(&path) {
        Ok(store) => store,
        Err(error) => {
            snapshot.warnings.push(format!("ledger open {error}"));
            return;
        }
    };

    let hour = snapshot.refreshed_at - snapshot.refreshed_at.rem_euclid(3_600);
    if let Err(error) = store.record(
        hour,
        snapshot.deepseek.balance,
        snapshot.openai.weekly.remaining_percent,
        snapshot.openai.five_hour.remaining_percent,
    ) {
        snapshot.warnings.push(format!("ledger write {error}"));
    }
    if let Err(error) = store.prune(12, snapshot.refreshed_at) {
        snapshot.warnings.push(format!("ledger prune {error}"));
    }

    match store.recent(snapshot.refreshed_at - 168 * 3_600) {
        Ok(points) => snapshot.history = points,
        Err(error) => snapshot.warnings.push(format!("ledger read {error}")),
    }
}

async fn deepseek_balance(client: &reqwest::Client, key: &str) -> Result<f64, String> {
    let response = client
        .get(DEEPSEEK_BALANCE)
        .bearer_auth(key)
        .send()
        .await
        .map_err(|error| error.to_string())?;
    if !response.status().is_success() {
        return Err(format!("HTTP {}", response.status().as_u16()));
    }
    let payload: serde_json::Value = response.json().await.map_err(|error| error.to_string())?;
    payload
        .get("balance_infos")
        .and_then(|infos| infos.get(0))
        .and_then(|first| first.get("total_balance"))
        .and_then(|value| value.as_str())
        .and_then(|text| text.parse::<f64>().ok())
        .filter(|value| value.is_finite() && *value >= 0.0)
        .ok_or_else(|| "unexpected payload".to_string())
}

async fn minimax_credit(client: &reqwest::Client, key: &str) -> Result<f64, String> {
    let response = client
        .get(MINIMAX_CREDIT)
        .bearer_auth(key)
        .send()
        .await
        .map_err(|error| error.to_string())?;
    if !response.status().is_success() {
        return Err(format!("HTTP {}", response.status().as_u16()));
    }
    let payload: serde_json::Value = response.json().await.map_err(|error| error.to_string())?;
    payload
        .get("available_amount")
        .and_then(|value| value.as_str())
        .and_then(|text| text.parse::<f64>().ok())
        .filter(|value| value.is_finite() && *value >= 0.0)
        .ok_or_else(|| "unexpected payload".to_string())
}

#[derive(Deserialize)]
struct MiniMaxPlan {
    #[serde(rename = "modelRemains", default)]
    model_remains: Vec<MiniMaxModel>,
}

#[derive(Deserialize)]
struct MiniMaxModel {
    #[serde(rename = "currentIntervalTotalCount", default)]
    total: i64,
    #[serde(rename = "currentIntervalRemainingCount", default)]
    remaining: i64,
}

async fn minimax_usage(client: &reqwest::Client, key: &str) -> Result<(i64, i64), String> {
    let response = client
        .get(MINIMAX_USAGE)
        .bearer_auth(key)
        .send()
        .await
        .map_err(|error| error.to_string())?;
    if !response.status().is_success() {
        return Err(format!("HTTP {}", response.status().as_u16()));
    }
    let payload: MiniMaxPlan = response.json().await.map_err(|error| error.to_string())?;
    let total: i64 = payload.model_remains.iter().map(|model| model.total).sum();
    let remaining: i64 = payload
        .model_remains
        .iter()
        .map(|model| model.remaining)
        .sum();
    if total <= 0 {
        return Err("no coding plan".into());
    }
    Ok((remaining.max(0), total))
}

#[derive(Deserialize)]
struct Wham {
    #[serde(default)]
    rate_limit: Option<RateLimit>,
    #[serde(default)]
    plan_type: Option<String>,
    #[serde(default)]
    credits: Option<WhamCredits>,
}

#[derive(Deserialize, Default)]
struct RateLimit {
    #[serde(default)]
    primary_window: Option<WhamWindow>,
    #[serde(default)]
    secondary_window: Option<WhamWindow>,
}

#[derive(Deserialize)]
struct WhamWindow {
    #[serde(default)]
    used_percent: Option<f64>,
    #[serde(default)]
    reset_at: Option<f64>,
    #[serde(default)]
    limit_window_seconds: Option<f64>,
}

#[derive(Deserialize)]
struct WhamCredits {
    #[serde(default)]
    balance: Option<String>,
}

/// Writes the first usable reading into `target`; later duplicates are ignored.
fn fill(target: &mut QuotaWindow, candidate: &Option<WhamWindow>) {
    if target.remaining_percent.is_some() {
        return;
    }
    if let Some(parsed) = window(candidate) {
        *target = parsed;
    }
}

fn window(from: &Option<WhamWindow>) -> Option<QuotaWindow> {
    let window = from.as_ref()?;
    let used = window
        .used_percent
        .filter(|v| v.is_finite() && (0.0..=100.0).contains(v))?;
    let reset = window
        .reset_at
        .filter(|v| v.is_finite() && *v > 0.0)
        .map(|v| v as i64);
    Some(QuotaWindow {
        remaining_percent: Some(100.0 - used),
        reset_at: reset,
    })
}

async fn openai_quota(
    client: &reqwest::Client,
    credentials: &auth::CodexAuth,
) -> Result<OpenAICard, String> {
    let mut request = client
        .get(OPENAI_USAGE)
        .bearer_auth(&credentials.access_token)
        .header("Accept", "application/json");
    if let Some(account) = credentials.account_id.as_deref() {
        if !account.is_empty() {
            request = request.header("ChatGPT-Account-ID", account);
        }
    }

    let response = request.send().await.map_err(|error| error.to_string())?;
    if !response.status().is_success() {
        return Err(format!("HTTP {}", response.status().as_u16()));
    }
    let payload: Wham = response.json().await.map_err(|error| error.to_string())?;
    let rate_limit = payload.rate_limit.unwrap_or_default();

    // Classify by duration, never by position: the API has returned the weekly
    // window in `primary_window` before.
    let mut five_hour = QuotaWindow::default();
    let mut weekly = QuotaWindow::default();
    for candidate in [&rate_limit.primary_window, &rate_limit.secondary_window] {
        let Some(window) = candidate else { continue };
        match window.limit_window_seconds {
            Some(seconds) if (seconds - 18_000.0).abs() < 1.0 => fill(&mut five_hour, candidate),
            Some(seconds) if (seconds - 604_800.0).abs() < 1.0 => fill(&mut weekly, candidate),
            _ => {}
        }
    }

    if five_hour.remaining_percent.is_none() && weekly.remaining_percent.is_none() {
        return Err("no quota window in the response".into());
    }

    let credit_balance = payload
        .credits
        .as_ref()
        .and_then(|credits| credits.balance.as_deref())
        .and_then(|text| text.parse::<f64>().ok())
        .filter(|value| value.is_finite() && *value >= 0.0);

    Ok(OpenAICard {
        five_hour,
        weekly,
        estimated_cost: None,
        plan: payload.plan_type,
        credit_balance,
    })
}
