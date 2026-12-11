use serde::Serialize;

use crate::ledger::Point;
use crate::report::ReportInfo;
use crate::update::UpdateInfo;

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct ProviderCard {
    pub balance: Option<f64>,
    pub credit: Option<f64>,
    pub prompts_remaining: Option<i64>,
    pub prompts_total: Option<i64>,
}

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct QuotaWindow {
    pub remaining_percent: Option<f64>,
    /// Unix seconds. The UI formats it in the user's own locale.
    pub reset_at: Option<i64>,
}

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct OpenAICard {
    pub five_hour: QuotaWindow,
    pub weekly: QuotaWindow,
    pub estimated_cost: Option<f64>,
    pub plan: Option<String>,
    pub credit_balance: Option<f64>,
}

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct Metric {
    pub value: f64,
    pub provenance: &'static str,
}

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct Tokenomics {
    pub weekly_credit_equivalent: Metric,
    pub weekly_token_capacity: Metric,
    pub credit_to_quota_parity: Metric,
    pub quota_window_ratio: Metric,
    pub weekly_usd: f64,
    pub parity_usd: f64,
    pub five_hour_usd: f64,
    pub usd_per_million_tokens: f64,
    pub purchased_credits: f64,
}

#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct Usage {
    pub total_tokens: f64,
    pub active_hours: i64,
    pub window_hours: i64,
    pub average_per_active_hour: f64,
}

#[derive(Serialize, Clone)]
pub struct Share {
    pub id: String,
    pub tokens: f64,
    pub percent: f64,
}

/// One reading of every provider. `warnings` explains any provider that could
/// not be refreshed, so a stale card is never silent.
#[derive(Serialize, Clone, Default)]
#[serde(rename_all = "camelCase")]
pub struct Snapshot {
    pub mock: bool,
    pub refreshed_at: i64,
    pub deepseek: ProviderCard,
    pub minimax: ProviderCard,
    pub openai: OpenAICard,
    /// Phase 4 — computed from local telemetry.
    pub tokenomics: Option<Tokenomics>,
    /// Phase 3 — read from the ledger.
    pub usage: Option<Usage>,
    pub shares: Vec<Share>,
    /// The retained hours the charts draw, oldest first.
    pub history: Vec<Point>,
    /// A newer release, once a day at most.
    pub update: Option<UpdateInfo>,
    /// The last completed month's archive, once written.
    pub report: Option<ReportInfo>,
    pub warnings: Vec<String>,
}
