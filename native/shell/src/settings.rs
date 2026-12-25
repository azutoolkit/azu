use serde::Deserialize;

/// `plugins.azu` of `tauri.conf.json`.
#[derive(Clone, Debug, Default, Deserialize, PartialEq)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Settings {
    /// The app's program, as it is named in `bundle.externalBin`.
    pub server: String,
    /// The arguments it is started with.
    #[serde(default)]
    pub arguments: Vec<String>,
    /// A folder of the bundle's resources with a user interface built to files. Without it every request goes to the
    /// app, as Inertia and Jinja pages need.
    #[serde(default)]
    pub assets: Option<String>,
    /// With `assets`: the paths that go to the app, such as `/v1/`.
    #[serde(default)]
    pub forward: Vec<String>,
}

impl Settings {
    pub fn read(config: &tauri::Config) -> Result<Self, String> {
        if !config.app.with_global_tauri {
            return Err("tauri.conf.json: app.withGlobalTauri must be true, the page's sockets need it".into());
        }
        let given = config.plugins.0.get("azu").ok_or("tauri.conf.json: plugins.azu is missing")?;
        Self::parse(given.clone())
    }

    fn parse(given: serde_json::Value) -> Result<Self, String> {
        let settings: Self = serde_json::from_value(given).map_err(|error| format!("tauri.conf.json: plugins.azu: {error}"))?;
        if settings.server.is_empty() || settings.server.contains('/') {
            return Err("tauri.conf.json: plugins.azu.server is the name of a program, not a path".into());
        }
        if settings.assets.is_some() == settings.forward.is_empty() {
            return Err("tauri.conf.json: plugins.azu needs both assets and forward, or neither".into());
        }
        if settings.forward.iter().any(|prefix| !prefix.starts_with('/')) {
            return Err("tauri.conf.json: plugins.azu.forward has paths, which start with /".into());
        }
        Ok(settings)
    }

    /// Whether the app answers *path*, and not a built file.
    pub fn is_forwarded(&self, path: &str) -> bool {
        self.assets.is_none() || self.forward.iter().any(|prefix| path.starts_with(prefix.as_str()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn everything_goes_to_the_app_without_built_files() {
        let settings = Settings::parse(json!({ "server": "notes" })).unwrap();
        assert!(settings.is_forwarded("/posts/1"));
    }

    #[test]
    fn only_the_prefixes_go_to_the_app_beside_built_files() {
        let settings = Settings::parse(json!({ "server": "ledger", "assets": "ui", "forward": ["/v1/"] })).unwrap();
        assert!(settings.is_forwarded("/v1/bills"));
        assert!(!settings.is_forwarded("/v1x"));
        assert!(!settings.is_forwarded("/"));
    }

    #[test]
    fn wrong_settings_are_named() {
        for (given, word) in [
            (json!({}), "server"),
            (json!({ "server": "../x" }), "path"),
            (json!({ "server": "x", "assets": "ui" }), "forward"),
            (json!({ "server": "x", "forward": ["/v1"] }), "assets"),
            (json!({ "server": "x", "assets": "ui", "forward": ["v1"] }), "start with /"),
            (json!({ "server": "x", "asset": "ui" }), "unknown field"),
        ] {
            let error = Settings::parse(given).unwrap_err();
            assert!(error.contains(word), "{error}");
        }
    }
}
