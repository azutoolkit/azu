use crate::backend::message;
use base64::{engine::general_purpose::STANDARD, Engine};
use hyper::{header, Response};
use sha2::{Digest, Sha256};
use std::{
    fs,
    path::{Path, PathBuf},
};

/// A user interface that was built to files.
pub struct Assets {
    root: PathBuf,
}

impl Assets {
    pub fn open(root: &Path) -> std::io::Result<Self> {
        Ok(Self { root: root.canonicalize()? })
    }

    /// `/bills` is `bills`, `bills.html` or `bills/index.html`, as static hosts read it; `404.html` otherwise.
    pub fn answer(&self, path: &str) -> Response<Vec<u8>> {
        let Ok(path) = percent_encoding::percent_decode_str(path).decode_utf8() else { return message(400, "Not an address.") };
        let name = path.trim_matches('/');
        let tries = if name.is_empty() {
            vec!["index.html".into()]
        } else {
            vec![name.into(), format!("{name}.html"), format!("{name}/index.html")]
        };
        match tries.iter().find_map(|name| self.file(name)) {
            Some(file) => page(200, &file),
            None => self.file("404.html").map_or_else(|| message(404, "There is no such page."), |file| page(404, &file)),
        }
    }

    /// The file *name* below the root, also after `..` and links are followed.
    fn file(&self, name: &str) -> Option<PathBuf> {
        let file = self.root.join(name).canonicalize().ok()?;
        (file.starts_with(&self.root) && file.is_file()).then_some(file)
    }
}

fn page(status: u16, file: &Path) -> Response<Vec<u8>> {
    let Ok(body) = fs::read(file) else { return message(500, "This file cannot be read.") };
    let kind = kind(file);
    let mut answer = Response::builder().status(status).header(header::CONTENT_TYPE, kind).header("x-content-type-options", "nosniff");
    if kind.starts_with("text/html") {
        answer = answer.header(header::CONTENT_SECURITY_POLICY, policy(&String::from_utf8_lossy(&body)));
    }
    answer.body(body).expect("fixed headers")
}

fn kind(file: &Path) -> &'static str {
    match file.extension().and_then(|end| end.to_str()).unwrap_or("") {
        "html" => "text/html; charset=utf-8",
        "js" | "mjs" => "text/javascript",
        "css" => "text/css",
        "json" | "map" => "application/json",
        "txt" => "text/plain; charset=utf-8",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "avif" => "image/avif",
        "ico" => "image/x-icon",
        "woff2" => "font/woff2",
        "woff" => "font/woff",
        "wasm" => "application/wasm",
        "pdf" => "application/pdf",
        "mp4" => "video/mp4",
        "mp3" => "audio/mpeg",
        _ => "application/octet-stream",
    }
}

/// Only scripts the page was built with may run inline: each is named by its hash.
fn policy(html: &str) -> String {
    let mut hashes = String::new();
    for part in html.split("<script").skip(1) {
        let Some((tag, rest)) = part.split_once('>') else { continue };
        if !tag.contains("src=") {
            let code = rest.split("</script>").next().unwrap_or("");
            hashes += &format!(" 'sha256-{}'", STANDARD.encode(Sha256::digest(code)));
        }
    }
    format!(
        "default-src 'self'; script-src 'self'{hashes}; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; \
             connect-src 'self' ipc: http://ipc.localhost; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn site() -> (tempfile::TempDir, Assets) {
        let home = tempfile::tempdir().unwrap();
        let root = home.path().join("ui");
        fs::create_dir_all(root.join("docs")).unwrap();
        fs::write(home.path().join("secret.txt"), "secret").unwrap();
        for (name, text) in [
            ("index.html", "home"),
            ("bills.html", "<script>go()</script>"),
            ("docs/index.html", "docs"),
            ("a b.js", "1"),
            ("404.html", "none"),
        ] {
            fs::write(root.join(name), text).unwrap();
        }
        std::os::unix::fs::symlink(home.path().join("secret.txt"), root.join("link.txt")).unwrap();
        let assets = Assets::open(&root).unwrap();
        (home, assets)
    }

    #[test]
    fn pages_are_found_as_static_hosts_find_them() {
        let (_home, assets) = site();
        for (path, status, body) in [("/", 200, "home"), ("/docs/", 200, "docs"), ("/a%20b.js", 200, "1"), ("/nothing", 404, "none")] {
            let answer = assets.answer(path);
            assert_eq!((answer.status().as_u16(), answer.body().as_slice()), (status, body.as_bytes()), "{path}");
        }
    }

    #[test]
    fn nothing_outside_the_folder_is_served() {
        let (_home, assets) = site();
        for path in ["/../secret.txt", "/%2e%2e/secret.txt", "/docs/../../secret.txt", "/link.txt", "/%2fetc/passwd", "//etc/passwd"] {
            assert_eq!(assets.answer(path).status(), 404, "{path}");
        }
        assert_eq!(assets.answer("/%ff").status(), 400);
    }

    #[test]
    fn only_built_scripts_run_inline() {
        let (_home, assets) = site();
        let answer = assets.answer("/bills");
        let policy = answer.headers()["content-security-policy"].to_str().unwrap();
        assert!(policy.contains(&format!("'sha256-{}'", STANDARD.encode(Sha256::digest("go()")))), "{policy}");
        assert!(!policy.split("style-src").next().unwrap().contains("unsafe-inline"));
    }
}
