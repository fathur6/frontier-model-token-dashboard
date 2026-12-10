#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

//! Windows tray shell for the Frontier Model Token Dashboard.
//!
//! Phase 1: a typed `snapshot` command returning representative data, a tray
//! menu, and the window. Provider fetches, the SQLite ledger and the live
//! charts arrive in phase 2 — see `docs/windows/SPEC.md`.

use serde::Serialize;
use tauri::{
    image::Image,
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    Manager,
};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ProviderCard {
    balance: Option<f64>,
    credit: Option<f64>,
    prompts_remaining: Option<i64>,
    prompts_total: Option<i64>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct QuotaWindow {
    remaining_percent: Option<f64>,
    reset_at: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct OpenAICard {
    five_hour: QuotaWindow,
    weekly: QuotaWindow,
    estimated_cost: Option<f64>,
    plan: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Metric {
    value: f64,
    provenance: &'static str,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Tokenomics {
    weekly_credit_equivalent: Metric,
    weekly_token_capacity: Metric,
    credit_to_quota_parity: Metric,
    quota_window_ratio: Metric,
    weekly_usd: f64,
    parity_usd: f64,
    five_hour_usd: f64,
    usd_per_million_tokens: f64,
    purchased_credits: f64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Usage {
    total_tokens: f64,
    active_hours: i64,
    window_hours: i64,
    average_per_active_hour: f64,
}

#[derive(Serialize)]
struct Share {
    id: &'static str,
    tokens: f64,
    percent: f64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Snapshot {
    /// Phase 1 returns representative data only. The UI states this on screen.
    mock: bool,
    refreshed_at: &'static str,
    deepseek: ProviderCard,
    minimax: ProviderCard,
    openai: OpenAICard,
    tokenomics: Tokenomics,
    usage: Usage,
    shares: Vec<Share>,
}

#[tauri::command]
fn snapshot() -> Snapshot {
    Snapshot {
        mock: true,
        refreshed_at: "2026-12-10T08:30:00Z",
        deepseek: ProviderCard {
            balance: Some(10.92),
            credit: None,
            prompts_remaining: None,
            prompts_total: None,
        },
        minimax: ProviderCard {
            balance: None,
            credit: Some(14.20),
            prompts_remaining: None,
            prompts_total: None,
        },
        openai: OpenAICard {
            five_hour: QuotaWindow {
                remaining_percent: Some(94.0),
                reset_at: Some("2026-12-10T12:50:00Z".into()),
            },
            weekly: QuotaWindow {
                remaining_percent: Some(2.0),
                reset_at: Some("2026-12-10T16:43:00Z".into()),
            },
            estimated_cost: Some(121.65),
            plan: Some("plus".into()),
        },
        tokenomics: Tokenomics {
            weekly_credit_equivalent: Metric {
                value: 1_280.0,
                provenance: "modelled",
            },
            weekly_token_capacity: Metric {
                value: 58_181_818.0,
                provenance: "modelled",
            },
            credit_to_quota_parity: Metric {
                value: 9.77,
                provenance: "modelled",
            },
            quota_window_ratio: Metric {
                value: 6.326,
                provenance: "measured",
            },
            weekly_usd: 51.20,
            parity_usd: 5.00,
            five_hour_usd: 8.09,
            usd_per_million_tokens: 0.88,
            purchased_credits: 125.0,
        },
        usage: Usage {
            total_tokens: 57_020_000.0,
            active_hours: 32,
            window_hours: 168,
            average_per_active_hour: 1_780_000.0,
        },
        shares: vec![
            Share {
                id: "codex",
                tokens: 42_310_000.0,
                percent: 74.2,
            },
            Share {
                id: "hermes",
                tokens: 12_660_000.0,
                percent: 22.2,
            },
            Share {
                id: "openCode",
                tokens: 2_050_000.0,
                percent: 3.6,
            },
        ],
    }
}

/// A 32×32 mark drawn in memory so the scaffold needs no icon pipeline.
fn tray_icon() -> Image<'static> {
    const SIZE: u32 = 32;
    let mut rgba = vec![0u8; (SIZE * SIZE * 4) as usize];
    for y in 0..SIZE {
        for x in 0..SIZE {
            let dx = x as i32 - 16;
            let dy = y as i32 - 16;
            if dx * dx + dy * dy > 196 {
                continue;
            }
            let bar = ((8..=11).contains(&x) && (12..=24).contains(&y))
                || ((15..=18).contains(&x) && (8..=24).contains(&y))
                || ((22..=25).contains(&x) && (15..=24).contains(&y));
            let value = if bar { 0 } else { 255 };
            let i = ((y * SIZE + x) * 4) as usize;
            rgba[i] = value;
            rgba[i + 1] = value;
            rgba[i + 2] = value;
            rgba[i + 3] = 255;
        }
    }
    Image::new_owned(rgba, SIZE, SIZE)
}

fn show_main(app: &tauri::AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.show();
        let _ = window.set_focus();
    }
}

fn main() {
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![snapshot])
        .setup(|app| {
            let open = MenuItem::with_id(app, "open", "Open dashboard", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&open, &quit])?;

            TrayIconBuilder::with_id("main")
                .icon(tray_icon())
                .tooltip("Frontier Model Token Dashboard")
                .menu(&menu)
                .show_menu_on_left_click(true)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "open" => show_main(app),
                    "quit" => app.exit(0),
                    _ => {}
                })
                .build(app)?;

            Ok(())
        })
        .run(tauri::generate_context!())
        .expect("failed to run the dashboard");
}
