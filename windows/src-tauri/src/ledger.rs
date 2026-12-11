//! Durable hourly history, using the same schema as the macOS ledger so a
//! database can move between machines.

use std::path::{Path, PathBuf};

use rusqlite::{params, Connection};
use serde::Serialize;
use time::{format_description::well_known::Rfc3339, OffsetDateTime};

pub const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS quota_snapshots(
  hour TEXT PRIMARY KEY,
  deepseek_usd REAL,
  openai_percent REAL,
  source TEXT,
  recorded_at TEXT,
  deepseek_input_tokens INTEGER,
  openai_input_tokens INTEGER,
  openai_estimated_cost_usd REAL,
  openai_five_hour_percent REAL,
  openai_five_hour_reset_at REAL
);
CREATE INDEX IF NOT EXISTS idx_quota_snapshots_hour ON quota_snapshots(hour);
CREATE TABLE IF NOT EXISTS quota_month_mark(yyyy_mm TEXT PRIMARY KEY, emailed_at TEXT);
CREATE TABLE IF NOT EXISTS usage_observations(
  source TEXT NOT NULL, id TEXT NOT NULL, provider TEXT NOT NULL,
  session_id TEXT NOT NULL, request_id TEXT NOT NULL,
  hour TEXT NOT NULL, tokens INTEGER NOT NULL, cost REAL,
  PRIMARY KEY(source,id)
);
CREATE TABLE IF NOT EXISTS usage_managed_hours(hour TEXT NOT NULL, provider TEXT NOT NULL, PRIMARY KEY(hour,provider));
CREATE TABLE IF NOT EXISTS usage_source_state(source TEXT PRIMARY KEY, observed_through REAL NOT NULL);
";

/// One hourly reading as the charts need it.
#[derive(Serialize, Clone)]
#[serde(rename_all = "camelCase")]
pub struct Point {
    pub hour: i64,
    pub deepseek_usd: Option<f64>,
    pub openai_percent: Option<f64>,
    pub openai_tokens: Option<i64>,
}

pub struct Ledger {
    connection: Connection,
}

fn iso(hour: i64) -> String {
    OffsetDateTime::from_unix_timestamp(hour)
        .ok()
        .and_then(|moment| moment.format(&Rfc3339).ok())
        .unwrap_or_default()
}

fn parse_iso(text: &str) -> Option<i64> {
    OffsetDateTime::parse(text, &Rfc3339)
        .ok()
        .map(|moment| moment.unix_timestamp())
}

/// `%LOCALAPPDATA%\FrontierWidget` on Windows, `~/Library/Application Support/FrontierWidget` on macOS.
pub fn data_dir() -> Option<PathBuf> {
    let dir = dirs::data_local_dir()?.join("FrontierWidget");
    std::fs::create_dir_all(&dir).ok()?;
    Some(dir)
}

pub fn default_path() -> Option<PathBuf> {
    Some(data_dir()?.join("quota.db"))
}

impl Ledger {
    pub fn open(path: &Path) -> rusqlite::Result<Ledger> {
        let connection = Connection::open(path)?;
        connection.execute_batch("PRAGMA journal_mode=WAL;")?;
        connection.execute_batch(SCHEMA)?;
        Ok(Ledger { connection })
    }

