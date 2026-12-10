//! Credit economics for the ChatGPT Plus weekly quota.
//!
//! Formulas are the same as the macOS app; only the language differs.
//! `500 credits = USD 20`, so one credit is $0.04.

use crate::model::{Metric, Tokenomics};

pub const CREDITS_PER_MILLION_INPUT: f64 = 50.0;
pub const CREDITS_PER_MILLION_CACHED: f64 = 2.5;
pub const CREDITS_PER_MILLION_OUTPUT: f64 = 250.0;

pub const CREDITS_PER_PACK: f64 = 500.0;
pub const USD_PER_PACK: f64 = 20.0;

pub const BASELINE_WEEKLY_CREDITS: f64 = 923.0;
pub const BASELINE_QUOTA_WINDOW_RATIO: f64 = 6.403;
pub const DEFAULT_PURCHASED_CREDITS: f64 = 125.0;

/// Blended credits per million processed tokens at a 15 : 80 : 5 mix.
pub const BLENDED_CREDITS_PER_MILLION: f64 = 0.15 * CREDITS_PER_MILLION_INPUT
    + 0.80 * CREDITS_PER_MILLION_CACHED
    + 0.05 * CREDITS_PER_MILLION_OUTPUT;

pub fn usd_per_credit() -> f64 {
    USD_PER_PACK / CREDITS_PER_PACK
}

pub struct Inputs {
    /// Weekly quota consumed, 0..=100.
    pub weekly_used_percent: Option<f64>,
    /// OpenAI input tokens observed inside the weekly window.
    pub observed_tokens: Option<f64>,
    pub purchased_credits: f64,
    /// (five-hour used delta, weekly used delta) per reset-free interval.
    pub deltas: Vec<(f64, f64)>,
    pub minimum_samples: usize,
    pub minimum_used_percent: f64,
}

impl Default for Inputs {
    fn default() -> Self {
        Inputs {
            weekly_used_percent: None,
            observed_tokens: None,
            purchased_credits: DEFAULT_PURCHASED_CREDITS,
            deltas: Vec::new(),
            minimum_samples: 3,
            minimum_used_percent: 1.0,
        }
    }
}

fn sanitized_percent(value: Option<f64>) -> Option<f64> {
    value.filter(|v| v.is_finite() && (0.0..=100.0).contains(v))
}

