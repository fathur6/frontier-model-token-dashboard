//! Month-end report: the most recent *completed* month, generated once and
//! archived locally. Delivery is deliberately separate — the file is written
//! even when no mail transport is configured, so nothing is lost.

use std::path::PathBuf;

use serde::Serialize;
use time::{format_description::FormatItem, macros::format_description, OffsetDateTime};

use crate::ledger::{self, Ledger, Point};
use crate::mail;

const MONTH_FORMAT: &[FormatItem<'static>] = format_description!("[year]-[month]");

#[derive(Serialize, Clone, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ReportInfo {
    /// `2026-11`
    pub month: String,
    /// Human label, e.g. `November 2026`.
    pub label: String,
    pub path: String,
    pub rows: usize,
    pub total_tokens: i64,
}

fn month_bounds(now: OffsetDateTime) -> Option<(OffsetDateTime, OffsetDateTime)> {
    let first_of_this_month = now.replace_day(1).ok()?.replace_time(time::Time::MIDNIGHT);
    let last_month_end = first_of_this_month;
    let last_month_start = (last_month_end - time::Duration::days(1))
        .replace_day(1)
        .ok()?
        .replace_time(time::Time::MIDNIGHT);
    Some((last_month_start, last_month_end))
}

fn label_for(start: OffsetDateTime) -> String {
    let month_name = match start.month() {
        time::Month::January => "January",
        time::Month::February => "February",
        time::Month::March => "March",
        time::Month::April => "April",
        time::Month::May => "May",
        time::Month::June => "June",
        time::Month::July => "July",
        time::Month::August => "August",
        time::Month::September => "September",
        time::Month::October => "October",
        time::Month::November => "November",
        time::Month::December => "December",
    };
    format!("{month_name} {}", start.year())
}

fn csv(rows: &[Point]) -> String {
    let mut out = String::from("hour,deepseek_usd,openai_percent,openai_tokens\n");
    for row in rows {
        let stamp = OffsetDateTime::from_unix_timestamp(row.hour)
            .ok()
            .and_then(|moment| {
                moment
                    .format(&time::format_description::well_known::Rfc3339)
                    .ok()
            })
            .unwrap_or_default();
        out.push_str(&format!(
            "{stamp},{},{},{}\n",
            row.deepseek_usd
                .map(|v| format!("{v:.4}"))
                .unwrap_or_default(),
            row.openai_percent
                .map(|v| format!("{v:.2}"))
                .unwrap_or_default(),
            row.openai_tokens.map(|v| v.to_string()).unwrap_or_default()
        ));
    }
    out
}

/// Generates the report for the last completed month when it is due and not
/// already archived. Returns the report plus any delivery warning.
pub fn maybe_generate(store: &Ledger, now: i64) -> (Option<ReportInfo>, Vec<String>) {
    let mut warnings = Vec::new();

    let (Some(moment), Some(dir)) = (
        OffsetDateTime::from_unix_timestamp(now).ok(),
        ledger::data_dir(),
    ) else {
        return (None, warnings);
    };
    let local = OffsetDateTime::now_local().unwrap_or(moment);
    let Some((start, end)) = month_bounds(local) else {
        return (None, warnings);
    };
    let Ok(month) = start.format(MONTH_FORMAT) else {
        return (None, warnings);
    };

    if store.is_month_reported(&month).unwrap_or(true) {
        return (None, warnings);
    }

    let Ok(rows) = store.rows_between(start.unix_timestamp(), end.unix_timestamp()) else {
        return (None, warnings);
    };
    // A month with no recorded hours is not a report; leave it unmarked so a
    // later refresh can still pick it up.
    if rows.is_empty() {
        return (None, warnings);
    }

    let label = label_for(start);
    let contents = csv(&rows);
    let reports = dir.join("reports");
    if std::fs::create_dir_all(&reports).is_err() {
        return (None, warnings);
    }
    let file_name = format!("frontier-report-{month}.csv");
    let path = reports.join(&file_name);
    if std::fs::write(&path, &contents).is_err() {
        return (None, warnings);
    }

    let total_tokens: i64 = rows.iter().filter_map(|row| row.openai_tokens).sum();

    // Delivery is optional. With no transport configured the archive is final;
    // with one configured, a failed send keeps the month unmarked so the next
    // refresh retries rather than losing it.
    let config = mail::load_config();
    let delivered = match &config {
        Some(config) => {
            let subject = format!("Frontier usage report — {label}");
            let body = format!(
                "Attached: the {label} usage report.\n\n{} hourly rows · {} OpenAI tokens.\n",
                rows.len(),
                total_tokens
            );
            match mail::send_report(config, &subject, &body, &file_name, &contents) {
                Ok(()) => true,
                Err(error) => {
                    warnings.push(format!("report email failed: {error}"));
                    false
                }
            }
        }
        None => true,
    };

    if delivered {
        let _ = store.mark_month_reported(&month);
    }

    (
        Some(ReportInfo {
            month,
            label,
            path: path.to_string_lossy().to_string(),
            rows: rows.len(),
            total_tokens,
        }),
        warnings,
    )
}

/// Opens a generated report, refusing any path outside the reports directory.
pub fn open_report(path: &str) {
    let Some(dir) = ledger::data_dir().map(|dir| dir.join("reports")) else {
        return;
    };
    let target = PathBuf::from(path);
    let Ok(canonical_dir) = dir.canonicalize() else {
        return;
    };
    let Ok(canonical_target) = target.canonicalize() else {
        return;
    };
    if !canonical_target.starts_with(&canonical_dir) {
        return;
    }

    #[cfg(target_os = "windows")]
    {
        let _ = std::process::Command::new("explorer")
            .arg(format!("/select,{}", canonical_target.display()))
            .spawn();
    }
    #[cfg(target_os = "macos")]
    {
        let _ = std::process::Command::new("open")
            .arg(&canonical_target)
            .spawn();
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let _ = std::process::Command::new("xdg-open")
            .arg(&canonical_target)
            .spawn();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn csv_includes_a_header_and_one_row_per_point() {
        let rows = vec![
            Point {
                hour: 1_800_000_000,
                deepseek_usd: Some(12.5),
                openai_percent: Some(44.0),
                openai_tokens: Some(1_000),
            },
            Point {
                hour: 1_800_003_600,
                deepseek_usd: None,
                openai_percent: Some(43.5),
                openai_tokens: None,
            },
        ];
        let text = csv(&rows);
        assert!(text.starts_with("hour,deepseek_usd,openai_percent,openai_tokens\n"));
        assert_eq!(text.lines().count(), 3);
        assert!(text.contains("12.5000"));
        assert!(text.contains(",1000"));
    }

    #[test]
    fn month_bounds_cover_the_previous_calendar_month() {
        let now = OffsetDateTime::from_unix_timestamp(1_800_000_000).unwrap();
        let (start, end) = month_bounds(now).unwrap();
        assert_eq!(start.day(), 1);
        assert!(start < end);
        assert_eq!(end.day(), 1);
    }
}
