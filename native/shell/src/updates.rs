//! Newer versions of the app. Tauri's updater installs one only with a valid signature of the key in `tauri.conf.json`.
use crate::bridge::{Events, Failure, Outcome};
use serde_json::{json, Value};
use tauri::{AppHandle, Manager};
use tauri_plugin_updater::{Update, UpdaterExt};

pub fn is_configured(config: &tauri::Config) -> bool {
    config.plugins.0.contains_key("updater")
}

async fn newest(app: &AppHandle) -> Result<Option<Update>, Failure> {
    if !is_configured(app.config()) {
        return Err(Failure::Unsupported("This app was built without an updater: tauri.conf.json has no plugins.updater".into()));
    }
    let failed = |error| Failure::Failed(format!("The update could not be read: {error}"));
    app.updater().map_err(failed)?.check().await.map_err(failed)
}

pub async fn check(app: &AppHandle) -> Outcome {
    Ok(newest(app).await?.map_or(Value::Null, |update| json!({ "version": update.version, "notes": update.body })))
}

pub async fn install(app: &AppHandle) -> Outcome {
    let update = newest(app).await?.ok_or_else(|| Failure::Failed("There is no newer version".into()))?;
    let (mut got, mut told) = (0, None);
    let events = app.state::<Events>();
    let progress = |size: usize, total: Option<u64>| {
        got += size as u64;
        let percent = total.filter(|total| *total > 0).map(|total| (got * 100 / total).min(100));
        if percent != told {
            told = percent;
            events.tell("update", json!({ "percent": percent }));
        }
    };
    update
        .download_and_install(progress, || {})
        .await
        .map(|_| Value::Null)
        .map_err(|error| Failure::Failed(format!("The update was not installed: {error}")))
}
