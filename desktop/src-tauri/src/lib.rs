mod cache;
mod credentials;
mod prefs;

use cache::{
    CacheManager, CacheStats, CacheTrackInput, CachedTrackRecord, DownloadProgress, SharedCache,
};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use tauri::{
    ipc::Channel,
    menu::{Menu, MenuItem, PredefinedMenuItem},
    tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent},
    window::Color,
    Emitter, Manager, State, WebviewUrl, WebviewWindowBuilder, WindowEvent,
};
use tauri_plugin_window_state::{AppHandleExt, StateFlags, WindowExt};

const MINI_WIDTH: f64 = 376.0;
const MINI_HEIGHT: f64 = 126.0;
#[cfg(target_os = "windows")]
const WEBVIEW_BROWSER_ARGS: &str =
    "--disable-features=msWebOOUI,msPdfOOUI --autoplay-policy=no-user-gesture-required";

/// What the window-state plugin remembers. Visibility stays under the app's control.
fn window_state_flags() -> StateFlags {
    StateFlags::SIZE | StateFlags::POSITION | StateFlags::MAXIMIZED
}

/// Saved when a window is put away, not only on exit, so a shutdown does not lose it.
/// The plugin reads window geometry while locking its cache, so this runs on the main thread.
fn remember_windows(app: &tauri::AppHandle) {
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        let _ = handle.save_window_state(window_state_flags());
    });
}

pub struct DesktopState {
    pub cache: SharedCache,
    pub prefs: prefs::PrefsStore,
    pub close_to_tray: AtomicBool,
    pub mini_always_on_top: AtomicBool,
    pub mini_creating: AtomicBool,
}

struct MiniCreateReset<'a>(&'a AtomicBool);

impl Drop for MiniCreateReset<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

fn restore_main_window(app: &tauri::AppHandle) {
    if let Some(mini) = app.get_webview_window("mini") {
        remember_windows(app);
        let _ = mini.hide();
    }
    if let Some(win) = app.get_webview_window("main") {
        let _ = win.show();
        let _ = win.unminimize();
        let _ = win.set_focus();
    }
}

fn open_mini_player_impl(app: &tauri::AppHandle) -> Result<(), String> {
    let state = app.state::<DesktopState>();
    let pinned = state.mini_always_on_top.load(Ordering::Relaxed);

    if let Some(mini) = app.get_webview_window("mini") {
        let _ = mini.set_always_on_top(pinned);
        let _ = mini.show();
        let _ = mini.unminimize();
        let _ = mini.set_focus();
    } else {
        if state
            .mini_creating
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return Ok(());
        }
        let _reset = MiniCreateReset(&state.mini_creating);

        let mut builder = WebviewWindowBuilder::new(
            app,
            "mini",
            WebviewUrl::App("index.html?window=mini".into()),
        )
        .title("Cadence Mini")
        .inner_size(MINI_WIDTH, MINI_HEIGHT)
        .resizable(false)
        .maximizable(false)
        .minimizable(false)
        .decorations(false)
        .always_on_top(pinned)
        .shadow(true)
        .visible(false)
        .background_color(Color(11, 10, 16, 255));

        #[cfg(target_os = "windows")]
        {
            builder = builder.additional_browser_args(WEBVIEW_BROWSER_ARGS);
        }

        if let Ok(Some(monitor)) = app.primary_monitor() {
            let scale = monitor.scale_factor();
            let work = monitor.work_area();
            let right = (work.position.x + work.size.width as i32) as f64 / scale;
            let bottom = (work.position.y + work.size.height as i32) as f64 / scale;
            let x = (right - MINI_WIDTH - 24.0).max(24.0);
            let y = (bottom - MINI_HEIGHT - 24.0).max(24.0);
            builder = builder.position(x, y);
        } else {
            builder = builder.center();
        }

        let mini = builder
            .build()
            .map_err(|e| format!("Failed creating mini-player window: {e}"))?;
        // Moves it from the bottom-right default to where it was last left, then shows it.
        let window = mini.clone();
        let _ = app.run_on_main_thread(move || {
            let _ = window.restore_state(StateFlags::POSITION);
            let _ = window.show();
            let _ = window.set_focus();
        });
    }

    if let Some(main) = app.get_webview_window("main") {
        let _ = main.hide();
    }
    let _ = app.emit("cadence://mini-request-state", ());
    Ok(())
}

#[tauri::command]
fn cache_list(state: State<'_, DesktopState>, owner: String) -> Vec<CachedTrackRecord> {
    state.cache.list(&owner)
}

#[tauri::command]
fn cache_stats(state: State<'_, DesktopState>, owner: String) -> CacheStats {
    state.cache.stats(&owner)
}

#[tauri::command]
async fn cache_download(
    state: State<'_, DesktopState>,
    track: CacheTrackInput,
    url: String,
    bearer_token: Option<String>,
    on_progress: Channel<DownloadProgress>,
) -> Result<CachedTrackRecord, String> {
    state
        .cache
        .download(track, url, bearer_token, |progress| {
            let _ = on_progress.send(progress);
        })
        .await
}

#[tauri::command]
fn cache_cancel(state: State<'_, DesktopState>, track_id: String) {
    state.cache.cancel(&track_id);
}

#[tauri::command]
fn cache_remove(
    state: State<'_, DesktopState>,
    owner: String,
    track_id: String,
) -> Result<bool, String> {
    state.cache.remove(&owner, &track_id)
}

