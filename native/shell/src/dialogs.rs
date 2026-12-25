//! The system's dialogs, through `rfd`. Not through Tauri's dialog plugin: that one replaces the page's `confirm` with
//! one that answers later, and `if (confirm("Delete?"))` would then always delete.
use crate::bridge::{Failure, Outcome};
use rfd::{AsyncFileDialog, AsyncMessageDialog, MessageButtons, MessageDialogResult, MessageLevel};
use serde::Deserialize;
use serde_json::json;
use std::{
    collections::BTreeMap,
    future::Future,
    path::{Path, PathBuf},
};
use tauri::{AppHandle, Manager};

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Files {
    title: Option<String>,
    name: Option<String>,
    directory: Option<PathBuf>,
    types: BTreeMap<String, Vec<String>>,
    multiple: bool,
}

#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Message {
    pub text: String,
    pub title: Option<String>,
    pub kind: String,
    pub ok: Option<String>,
    pub cancel: Option<String>,
}

/// Opens a dialog on the main thread, where macOS wants it, and waits for the person.
async fn shown<F, W, T>(app: &AppHandle, open: F) -> Result<T, Failure>
where
    F: FnOnce(&AppHandle) -> W + Send + 'static,
    W: Future<Output = T> + Send + 'static,
    T: Send + 'static,
{
    let (tell, told) = tokio::sync::oneshot::channel();
    let handle = app.clone();
    app.run_on_main_thread(move || {
        let _ = tell.send(open(&handle));
    })?;
    Ok(told.await.map_err(|_| Failure::Failed("The dialog could not be opened".into()))?.await)
}

fn files(app: &AppHandle, given: Files) -> AsyncFileDialog {
    let mut dialog = AsyncFileDialog::new().set_can_create_directories(true);
    if let Some(window) = app.get_webview_window("main") {
        dialog = dialog.set_parent(&window);
    }
    if let Some(title) = given.title {
        dialog = dialog.set_title(title);
    }
    if let Some(name) = given.name {
        dialog = dialog.set_file_name(name);
    }
    if let Some(directory) = given.directory {
        dialog = dialog.set_directory(directory);
    }
    given.types.iter().fold(dialog, |dialog, (name, extensions)| dialog.add_filter(name, extensions))
}

/// A path as text. One that is not Unicode cannot be told to the app.
fn text(path: &Path) -> Result<String, Failure> {
    path.to_str().map(str::to_owned).ok_or_else(|| Failure::Failed("The name of the chosen file is not valid text".into()))
}

pub async fn open(app: &AppHandle, given: Files) -> Outcome {
    let chosen = if given.multiple {
        shown(app, |app| files(app, given).pick_files()).await?.unwrap_or_default()
    } else {
        shown(app, |app| files(app, given).pick_file()).await?.into_iter().collect()
    };
    Ok(json!(chosen.iter().map(|file| text(file.path())).collect::<Result<Vec<_>, _>>()?))
}

pub async fn folder(app: &AppHandle, given: Files) -> Outcome {
    let chosen = shown(app, |app| files(app, given).pick_folder()).await?;
    Ok(json!(chosen.iter().map(|folder| text(folder.path())).collect::<Result<Vec<_>, _>>()?))
}

pub async fn save(app: &AppHandle, given: Files) -> Outcome {
    let chosen = shown(app, |app| files(app, given).save_file()).await?;
    Ok(json!(chosen.map(|file| text(file.path())).transpose()?))
}

/// Whether the person agreed. Without `ok` there is one button, and nothing to agree to.
pub async fn message(app: &AppHandle, given: Message) -> Result<bool, Failure> {
    let answer = shown(app, move |app| {
        let level = match given.kind.as_str() {
            "error" => MessageLevel::Error,
            "warning" => MessageLevel::Warning,
            _ => MessageLevel::Info,
        };
        let buttons = match (given.ok, given.cancel) {
            (Some(ok), cancel) => MessageButtons::OkCancelCustom(ok, cancel.unwrap_or_else(|| "Cancel".into())),
            _ => MessageButtons::Ok,
        };
        let title = given.title.unwrap_or_else(|| app.package_info().name.clone());
        let mut dialog =
            AsyncMessageDialog::new().set_title(title).set_description(given.text).set_level(level).set_buttons(buttons.clone());
        if let Some(window) = app.get_webview_window("main") {
            dialog = dialog.set_parent(&window);
        }
        let shown = dialog.show();
        async move { (shown.await, buttons) }
    })
    .await?;
    Ok(is_agreed(&answer.0, &answer.1))
}

fn is_agreed(answer: &MessageDialogResult, buttons: &MessageButtons) -> bool {
    match (answer, buttons) {
        (MessageDialogResult::Ok | MessageDialogResult::Yes, _) => true,
        (MessageDialogResult::Custom(pressed), MessageButtons::OkCancelCustom(ok, _)) => pressed == ok,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_first_button_agrees() {
        let buttons = MessageButtons::OkCancelCustom("Delete".into(), "Keep".into());
        assert!(is_agreed(&MessageDialogResult::Custom("Delete".into()), &buttons));
        assert!(is_agreed(&MessageDialogResult::Ok, &buttons));
        assert!(!is_agreed(&MessageDialogResult::Custom("Keep".into()), &buttons));
        assert!(!is_agreed(&MessageDialogResult::Cancel, &buttons));
        assert!(!is_agreed(&MessageDialogResult::No, &buttons));
    }
}
