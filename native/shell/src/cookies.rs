use crate::files;
use cookie_store::CookieStore;
use hyper::{header::SET_COOKIE, HeaderMap};
use std::{
    fs,
    io::BufReader,
    path::{Path, PathBuf},
    sync::Mutex,
};
use url::Url;

/// The app's cookies. A webview keeps none for a private address, so the shell does, in a file of its own; the page
/// never sees them. They last until the app lets them expire: closing a window does not sign a person out.
pub struct Jar {
    file: PathBuf,
    store: Mutex<CookieStore>,
}

/// The page's address as a cookie sees it. `https`, so that `Secure` cookies are kept: nothing leaves the computer.
fn site(path: &str) -> Url {
    let mut url = Url::parse("https://localhost/").expect("a fixed address");
    url.set_path(path.split('?').next().unwrap_or("/"));
    url
}

impl Jar {
    pub fn open(file: PathBuf) -> Self {
        let store = fs::File::open(&file).ok().and_then(|io| cookie_store::serde::json::load_all(BufReader::new(io)).ok());
        Self { file, store: Mutex::new(store.unwrap_or_default()) }
    }

    /// The `Cookie` header for a request to *path*.
    pub fn header(&self, path: &str) -> Option<String> {
        let store = self.store.lock().unwrap();
        let pairs: Vec<_> = store.get_request_values(&site(path)).map(|(name, value)| format!("{name}={value}")).collect();
        (!pairs.is_empty()).then(|| pairs.join("; "))
    }

    /// Keeps what an answer from *path* sets.
    pub fn take(&self, path: &str, headers: &HeaderMap) {
        let set: Vec<_> = headers.get_all(SET_COOKIE).iter().filter_map(|value| value.to_str().ok()).collect();
        if set.is_empty() {
            return;
        }
        let mut store = self.store.lock().unwrap();
        for cookie in set {
            let _ = store.parse(cookie, &site(path));
        }
        if let Err(error) = save(&store, &self.file) {
            eprintln!("[shell] the cookies could not be saved: {error}");
        }
    }
}

fn save(store: &CookieStore, file: &Path) -> Result<(), crate::Problem> {
    let mut bytes = Vec::new();
    cookie_store::serde::json::save_incl_expired_and_nonpersistent(store, &mut bytes).map_err(|error| error.to_string())?;
    Ok(files::write_private(file, &bytes)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn answer(cookies: &[&str]) -> HeaderMap {
        let mut headers = HeaderMap::new();
        cookies.iter().for_each(|cookie| {
            headers.append(SET_COOKIE, cookie.parse().unwrap());
        });
        headers
    }

    #[test]
    fn a_session_outlives_the_window_and_ends_when_the_app_says_so() {
        let home = tempfile::tempdir().unwrap();
        let file = home.path().join("cookies.json");
        Jar::open(file.clone())
            .take("/login", &answer(&["session=abc; Path=/; HttpOnly; Secure; SameSite=Strict", "short=1; Path=/; Max-Age=0"]));

        let jar = Jar::open(file.clone());
        assert_eq!(jar.header("/posts?page=2").as_deref(), Some("session=abc"));
        jar.take("/logout", &answer(&["session=; Path=/; Max-Age=0"]));
        assert_eq!(Jar::open(file).header("/"), None);
    }

    #[test]
    fn a_cookie_goes_only_to_its_path() {
        let home = tempfile::tempdir().unwrap();
        let jar = Jar::open(home.path().join("cookies.json"));
        jar.take("/admin/x", &answer(&["a=1; Path=/admin", "b=2; Path=/; Domain=example.com"]));
        assert_eq!(jar.header("/admin/users").as_deref(), Some("a=1"));
        assert_eq!(jar.header("/"), None);
    }

    #[test]
    fn a_broken_file_starts_empty() {
        let home = tempfile::tempdir().unwrap();
        let file = home.path().join("cookies.json");
        fs::write(&file, "{oops").unwrap();
        assert_eq!(Jar::open(file).header("/"), None);
    }
}