    /// Upsert one hour. A NULL value never erases a known one, matching the
    /// macOS ledger's COALESCE rule.
    pub fn record(
        &self,
        hour: i64,
        deepseek_usd: Option<f64>,
        openai_percent: Option<f64>,
        five_hour_percent: Option<f64>,
        five_hour_reset: Option<i64>,
    ) -> rusqlite::Result<()> {
        self.connection.execute(
            "INSERT INTO quota_snapshots(hour, deepseek_usd, openai_percent, openai_five_hour_percent, openai_five_hour_reset_at, source, recorded_at)
             VALUES(?1, ?2, ?3, ?4, ?5, 'windows', ?6)
             ON CONFLICT(hour) DO UPDATE SET
               deepseek_usd = COALESCE(excluded.deepseek_usd, quota_snapshots.deepseek_usd),
               openai_percent = COALESCE(excluded.openai_percent, quota_snapshots.openai_percent),
               openai_five_hour_percent = COALESCE(excluded.openai_five_hour_percent, quota_snapshots.openai_five_hour_percent),
               openai_five_hour_reset_at = COALESCE(excluded.openai_five_hour_reset_at, quota_snapshots.openai_five_hour_reset_at),
               source = excluded.source,
               recorded_at = excluded.recorded_at",
            params![
                iso(hour),
                deepseek_usd,
                openai_percent,
                five_hour_percent,
                five_hour_reset.map(|value| value as f64),
                iso(hour)
            ],
        )?;
        Ok(())
    }

    /// Reset-free intervals as (five-hour used delta, weekly used delta).
    /// Two rows sharing a five-hour reset timestamp are comparable; a reset
    /// boundary would otherwise look like a large backwards jump.
    pub fn quota_deltas(&self, since: i64) -> rusqlite::Result<Vec<(f64, f64)>> {
        let mut statement = self.connection.prepare(
            "SELECT openai_percent, openai_five_hour_percent, openai_five_hour_reset_at
             FROM quota_snapshots WHERE hour >= ?1 ORDER BY hour ASC",
        )?;
        let rows = statement.query_map(params![iso(since)], |row| {
            Ok((
                row.get::<_, Option<f64>>(0)?,
                row.get::<_, Option<f64>>(1)?,
                row.get::<_, Option<f64>>(2)?,
            ))
        })?;

        let mut deltas = Vec::new();
        let mut previous: Option<(f64, f64, Option<f64>)> = None;
        for row in rows.flatten() {
            let (week, five, reset) = row;
            if let (Some(week), Some(five)) = (week, five) {
                if let Some((previous_week, previous_five, previous_reset)) = previous {
                    if previous_reset == reset {
                        deltas.push((previous_five - five, previous_week - week));
                    }
                }
                previous = Some((week, five, reset));
            }
        }
        Ok(deltas)
    }

    /// Stores one hour of processed tokens so the usage chart has a durable
    /// series. The column name is chosen from a fixed match, never interpolated
    /// from user data.
    pub fn record_usage_hour(
        &self,
        hour: i64,
        provider: &str,
        tokens: i64,
    ) -> rusqlite::Result<()> {
        let column = if provider == "openAI" {
            "openai_input_tokens"
        } else {
            "deepseek_input_tokens"
        };
        let sql = format!(
            "INSERT INTO quota_snapshots(hour, {column}, source, recorded_at)
             VALUES(?1, ?2, 'usage', ?3)
             ON CONFLICT(hour) DO UPDATE SET {column} = excluded.{column}"
        );
        self.connection
            .execute(&sql, params![iso(hour), tokens.max(0), iso(hour)])?;
        Ok(())
    }

    /// Points from `since` onward, oldest first.
    pub fn recent(&self, since: i64) -> rusqlite::Result<Vec<Point>> {
        let mut statement = self.connection.prepare(
            "SELECT hour, deepseek_usd, openai_percent, openai_input_tokens
             FROM quota_snapshots WHERE hour >= ?1 ORDER BY hour ASC",
        )?;
        let rows = statement.query_map(params![iso(since)], |row| {
            let hour: String = row.get(0)?;
            Ok(Point {
                hour: parse_iso(&hour).unwrap_or(0),
                deepseek_usd: row.get(1)?,
                openai_percent: row.get(2)?,
                openai_tokens: row.get(3)?,
            })
        })?;
        rows.collect()
    }

