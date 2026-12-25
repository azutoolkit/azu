//! What the app may ask of the shell, by name. `src/azu/native/` has the other half of each.
use crate::{
    backend::PAGE,
    bridge::{Events, Failure, Outcome},
    dialogs, keychain, menu, updates,
};
use serde::{de::DeserializeOwned, Deserialize};
use serde_json::{json, Value};
use tauri::{AppHandle, Manager, Url, WebviewWindow};
use tauri_plugin_global_shortcut::{Builder, GlobalShortcutExt, ShortcutState};

pub async fn answer(app: AppHandle, call: String, with: Value) -> Outcome {
    match call.as_str() {
        "app.info" => {
            let package = app.package_info();
            Ok(json!({ "name": package.name, "version": package.version.to_string(), "platform": std::env::consts::OS }))
        }
        "app.quit" => {
            app.exit(0);
            Ok(Value::Null)
        }
        "app.restart" => {
            app.request_restart();
            Ok(Value::Null)
        }
        "dialog.open" => dialogs::open(&app, read(with)?).await,
        "dialog.folder" => dialogs::folder(&app, read(with)?).await,
        "dialog.save" => dialogs::save(&app, read(with)?).await,
        "dialog.message" => dialogs::message(&app, read(with)?).await.map(Value::Bool),
        "notify" => blocking(move || notify(&app, read(with)?)).await,
        "menu.set" => menu::set(&app, read(with)?),
        "tray.set" => blocking(move || menu::set_tray(&app, read(with)?)).await,
        "tray.remove" => menu::remove_tray(&app),
        "window.show" => window(&app).and_then(|window| show(&window)),
        "window.hide" => done(window(&app)?.hide()),
        "window.title" => done(window(&app)?.set_title(&read::<Title>(with)?.title)),
        "window.visit" => visit(&window(&app)?, &read::<Page>(with)?.path),
        "shortcut.set" => blocking(move || set_shortcut(&app, read::<Keys>(with)?.keys)).await,
        "shortcut.remove" => blocking(move || remove_shortcut(&app, &read::<Keys>(with)?.keys)).await,
        "keychain.get" | "keychain.set" | "keychain.delete" => blocking(move || secret(&app, &call, read(with)?)).await,
        "update.check" => updates::check(&app).await,
        "update.install" => updates::install(&app).await,
        _ => Err(Failure::Unsupported(format!("This desktop shell does not know {call}"))),
    }
}

#[derive(Deserialize)]
struct Title {
    title: String,
}

#[derive(Deserialize)]
struct Page {
    path: String,
}

#[derive(Deserialize)]
struct Keys {
    keys: String,
}

#[derive(Deserialize)]
struct Notice {
    title: String,
    body: Option<String>,
}

#[derive(Deserialize)]
struct Secret {
    name: String,
    #[serde(default)]
    value: String,
}

fn read<T: DeserializeOwned>(with: Value) -> Result<T, Failure> {
    // the error may quote what was given, which can be a secret
    serde_json::from_value(with).map_err(|_| Failure::Failed("The call's arguments are not what this desktop shell expects".into()))
}

/// For what waits for another program, such as the keychain asking for a password.
async fn blocking(work: impl FnOnce() -> Outcome + Send + 'static) -> Outcome {
    tauri::async_runtime::spawn_blocking(work).await.unwrap_or_else(|_| Err(Failure::Failed("The desktop shell could not do this".into())))
}

fn done(result: tauri::Result<()>) -> Outcome {
    Ok(result.map(|_| Value::Null)?)
}

fn window(app: &AppHandle) -> Result<WebviewWindow, Failure> {
    app.get_webview_window("main").ok_or_else(|| Failure::Failed("The window is not open".into()))
}

pub fn show(window: &WebviewWindow) -> Outcome {
    window.unminimize()?;
    window.show()?;
    done(window.set_focus())
}

fn visit(window: &WebviewWindow, path: &str) -> Outcome {
    window.navigate(page(path)?)?;
    show(window)
}

