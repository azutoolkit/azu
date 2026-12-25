use crate::backend::escape;
use hyper::{header, Response};
use std::{fs, path::Path};

/// The page for an app that did not start or has stopped: what happened, where its log is and how it ends.
pub fn page(name: &str, happened: &str, log: &Path) -> Response<Vec<u8>> {
    let lines = tail(&fs::read(log).unwrap_or_default());
    let (name, happened, file, lines) = (escape(name), escape(happened), escape(&log.display().to_string()), escape(&lines));
    let page = format!(
        "<!doctype html><html lang=en><meta charset=utf-8><title>{name}</title><style>\
         :root{{color-scheme:light dark}}body{{font:16px/1.5 system-ui;max-width:44rem;margin:12vh auto;padding:0 2rem}}\
         pre{{font-size:13px;overflow:auto;max-height:40vh;padding:1rem;border:1px solid #8886;border-radius:8px}}</style>\
         <h1>{name} is not running</h1><p>{happened} Close this window and open {name} again.</p>\
         <p>If it happens again, this file says more: <code>{file}</code></p><pre>{lines}</pre>"
    );
    Response::builder()
        .status(503)
        .header(header::CONTENT_TYPE, "text/html; charset=utf-8")
        .header(header::CACHE_CONTROL, "no-store")
        .header(header::CONTENT_SECURITY_POLICY, "default-src 'none'; style-src 'unsafe-inline'")
        .body(page.into_bytes())
        .expect("fixed headers")
}

fn tail(log: &[u8]) -> String {
    let end = String::from_utf8_lossy(&log[log.len().saturating_sub(8192)..]).to_string();
    let lines: Vec<_> = end.lines().collect();
    lines[lines.len().saturating_sub(15)..].join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn it_shows_the_end_of_the_log_as_text() {
        let home = tempfile::tempdir().unwrap();
        let log = home.path().join("app.log");
        fs::write(&log, (0..40).map(|n| format!("line {n}\n")).collect::<String>() + "<script>x</script>").unwrap();
        let body = String::from_utf8(page("Notes", "It ended.", &log).into_body()).unwrap();
        assert!(body.contains("line 39") && !body.contains("line 9\n") && body.contains("&lt;script&gt;") && !body.contains("<script>"));
    }
}