pub fn estimate(inputs: Inputs) -> Tokenomics {
    let used = sanitized_percent(inputs.weekly_used_percent);
    let blend = BLENDED_CREDITS_PER_MILLION;

    // Weekly credit equivalent.
    let mut wce = BASELINE_WEEKLY_CREDITS;
    let mut wce_modelled = false;
    if let (Some(used), Some(tokens)) = (
        used.filter(|v| *v >= inputs.minimum_used_percent.max(0.0)),
        inputs.observed_tokens.filter(|v| v.is_finite() && *v > 0.0),
    ) {
        let candidate = (tokens / 1_000_000.0 * blend) / (used / 100.0);
        if candidate.is_finite() && candidate > 0.0 && candidate <= 100_000.0 {
            wce = candidate;
            wce_modelled = true;
        }
    }

    // Quota window ratio, pooled over reset-free intervals.
    let usable: Vec<(f64, f64)> = inputs
        .deltas
        .iter()
        .copied()
        .filter(|(five, week)| {
            five.is_finite() && week.is_finite() && *five > 0.0 && *week > 0.0 && *week <= 25.0
        })
        .collect();
    let mut qwr = BASELINE_QUOTA_WINDOW_RATIO;
    let mut qwr_measured = false;
    if usable.len() >= inputs.minimum_samples.max(1) {
        let five_sum: f64 = usable.iter().map(|(five, _)| five).sum();
        let week_sum: f64 = usable.iter().map(|(_, week)| week).sum();
        let candidate = five_sum / week_sum;
        if candidate.is_finite() && (1.0..=50.0).contains(&candidate) {
            qwr = candidate;
            qwr_measured = true;
        }
    }

    let wtc = wce * 1_000_000.0 / blend;
    let purchased = if inputs.purchased_credits.is_finite() && inputs.purchased_credits > 0.0 {
        inputs.purchased_credits
    } else {
        DEFAULT_PURCHASED_CREDITS
    };
    let parity = purchased / wce.max(0.001) * 100.0;

    let weekly_usd = wce * usd_per_credit();
    let parity_usd = purchased * usd_per_credit();
    let five_hour_usd = weekly_usd / qwr.max(0.001);
    let per_million = weekly_usd / (wtc / 1_000_000.0);

    let wce_provenance = if wce_modelled {
        "modelled"
    } else {
        "provisional"
    };
    let qwr_provenance = if qwr_measured {
        "measured"
    } else {
        "provisional"
    };

    Tokenomics {
        weekly_credit_equivalent: Metric {
            value: wce,
            provenance: wce_provenance,
        },
        weekly_token_capacity: Metric {
            value: wtc,
            provenance: wce_provenance,
        },
        credit_to_quota_parity: Metric {
            value: parity,
            provenance: wce_provenance,
        },
        quota_window_ratio: Metric {
            value: qwr,
            provenance: qwr_provenance,
        },
        weekly_usd,
        parity_usd,
        five_hour_usd: if five_hour_usd.is_finite() {
            five_hour_usd
        } else {
            0.0
        },
        usd_per_million_tokens: if per_million.is_finite() {
            per_million
        } else {
            0.0
        },
        purchased_credits: purchased,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn baseline_reproduces_the_shared_analysis() {
        let estimate = estimate(Inputs::default());
        assert!((estimate.weekly_credit_equivalent.value - 923.0).abs() < 1e-9);
        assert_eq!(estimate.weekly_credit_equivalent.provenance, "provisional");
        assert!((estimate.weekly_token_capacity.value - 41_954_545.454_5).abs() < 1.0);
        assert!((estimate.credit_to_quota_parity.value - 13.5428).abs() < 1e-3);
        assert!((estimate.quota_window_ratio.value - 6.403).abs() < 1e-9);
        assert!((estimate.weekly_usd - 36.92).abs() < 1e-6);
        assert!((estimate.parity_usd - 5.0).abs() < 1e-9);
        assert!((estimate.five_hour_usd - 36.92 / 6.403).abs() < 1e-6);
        assert!((estimate.usd_per_million_tokens - 36.92 / 41.954545).abs() < 0.01);
    }

    #[test]
    fn observed_tokens_model_the_weekly_equivalent() {
        let estimate = estimate(Inputs {
            weekly_used_percent: Some(10.0),
            observed_tokens: Some(100_000_000.0),
            ..Default::default()
        });
        assert!((estimate.weekly_credit_equivalent.value - 22_000.0).abs() < 1e-6);
        assert_eq!(estimate.weekly_credit_equivalent.provenance, "modelled");
        assert_eq!(estimate.credit_to_quota_parity.provenance, "modelled");
    }

    #[test]
    fn small_weekly_consumption_keeps_the_baseline() {
        let estimate = estimate(Inputs {
            weekly_used_percent: Some(0.4),
            observed_tokens: Some(100_000_000.0),
            ..Default::default()
        });
        assert_eq!(estimate.weekly_credit_equivalent.provenance, "provisional");
        assert!((estimate.weekly_credit_equivalent.value - 923.0).abs() < 1e-9);
    }

    #[test]
    fn quota_window_ratio_pools_reset_free_intervals() {
        let estimate = estimate(Inputs {
            deltas: vec![(6.0, 1.0), (3.0, 0.5), (3.0, 0.5)],
            minimum_samples: 3,
            ..Default::default()
        });
        assert!((estimate.quota_window_ratio.value - 6.0).abs() < 1e-9);
        assert_eq!(estimate.quota_window_ratio.provenance, "measured");
    }

    #[test]
    fn backwards_and_oversized_intervals_are_ignored() {
        let estimate = estimate(Inputs {
            deltas: vec![(-1.0, 1.0), (4.0, 0.0), (40.0, 30.0), (f64::NAN, 1.0)],
            minimum_samples: 1,
            ..Default::default()
        });
        assert_eq!(estimate.quota_window_ratio.provenance, "provisional");
        assert!((estimate.quota_window_ratio.value - 6.403).abs() < 1e-9);
    }

    #[test]
    fn non_finite_inputs_never_reach_the_output() {
        let estimate = estimate(Inputs {
            weekly_used_percent: Some(f64::NAN),
            observed_tokens: Some(f64::INFINITY),
            purchased_credits: f64::NAN,
            ..Default::default()
        });
        for metric in [
            &estimate.weekly_credit_equivalent,
            &estimate.weekly_token_capacity,
            &estimate.credit_to_quota_parity,
            &estimate.quota_window_ratio,
        ] {
            assert!(metric.value.is_finite());
            assert!(metric.value >= 0.0);
        }
        assert!(estimate.weekly_usd.is_finite());
        assert!(estimate.usd_per_million_tokens.is_finite());
        assert!((estimate.purchased_credits - DEFAULT_PURCHASED_CREDITS).abs() < 1e-9);
    }
}
