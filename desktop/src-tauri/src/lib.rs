mod cache;

use cache::{CacheManager, CacheStats, CacheTrackInput, CachedTrackRecord, SharedCache};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tauri::{
    menu::{Menu, MenuItem, PredefinedMenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    Emitter, Manager, State, WindowEvent,
};

pub struct DesktopState {
    pub cache: SharedCache,
    pub close_to_tray: AtomicBool,
}

#[tauri::command]
fn cache_list(state: State<'_, DesktopState>) -> Vec<CachedTrackRecord> {
    state.cache.list()
}

#[tauri::command]
fn cache_stats(state: State<'_, DesktopState>) -> CacheStats {
    state.cache.stats()
}

#[tauri::command]
async fn cache_download(
    state: State<'_, DesktopState>,
    track: CacheTrackInput,
    url: String,
    bearer_token: Option<String>,
) -> Result<CachedTrackRecord, String> {
    state.cache.download(track, url, bearer_token).await
}

#[tauri::command]
fn cache_remove(state: State<'_, DesktopState>, track_id: String) -> Result<bool, String> {
    state.cache.remove(&track_id)
}

#[tauri::command]
fn cache_clear(state: State<'_, DesktopState>) -> Result<(), String> {
    state.cache.clear_all()
}

#[tauri::command]
fn set_close_to_tray(state: State<'_, DesktopState>, enabled: bool) {
    state.close_to_tray.store(enabled, Ordering::Relaxed);
}

#[tauri::command]
fn get_close_to_tray(state: State<'_, DesktopState>) -> bool {
    state.close_to_tray.load(Ordering::Relaxed)
}

#[tauri::command]
fn quit_app(app: tauri::AppHandle) {
    app.exit(0);
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .register_uri_scheme_protocol("cadence-cache", |ctx, req| {
            let state = ctx.app_handle().state::<DesktopState>();
            state.cache.serve_protocol_request(&req)
        })
        .setup(|app| {
            let app_data = app
                .path()
                .app_data_dir()
                .map_err(|e| format!("Failed resolving app data dir: {e}"))?;
            let cache = Arc::new(CacheManager::new(app_data)?);
            app.manage(DesktopState {
                cache,
                close_to_tray: AtomicBool::new(true),
            });

            let show_item = MenuItem::with_id(app, "show", "Show Cadence", true, None::<&str>)?;
            let toggle_item =
                MenuItem::with_id(app, "play_pause", "Play / Pause", true, None::<&str>)?;
            let next_item = MenuItem::with_id(app, "next", "Next Track", true, None::<&str>)?;
            let prev_item =
                MenuItem::with_id(app, "previous", "Previous Track", true, None::<&str>)?;
            let sep = PredefinedMenuItem::separator(app)?;
            let quit_item = MenuItem::with_id(app, "quit", "Quit Cadence", true, None::<&str>)?;
            let menu = Menu::with_items(
                app,
                &[
                    &show_item,
                    &sep,
                    &toggle_item,
                    &next_item,
                    &prev_item,
                    &sep,
                    &quit_item,
                ],
            )?;

            let mut tray_builder = TrayIconBuilder::with_id("cadence-tray")
                .tooltip("Cadence")
                .menu(&menu)
                .show_menu_on_left_click(false)
                .on_menu_event(|app, event| match event.id.as_ref() {
                    "show" => {
                        if let Some(win) = app.get_webview_window("main") {
                            let _ = win.show();
                            let _ = win.unminimize();
                            let _ = win.set_focus();
                        }
                    }
                    "play_pause" | "next" | "previous" => {
                        let _ = app.emit("cadence://media-control", event.id.as_ref());
                    }
                    "quit" => {
                        app.exit(0);
                    }
                    _ => {}
                })
                .on_tray_icon_event(|tray, event| {
                    if let TrayIconEvent::Click {
                        button: MouseButton::Left,
                        button_state: MouseButtonState::Up,
                        ..
                    } = event
                    {
                        let app = tray.app_handle();
                        if let Some(win) = app.get_webview_window("main") {
                            let _ = win.show();
                            let _ = win.unminimize();
                            let _ = win.set_focus();
                        }
                    }
                });

            if let Some(icon) = app.default_window_icon().cloned() {
                tray_builder = tray_builder.icon(icon);
            }
            tray_builder.build(app)?;

            Ok(())
        })
        .on_window_event(|window, event| {
            if let WindowEvent::CloseRequested { api, .. } = event {
                let state = window.state::<DesktopState>();
                if state.close_to_tray.load(Ordering::Relaxed) {
                    api.prevent_close();
                    let _ = window.hide();
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            cache_list,
            cache_stats,
            cache_download,
            cache_remove,
            cache_clear,
            set_close_to_tray,
            get_close_to_tray,
            quit_app
        ])
        .run(tauri::generate_context!())
        .expect("error while running Cadence desktop application");
}