/// The address of a page of the app. A path that leads anywhere else is refused.
fn page(path: &str) -> Result<Url, Failure> {
    let home = Url::parse(PAGE).expect("a fixed address");
    match home.join(path) {
        Ok(url) if path.starts_with('/') && url.scheme() == home.scheme() && url.host() == home.host() && url.port().is_none() => Ok(url),
        _ => Err(Failure::Failed(format!("{path} is not a page of the app"))),
    }
}

/// Not through Tauri's plugin, which would also replace the page's `Notification`.
fn notify(app: &AppHandle, notice: Notice) -> Outcome {
    #[cfg(target_os = "macos")]
    let _ = notify_rust::set_application(&app.config().identifier); // fails when it is set already
    let mut notification = notify_rust::Notification::new();
    notification.appname(&app.package_info().name).summary(&notice.title);
    if let Some(body) = &notice.body {
        notification.body(&if takes_markup() { crate::backend::escape(body) } else { body.clone() });
    }
    notification.show().map_err(|error| Failure::Failed(format!("The notification could not be shown: {error}")))?;
    Ok(Value::Null)
}

/// Linux desktops may read a notification's text as markup. The app gave plain text.
fn takes_markup() -> bool {
    #[cfg(target_os = "linux")]
    return notify_rust::get_capabilities().is_ok_and(|able| able.iter().any(|name| name == "body-markup"));
    #[cfg(not(target_os = "linux"))]
    false
}

fn set_shortcut(app: &AppHandle, keys: String) -> Outcome {
    if cfg!(target_os = "linux") && std::env::var_os("WAYLAND_DISPLAY").is_some() {
        return Err(Failure::Unsupported("Wayland gives no program keys that work in others".into()));
    }
    let failed = |error: &dyn std::fmt::Display| Failure::Failed(format!("The shortcut {keys} could not be set: {error}"));
    // only once it is needed: without an X server it does not start, and the app should
    if app.try_state::<tauri_plugin_global_shortcut::GlobalShortcut<tauri::Wry>>().is_none() {
        app.plugin(Builder::new().build()).map_err(|error| failed(&error))?;
    }
    if app.global_shortcut().is_registered(keys.as_str()) {
        return Ok(Value::Null);
    }
    let name = keys.clone();
    app.global_shortcut()
        .on_shortcut(keys.as_str(), move |app, _, event| {
            if event.state == ShortcutState::Pressed {
                app.state::<Events>().tell("shortcut", json!({ "keys": name }));
            }
        })
        .map_err(|error| failed(&error))?;
    Ok(Value::Null)
}

fn remove_shortcut(app: &AppHandle, keys: &str) -> Outcome {
    if app.try_state::<tauri_plugin_global_shortcut::GlobalShortcut<tauri::Wry>>().is_some() && app.global_shortcut().is_registered(keys) {
        app.global_shortcut().unregister(keys).map_err(|error| Failure::Failed(format!("{keys} could not be released: {error}")))?;
    }
    Ok(Value::Null)
}

fn secret(app: &AppHandle, call: &str, given: Secret) -> Outcome {
    let service = &app.config().identifier;
    match call {
        "keychain.get" => keychain::get(service, &given.name),
        "keychain.set" => keychain::set(service, &given.name, &given.value),
        _ => keychain::delete(service, &given.name),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_apps_pages_can_be_visited() {
        assert_eq!(page("/notes/new?from=menu#top").unwrap().as_str(), "app://localhost/notes/new?from=menu#top");
        for path in ["//example.com/", "https://example.com/", "notes", "", "/\\example.com", "javascript:alert(1)"] {
            assert!(page(path).is_err() || page(path).unwrap().host_str() == Some("localhost"), "{path}");
        }
        assert!(page("//example.com/").is_err());
        assert!(page("javascript:alert(1)").is_err());
    }

    #[test]
    fn a_wrong_call_does_not_quote_what_was_given() {
        let Err(Failure::Failed(message)) = read::<Secret>(json!({ "name": 5, "value": "hunter2" })) else { panic!() };
        assert!(!message.contains("hunter2"));
    }
}