#[tauri::command]
fn cache_clear(state: State<'_, DesktopState>, owner: String) -> Result<(), String> {
    state.cache.clear(&owner)
}

#[tauri::command]
fn cache_set_limit(state: State<'_, DesktopState>, bytes: u64) -> Result<(), String> {
    state.cache.set_limit(bytes)
}

#[tauri::command]
fn cache_touch(state: State<'_, DesktopState>, track_id: String) -> Result<(), String> {
    state.cache.touch(&track_id)
}

#[tauri::command]
fn set_close_to_tray(state: State<'_, DesktopState>, enabled: bool) {
    state.close_to_tray.store(enabled, Ordering::Relaxed);
}

#[tauri::command]
async fn open_mini_player(app: tauri::AppHandle) -> Result<(), String> {
    open_mini_player_impl(&app)
}

#[tauri::command]
async fn close_mini_player(app: tauri::AppHandle) {
    restore_main_window(&app);
}

#[tauri::command]
fn set_mini_always_on_top(
    app: tauri::AppHandle,
    state: State<'_, DesktopState>,
    enabled: bool,
) -> bool {
    state.mini_always_on_top.store(enabled, Ordering::Relaxed);
    state.prefs.save(&prefs::Prefs {
        mini_always_on_top: enabled,
    });
    if let Some(mini) = app.get_webview_window("mini") {
        let _ = mini.set_always_on_top(enabled);
    }
    enabled
}

#[tauri::command]
fn get_mini_always_on_top(state: State<'_, DesktopState>) -> bool {
    state.mini_always_on_top.load(Ordering::Relaxed)
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        // First, so a second start hands over before anything else is set up.
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            restore_main_window(app);
        }))
        .plugin(
            tauri_plugin_window_state::Builder::new()
                .with_state_flags(window_state_flags())
                // The mini-player gets only its position back, after it is created.
                .skip_initial_state("mini")
                .build(),
        )
        .plugin(tauri_plugin_opener::init())
        .register_uri_scheme_protocol("cadence-cache", |ctx, req| {
            let state = ctx.app_handle().state::<DesktopState>();
            state.cache.serve_protocol_request(&req)
        })
        .setup(|app| {
            let app_data = app
                .path()
                .app_data_dir()
                .map_err(|e| format!("Failed resolving app data dir: {e}"))?;
            let prefs = prefs::PrefsStore::new(app_data.join("desktop-prefs.json"));
            let pinned = prefs.load().mini_always_on_top;
            let cache = Arc::new(CacheManager::new(app_data)?);
            app.manage(DesktopState {
                cache,
                prefs,
                close_to_tray: AtomicBool::new(true),
                mini_always_on_top: AtomicBool::new(pinned),
                mini_creating: AtomicBool::new(false),
            });

            let show_item = MenuItem::with_id(app, "show", "Show Cadence", true, None::<&str>)?;
            let mini_item =
                MenuItem::with_id(app, "mini_player", "Open Mini-Player", true, None::<&str>)?;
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
                    &mini_item,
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
                        restore_main_window(app);
                    }
                    "mini_player" => {
                        let handle = app.clone();
                        tauri::async_runtime::spawn(async move {
                            let _ = open_mini_player_impl(&handle);
                        });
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
                        restore_main_window(tray.app_handle());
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
                if window.label() == "mini" {
                    api.prevent_close();
                    restore_main_window(window.app_handle());
                    return;
                }
                let state = window.state::<DesktopState>();
                if state.close_to_tray.load(Ordering::Relaxed) {
                    api.prevent_close();
                    remember_windows(window.app_handle());
                    let _ = window.hide();
                } else {
                    window.app_handle().exit(0);
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            cache_list,
            cache_stats,
            cache_download,
            cache_cancel,
            cache_remove,
            cache_clear,
            cache_set_limit,
            cache_touch,
            credentials::credential_set,
            credentials::credential_get,
            credentials::credential_delete,
            set_close_to_tray,
            open_mini_player,
            close_mini_player,
            set_mini_always_on_top,
            get_mini_always_on_top
        ])
        .run(tauri::generate_context!())
        .expect("error while running Cadence desktop application");
}

#[cfg(test)]
mod tests {
    use super::WEBVIEW_BROWSER_ARGS;

    fn config() -> serde_json::Value {
        serde_json::from_str(include_str!("../tauri.conf.json")).expect("tauri.conf.json")
    }

    /// WebView2 refuses a second window whose arguments differ from the first one's.
    #[test]
    fn both_windows_start_the_webview_with_the_same_arguments() {
        let main = &config()["app"]["windows"][0]["additionalBrowserArgs"];
        assert_eq!(main.as_str(), Some(WEBVIEW_BROWSER_ARGS));
    }

    #[test]
    fn smartscreen_stays_on_and_a_content_security_policy_is_set() {
        assert!(!WEBVIEW_BROWSER_ARGS.contains("SmartScreen"));
        let csp = &config()["app"]["security"]["csp"];
        for directive in ["connect-src", "img-src", "media-src"] {
            let value = csp[directive].as_str().unwrap_or_default();
            assert!(value.contains("http:") && value.contains("https:"), "{directive}");
        }
        assert_eq!(csp["script-src"].as_str(), Some("'self'"));
    }
}