    /// Points inside `[from, to)`, oldest first.
    pub fn rows_between(&self, from: i64, to: i64) -> rusqlite::Result<Vec<Point>> {
        let mut statement = self.connection.prepare(
            "SELECT hour, deepseek_usd, openai_percent, openai_input_tokens
             FROM quota_snapshots WHERE hour >= ?1 AND hour < ?2 ORDER BY hour ASC",
        )?;
        let rows = statement.query_map(params![iso(from), iso(to)], |row| {
            let hour: String = row.get(0)?;
            Ok(Point {
                hour: parse_iso(&hour).unwrap_or(0),
                deepseek_usd: row.get(1)?,
                openai_percent: row.get(2)?,
                openai_tokens: row.get(3)?,
            })
        })?;
        rows.collect()
    }

    pub fn is_month_reported(&self, yyyy_mm: &str) -> rusqlite::Result<bool> {
        self.connection
            .query_row(
                "SELECT 1 FROM quota_month_mark WHERE yyyy_mm = ?1",
                params![yyyy_mm],
                |_| Ok(()),
            )
            .map(|_| true)
            .or_else(|error| match error {
                rusqlite::Error::QueryReturnedNoRows => Ok(false),
                other => Err(other),
            })
    }

    pub fn mark_month_reported(&self, yyyy_mm: &str) -> rusqlite::Result<()> {
        self.connection.execute(
            "INSERT INTO quota_month_mark(yyyy_mm, emailed_at) VALUES(?1, ?2)
             ON CONFLICT(yyyy_mm) DO UPDATE SET emailed_at = excluded.emailed_at",
            params![yyyy_mm, iso(OffsetDateTime::now_utc().unix_timestamp())],
        )?;
        Ok(())
    }

    /// Twelve months by default, measured from the first day of the cutoff month.
    pub fn prune(&self, months: i32, now: i64) -> rusqlite::Result<()> {
        let cutoff = now - i64::from(months) * 30 * 24 * 3_600;
        self.connection.execute(
            "DELETE FROM quota_snapshots WHERE hour < ?1",
            params![iso(cutoff)],
        )?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_path(name: &str) -> PathBuf {
        let mut path = std::env::temp_dir();
        path.push(format!("frontier-ledger-{name}-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&path);
        path
    }

    #[test]
    fn records_and_reads_back_in_hour_order() {
        let path = temp_path("order");
        let ledger = Ledger::open(&path).expect("open");
        ledger
            .record(1_800_000_000, Some(12.5), Some(44.0), Some(80.0), None)
            .unwrap();
        ledger
            .record(1_800_003_600, Some(11.0), Some(43.5), None, None)
            .unwrap();

        let points = ledger.recent(1_800_000_000).unwrap();
        assert_eq!(points.len(), 2);
        assert_eq!(points[0].hour, 1_800_000_000);
        assert_eq!(points[0].deepseek_usd, Some(12.5));
        assert_eq!(points[1].deepseek_usd, Some(11.0));
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn null_never_erases_a_known_value() {
        let path = temp_path("coalesce");
        let ledger = Ledger::open(&path).expect("open");
        ledger
            .record(1_800_000_000, Some(12.5), Some(44.0), Some(80.0), None)
            .unwrap();
        ledger
            .record(1_800_000_000, None, None, None, None)
            .unwrap();

        let points = ledger.recent(1_800_000_000).unwrap();
        assert_eq!(points[0].deepseek_usd, Some(12.5));
        assert_eq!(points[0].openai_percent, Some(44.0));
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn prune_removes_only_old_hours() {
        let path = temp_path("prune");
        let ledger = Ledger::open(&path).expect("open");
        let now = 1_800_000_000;
        ledger
            .record(now - 400 * 24 * 3_600, Some(1.0), None, None, None)
            .unwrap();
        ledger.record(now, Some(2.0), None, None, None).unwrap();

        ledger.prune(12, now).unwrap();
        let points = ledger.recent(0).unwrap();
        assert_eq!(points.len(), 1);
        assert_eq!(points[0].deepseek_usd, Some(2.0));
        let _ = std::fs::remove_file(&path);
    }
}
