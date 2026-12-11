#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

//! Windows tray shell for the Frontier Model Token Dashboard.
//!
//! Phase 2: live DeepSeek, MiniMax and ChatGPT Plus readings through the same
//! endpoints the macOS app uses. The ledger, charts and tokenomics arrive in
//! phases 3 and 4 — see `docs/windows/SPEC.md`.

mod auth;
mod ledger;
mod mail;
mod model;
mod providers;
mod report;
mod tokenomics;
mod update;
mod usage_reader;

use model::Snapshot;
use tauri::{
    image::Image,
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    Manager,
};

#[tauri::command]
async fn snapshot(app: tauri::AppHandle) -> Snapshot {
    let version = app.package_info().version.to_string();
    providers::build(&version, update::WINDOWS_BUILD).await
}

#[tauri::command]
fn dismiss_update(version: String) {
    update::dismiss(&version);
}

#[tauri::command]
fn open_release(url: String) {
    update::open_release(&url);
}

#[tauri::command]
fn open_report(path: String) {
    report::open_report(&path);
}

/// A 32×32 mark drawn in memory so the build needs no icon pipeline.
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
        .invoke_handler(tauri::generate_handler![
            snapshot,
            dismiss_update,
            open_release,
            open_report
        ])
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
