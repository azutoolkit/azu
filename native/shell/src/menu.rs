//! The app's menu and its tray icon. What a click does is told to the app, except for the entries every program has.
use crate::bridge::{Events, Failure, Outcome};
use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{
    menu::{CheckMenuItemBuilder, IsMenuItem, Menu, MenuEvent, MenuItemBuilder, MenuItemKind, PredefinedMenuItem, Submenu},
    tray::TrayIconBuilder,
    AppHandle, Manager,
};

const TRAY: &str = "main";

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Item {
    id: String,
    text: String,
    keys: Option<String>,
    enabled: bool,
    checked: Option<bool>,
    items: Option<Vec<Item>>,
    role: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Entries {
    tooltip: Option<String>,
    items: Vec<Item>,
}

/// *area* is `menu` or `tray`: a click is an event of that name.
fn build(app: &AppHandle, area: &str, item: &Item) -> tauri::Result<Option<MenuItemKind<tauri::Wry>>> {
    if let Some(role) = &item.role {
        return standard(app, role);
    }
    if let Some(items) = &item.items {
        let menu = Submenu::new(app, &item.text, item.enabled)?;
        for entry in items {
            if let Some(entry) = build(app, area, entry)? {
                menu.append(&entry)?;
            }
        }
        return Ok(Some(menu.kind()));
    }
    let id = format!("{area}:{}", item.id);
    if let Some(checked) = item.checked {
        let mut entry = CheckMenuItemBuilder::with_id(id, &item.text).enabled(item.enabled).checked(checked);
        if let Some(keys) = &item.keys {
            entry = entry.accelerator(keys);
        }
        return Ok(Some(entry.build(app)?.kind()));
    }
    let mut entry = MenuItemBuilder::with_id(id, &item.text).enabled(item.enabled);
    if let Some(keys) = &item.keys {
        entry = entry.accelerator(keys);
    }
    Ok(Some(entry.build(app)?.kind()))
}

/// macOS has these entries, with their names in the person's language and their keys.
#[cfg(target_os = "macos")]
fn standard(app: &AppHandle, role: &str) -> tauri::Result<Option<MenuItemKind<tauri::Wry>>> {
    let entry = match role {
        "separator" => PredefinedMenuItem::separator(app)?,
        "about" => PredefinedMenuItem::about(app, None, None)?,
        "quit" => PredefinedMenuItem::quit(app, None)?,
        "undo" => PredefinedMenuItem::undo(app, None)?,
        "redo" => PredefinedMenuItem::redo(app, None)?,
        "cut" => PredefinedMenuItem::cut(app, None)?,
        "copy" => PredefinedMenuItem::copy(app, None)?,
        "paste" => PredefinedMenuItem::paste(app, None)?,
        "select_all" => PredefinedMenuItem::select_all(app, None)?,
        "minimize" => PredefinedMenuItem::minimize(app, None)?,
        "maximize" => PredefinedMenuItem::maximize(app, None)?,
        "fullscreen" => PredefinedMenuItem::fullscreen(app, None)?,
        "hide" => PredefinedMenuItem::hide(app, None)?,
        "hide_others" => PredefinedMenuItem::hide_others(app, None)?,
        "show_all" => PredefinedMenuItem::show_all(app, None)?,
        "close_window" => PredefinedMenuItem::close_window(app, None)?,
        _ => return Ok(None),
    };
    Ok(Some(entry.kind()))
}

/// Linux has a separator and little else, so the shell does the rest. The keys of the editing entries are not in the
/// menu: the menu would take Ctrl+C from a terminal in the page, and the page has them anyway.
#[cfg(not(target_os = "macos"))]
fn standard(app: &AppHandle, role: &str) -> tauri::Result<Option<MenuItemKind<tauri::Wry>>> {
    let text = match role {
        "separator" => return Ok(Some(PredefinedMenuItem::separator(app)?.kind())),
        "about" => "About",
        "quit" => "Quit",
        "undo" => "Undo",
        "redo" => "Redo",
        "cut" => "Cut",
        "copy" => "Copy",
        "paste" => "Paste",
        "select_all" => "Select All",
        "minimize" => "Minimize",
        "maximize" => "Maximize",
        "fullscreen" => "Full Screen",
        "hide" => "Hide",
        "close_window" => "Close Window",
        _ => return Ok(None), // macOS alone hides other programs
    };
    let entry = MenuItemBuilder::with_id(format!("role:{role}"), text);
    let entry = if role == "quit" { entry.accelerator("Ctrl+Q") } else { entry };
    Ok(Some(entry.build(app)?.kind()))
}

fn menu(app: &AppHandle, area: &str, items: &[Item]) -> tauri::Result<Menu<tauri::Wry>> {
    let built = items.iter().filter_map(|item| build(app, area, item).transpose()).collect::<tauri::Result<Vec<_>>>()?;
    Menu::with_items(app, &built.iter().map(|item| item as &dyn IsMenuItem<_>).collect::<Vec<_>>())
}

pub fn set(app: &AppHandle, given: Entries) -> Outcome {
    app.set_menu(menu(app, "menu", &given.items)?)?;
    Ok(Value::Null)
}

pub fn set_tray(app: &AppHandle, given: Entries) -> Outcome {
    let menu = menu(app, "tray", &given.items)?;
    if let Some(tray) = app.tray_by_id(TRAY) {
        tray.set_menu(Some(menu))?;
        tray.set_tooltip(given.tooltip)?;
        return Ok(Value::Null);
    }
    let icon = app.default_window_icon().cloned().ok_or_else(|| Failure::Failed("The app has no icon for the tray".into()))?;
    let mut tray = TrayIconBuilder::with_id(TRAY).icon(icon).menu(&menu);
    if let Some(tooltip) = given.tooltip {
        tray = tray.tooltip(tooltip);
    }
    tray.build(app)?;
    Ok(Value::Null)
}

pub fn remove_tray(app: &AppHandle) -> Outcome {
    app.remove_tray_by_id(TRAY);
    Ok(Value::Null)
}

/// A click, in the menu or the tray.
pub fn clicked(app: &AppHandle, event: MenuEvent) {
    match event.id().as_ref().split_once(':') {
        Some(("role", role)) => act(app, role),
        Some((area, id)) => app.state::<Events>().tell(area, json!({ "id": id })),
        None => {}
    }
}

#[cfg(target_os = "macos")]
fn act(_: &AppHandle, _: &str) {}

#[cfg(not(target_os = "macos"))]
fn act(app: &AppHandle, role: &str) {
    let Some(window) = app.get_webview_window("main") else { return };
    let done = match role {
        "quit" => {
            app.exit(0);
            Ok(())
        }
        "close_window" => window.close(),
        "minimize" => window.minimize(),
        "hide" => window.hide(),
        "maximize" => window.is_maximized().and_then(|is| if is { window.unmaximize() } else { window.maximize() }),
        "fullscreen" => window.is_fullscreen().and_then(|is| window.set_fullscreen(!is)),
        "about" => {
            let (app, package) = (app.clone(), app.package_info().clone());
            let text = format!("{} {}", package.name, package.version);
            tauri::async_runtime::spawn(async move {
                crate::dialogs::message(&app, crate::dialogs::Message { text, ..Default::default() }).await
            });
            Ok(())
        }
        _ => edit(&window, role),
    };
    if let Err(error) = done {
        eprintln!("[shell] {role} did not work: {error}");
    }
}

#[cfg(target_os = "linux")]
fn edit(window: &tauri::WebviewWindow, role: &str) -> tauri::Result<()> {
    use webkit2gtk::WebViewExt;
    let command = match role {
        "undo" => "Undo",
        "redo" => "Redo",
        "cut" => "Cut",
        "copy" => "Copy",
        "paste" => "Paste",
        "select_all" => "SelectAll",
        _ => return Ok(()),
    };
    window.with_webview(move |webview| webview.inner().execute_editing_command(command))
}
