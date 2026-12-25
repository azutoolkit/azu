//! The desktop shell of a native Azu app.
//!
//! It starts the app, opens a window at `app://localhost/` and passes the window's requests to the app over a private
//! Unix socket. No network port is opened. An app's `main` is one line:
//!
//! ```ignore
//! fn main() { azu_shell::run(tauri::generate_context!()) }
//! ```
//!
//! What it runs is in `tauri.conf.json`, under `plugins.azu` (see [`settings::Settings`]).

mod assets;
mod backend;
mod bridge;
mod cookies;
mod dialogs;
mod failure;
mod features;
mod files;
mod instance;
mod keychain;
mod menu;
mod process;
mod settings;
mod streams;
mod updates;
mod window;

use std::sync::Arc;
use tauri::Manager;

type Problem = Box<dyn std::error::Error + Send + Sync>;

/// Runs the app until its window is closed.
pub fn run(context: tauri::Context) {
    let serving = Arc::new(window::Serving::default());
    let running = serving.clone();
    let mut builder = tauri::Builder::default();
    if updates::is_configured(context.config()) {
        builder = builder.plugin(tauri_plugin_updater::Builder::new().build());
    }
    let app = builder
        .on_menu_event(menu::clicked)
        .register_asynchronous_uri_scheme_protocol("app", window::protocol(serving.clone()))
        .manage(streams::Streams::default())
        .manage(serving.clone())
        .invoke_handler(tauri::generate_handler![
            streams::socket_open,
            streams::socket_text,
            streams::socket_bytes,
            streams::socket_close,
            streams::stream_open,
            streams::stream_close
        ])
        .setup(move |app| open(app, &serving).map_err(|problem| problem as Box<dyn std::error::Error>))
        .build(context)
        .expect("the desktop shell could not be built");
    app.run(move |_, event| {
        if let tauri::RunEvent::Exit = event {
            running.stop();
        }
    });
}

fn open(app: &mut tauri::App, serving: &Arc<window::Serving>) -> Result<(), Problem> {
    let settings = settings::Settings::read(app.config())?;
    let data = app.path().app_data_dir()?;
    files::private_dir(&data)?;
    let run = files::RunDir::new()?;
    let Some(instance) = instance::claim(&data, run.path(), app.handle())? else {
        // the app is open already, and its window has come to the front
        drop(run);
        std::process::exit(0);
    };
    let place = process::Place::find(&settings, app.path().resource_dir()?)?;
    let log = app.path().app_log_dir()?.join("app.log");
    bridge::listen(&run.path().join("bridge.sock"), app.handle().clone())?;
    serving.start(app.handle(), &settings, place, &data, run, instance, log)?;
    end_on_signals(app.handle().clone());
    window::open(app)
}

/// A session that ends, or Ctrl-C in `azu dev`, closes the app as its window would.
fn end_on_signals(app: tauri::AppHandle) {
    use tokio::signal::unix::{signal, SignalKind};
    for kind in [SignalKind::terminate(), SignalKind::interrupt(), SignalKind::hangup()] {
        let app = app.clone();
        tauri::async_runtime::spawn(async move {
            let Ok(mut signals) = signal(kind) else { return };
            signals.recv().await;
            app.exit(0);
        });
    }
}
