//! Optional SMTP delivery for the month-end report.
//!
//! Configuration lives at `%LOCALAPPDATA%\FrontierWidget\mail.json`; the
//! password is read from the widget store (Credential Manager / Keychain) under
//! `FrontierWidget` / `smtp`, with a config fallback for testing only.

use std::path::PathBuf;

use lettre::message::{header::ContentType, Attachment, MultiPart, SinglePart};
use lettre::transport::smtp::authentication::Credentials;
use lettre::transport::smtp::client::{Tls, TlsParameters};
use lettre::{Message, SmtpTransport, Transport};
use serde::Deserialize;

use crate::auth;
use crate::ledger;

#[derive(Deserialize, Clone, Debug)]
pub struct MailConfig {
    pub host: String,
    pub port: u16,
    pub username: String,
    pub from: String,
    pub to: String,
    /// Discouraged: prefer the widget store. Accepted so a fresh install can be
    /// smoke-tested without touching the credential store.
    #[serde(default)]
    pub password: Option<String>,
    /// `starttls` (default), `implicit` or `none`.
    #[serde(default)]
    pub security: Option<String>,
}

impl MailConfig {
    pub fn validate(&self) -> Result<(), String> {
        if self.host.trim().is_empty() {
            return Err("host is empty".into());
        }
        if self.port == 0 {
            return Err("port must be greater than zero".into());
        }
        if self.username.trim().is_empty() {
            return Err("username is empty".into());
        }
        if !self.from.contains('@') || !self.to.contains('@') {
            return Err("from and to must be email addresses".into());
        }
        match self.security.as_deref().unwrap_or("starttls") {
            "starttls" | "implicit" | "none" => Ok(()),
            other => Err(format!("unknown security mode: {other}")),
        }
    }

    fn password(&self) -> Option<String> {
        auth::stored_secret("smtp").or_else(|| {
            self.password
                .clone()
                .map(|value| value.trim().to_string())
                .filter(|value| !value.is_empty())
        })
    }
}

pub fn config_path() -> Option<PathBuf> {
    // An override keeps smoke tests away from the real configuration.
    if let Ok(path) = std::env::var("FRONTIER_MAIL_CONFIG") {
        if !path.trim().is_empty() {
            return Some(PathBuf::from(path));
        }
    }
    Some(ledger::data_dir()?.join("mail.json"))
}

pub fn load_config() -> Option<MailConfig> {
    let text = std::fs::read_to_string(config_path()?).ok()?;
    let config: MailConfig = serde_json::from_str(&text).ok()?;
    config.validate().ok()?;
    Some(config)
}

/// Builds the message without sending it, so the composition can be tested.
pub fn build_message(
    config: &MailConfig,
    subject: &str,
    body: &str,
    attachment_name: &str,
    attachment_body: &str,
) -> Result<Message, String> {
    let from = config
        .from
        .parse()
        .map_err(|error| format!("from address: {error}"))?;
    let to = config
        .to
        .parse()
        .map_err(|error| format!("to address: {error}"))?;
    let content_type = ContentType::parse("text/csv").map_err(|error| error.to_string())?;

    let multipart = MultiPart::mixed()
        .singlepart(SinglePart::plain(body.to_string()))
        .singlepart(
            Attachment::new(attachment_name.to_string())
                .body(attachment_body.to_string(), content_type),
        );

    Message::builder()
        .from(from)
        .to(to)
        .subject(subject.to_string())
        .multipart(multipart)
        .map_err(|error| format!("message: {error}"))
}

fn transport(config: &MailConfig) -> Result<SmtpTransport, String> {
    let password = config
        .password()
        .ok_or("no SMTP password in the widget store")?;
    let tls = TlsParameters::new(config.host.clone()).map_err(|error| error.to_string())?;
    let tls_mode = match config.security.as_deref().unwrap_or("starttls") {
        "implicit" => Tls::Wrapper(tls),
        "none" => Tls::None,
        _ => Tls::Required(tls),
    };

    Ok(SmtpTransport::builder_dangerous(&config.host)
        .port(config.port)
        .tls(tls_mode)
        .credentials(Credentials::new(config.username.clone(), password))
        .timeout(Some(std::time::Duration::from_secs(20)))
        .build())
}

/// Sends the report. Returns the transport error so the caller can keep the
/// month unmarked and retry on the next refresh.
pub fn send_report(
    config: &MailConfig,
    subject: &str,
    body: &str,
    attachment_name: &str,
    attachment_body: &str,
) -> Result<(), String> {
    let message = build_message(config, subject, body, attachment_name, attachment_body)?;
    transport(config)?
        .send(&message)
        .map(|_| ())
        .map_err(|error| error.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config() -> MailConfig {
        MailConfig {
            host: "smtp.example.com".into(),
            port: 587,
            username: "aman@example.com".into(),
            from: "aman@example.com".into(),
            to: "reports@example.com".into(),
            password: Some("secret".into()),
            security: None,
        }
    }

    #[test]
    fn valid_config_passes() {
        assert!(config().validate().is_ok());
    }

    #[test]
    fn invalid_fields_are_rejected() {
        let mut broken = config();
        broken.host = "  ".into();
        assert!(broken.validate().is_err());

        let mut broken = config();
        broken.to = "not-an-address".into();
        assert!(broken.validate().is_err());

        let mut broken = config();
        broken.security = Some("ssl3".into());
        assert!(broken.validate().is_err());
    }

    #[test]
    fn message_carries_subject_recipient_and_attachment() {
        let message = build_message(
            &config(),
            "Frontier report — November 2026",
            "Attached is the November report.",
            "frontier-report-2026-11.csv",
            "hour,deepseek_usd\n2026-11-01T00:00:00Z,12.5\n",
        )
        .expect("build");

        let raw = String::from_utf8_lossy(&message.formatted()).to_string();
        assert!(raw.contains("Frontier report"));
        assert!(raw.contains("reports@example.com"));
        assert!(raw.contains("frontier-report-2026-11.csv"));
        assert!(raw.contains("text/csv"));
    }

    /// End-to-end transport smoke test against a local sink.
    /// Run: `FRONTIER_MAIL_CONFIG=/tmp/mail.json cargo test smtp_smoke -- --ignored`.
    #[test]
    #[ignore]
    fn smtp_smoke() {
        let config = load_config().expect("mail config");
        send_report(
            &config,
            "Frontier smoke test",
            "Body of the smoke test.",
            "smoke.csv",
            "hour,deepseek_usd\n2026-11-01T00:00:00Z,12.5\n",
        )
        .expect("send");
    }

    #[test]
    fn message_rejects_a_malformed_sender() {
        let mut broken = config();
        broken.from = "nope".into();
        assert!(build_message(&broken, "s", "b", "a.csv", "x").is_err());
    }
}
