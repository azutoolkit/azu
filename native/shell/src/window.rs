use crate::{
    assets::Assets,
    backend::{message, Backend, PAGE},
    cookies::Jar,
    dialogs, failure,
    files::RunDir,
    instance::Instance,
    process,
    settings::Settings,
    streams::Streams,
    Problem,
};
use hyper::{header, Request, Response};
use std::{
    path::{Path, PathBuf},
    process::Child,
    sync::{Arc, Mutex, OnceLock},
    time::Duration,
};
use tauri::{
    utils::config::WebviewUrl,
    webview::{DownloadEvent, NewWindowResponse, PageLoadEvent},
    AppHandle, Manager, UriSchemeContext, UriSchemeResponder, Url, WebviewWindowBuilder, Wry,
};
use tokio::{net::UnixStream, sync::watch};

/// The page script, built from `js/azu-native.js`.
const PAGE_SCRIPT: &str = include_str!("../page/azu_native.js");

#[derive(Clone, Debug, PartialEq)]
enum State {
    Starting,
    Ready,
    Failed(String),
}

/// The running app and what answers the window's requests.
pub struct Serving {
    state: watch::Sender<State>,
    parts: OnceLock<Parts>,
    child: Mutex<Option<Child>>,
    held: Mutex<Option<(RunDir, Instance)>>,
}

struct Parts {
    name: String,
    settings: Settings,
    backend: Arc<Backend>,
    assets: Option<Assets>,
    log: PathBuf,
}

impl Default for Serving {
    fn default() -> Self {
        Self { state: watch::Sender::new(State::Starting), parts: OnceLock::new(), child: Mutex::default(), held: Mutex::default() }
    }
}

impl Serving {
    #[allow(clippy::too_many_arguments)] // called once, from `open`
    pub fn start(
        self: &Arc<Self>,
        app: &AppHandle,
        settings: &Settings,
        place: process::Place,
        data: &Path,
        run: RunDir,
        instance: Instance,
        log: PathBuf,
    ) -> Result<(), Problem> {
        let (socket, bridge) = (run.path().join("app.sock"), run.path().join("bridge.sock"));
        let assets = place.assets.as_deref().map(Assets::open).transpose()?;
        let addresses = process::Addresses { socket: &socket, bridge: &bridge, data };
        let started = process::start(&place, settings, &addresses, &log);
        let backend = Arc::new(Backend { socket: socket.clone(), jar: Jar::open(data.join("cookies.json")) });
        let name = app.package_info().name.clone();
        let _ = self.parts.set(Parts { name, settings: settings.clone(), backend, assets, log });
        *self.held.lock().unwrap() = Some((run, instance));
        match started {
            Ok(child) => *self.child.lock().unwrap() = Some(child),
            Err(error) => {
                self.state.send_replace(State::Failed(format!("Its program could not be started ({error}).")));
                return Ok(());
            }
        }
        let (serving, app) = (self.clone(), app.clone());
        tauri::async_runtime::spawn(async move { serving.watch(app, socket).await });
        Ok(())
    }

    /// Says when the app is ready, and when it has ended.
    async fn watch(&self, app: AppHandle, socket: PathBuf) {
        loop {
            let ended = match self.child.lock().unwrap().as_mut() {
                Some(child) => child.try_wait().ok().flatten(),
                None => return, // stopped by the shell
            };
            if let Some(status) = ended {
                eprintln!("[shell] the app ended: {status}");
                let was_ready = *self.state.borrow() == State::Ready;
                self.state.send_replace(State::Failed(if was_ready { "It has stopped." } else { "It could not start." }.into()));
                if let (true, Some(window), Ok(home)) = (was_ready, app.get_webview_window("main"), Url::parse(PAGE)) {
                    let _ = window.navigate(home);
                }
                return;
            }
            if *self.state.borrow() == State::Starting && UnixStream::connect(&socket).await.is_ok() {
                self.state.send_replace(State::Ready);
            }
            let starting = *self.state.borrow() == State::Starting;
            tokio::time::sleep(Duration::from_millis(if starting { 15 } else { 250 })).await;
        }
    }

    pub async fn backend(&self) -> Result<Arc<Backend>, String> {
        self.ready().await.map(|parts| parts.backend.clone()).map_err(|(_, happened)| happened)
    }

    /// Waits until the app has started or failed.
    async fn ready(&self) -> Result<&Parts, (Option<&Parts>, String)> {
        let state = self.state.subscribe().wait_for(|state| *state != State::Starting).await.map(|state| state.clone());
        match (state, self.parts.get()) {
            (Ok(State::Ready), Some(parts)) => Ok(parts),
            (Ok(State::Failed(happened)), parts) => Err((parts, happened)),
            (_, parts) => Err((parts, "It has stopped.".into())),
        }
    }

    async fn answer(&self, request: Request<Vec<u8>>) -> Response<Vec<u8>> {
        let path = request.uri().path().to_string();
        if is_foreign(&request) {
            return message(403, "Only the app's own pages may ask.");
        }
        match self.ready().await {
            Ok(parts) => match parts.assets.as_ref().filter(|_| !parts.settings.is_forwarded(&path)) {
                Some(assets) => assets.answer(&path),
                None => parts.backend.answer(request).await.unwrap_or_else(|error| {
                    eprintln!("[shell] {path}: {error}");
                    message(502, "The app did not answer.")
                }),
            },
            Err((Some(parts), happened)) => failure::page(&parts.name, &happened, &parts.log),
            Err((None, happened)) => message(503, &happened),
        }
    }

    pub fn stop(&self) {
        let child = self.child.lock().unwrap().take();
        if let Some(mut child) = child {
            process::stop(&mut child);
        }
        self.held.lock().unwrap().take();
    }
}

type Protocol = Box<dyn Fn(UriSchemeContext<'_, Wry>, Request<Vec<u8>>, UriSchemeResponder) + Send + Sync>;

/// Answers the requests of the window.
pub fn protocol(serving: Arc<Serving>) -> Protocol {
    Box::new(move |context, mut request, responder| {
        // WebKit names no page a request to a private address comes from, and an app goes back to it after a refused form
        if !request.headers().contains_key(header::REFERER) {
            let page = context.app_handle().get_webview_window(context.webview_label()).and_then(|window| window.url().ok());
            if let Some(page) = page.and_then(|mut url| {
                url.set_fragment(None);
                url.as_str().parse().ok()
            }) {
                request.headers_mut().insert(header::REFERER, page);
            }
        }
        let (serving, app) = (serving.clone(), context.app_handle().clone());
        tauri::async_runtime::spawn(async move {
            responder.respond(match request.uri().path() {
                path @ ("/_azu/alert" | "/_azu/confirm") if !is_foreign(&request) => {
                    ask(&app, path == "/_azu/confirm", request.body()).await
                }
                _ => serving.answer(request).await,
            })
        });
    })
}

/// Whether a frame of another site asks. It must not act as the page.
fn is_foreign(request: &Request<Vec<u8>>) -> bool {
    request.headers().get(header::ORIGIN).is_some_and(|origin| origin != PAGE && origin != "null")
}

/// `alert` and `confirm` of a page on macOS, where a webview leaves them to its program (see `js/azu-native.js`).
async fn ask(app: &AppHandle, is_question: bool, text: &[u8]) -> Response<Vec<u8>> {
    let button = |text: &str| is_question.then(|| text.to_owned());
    let text = String::from_utf8_lossy(text).into_owned();
    let asked = dialogs::Message { text, ok: button("OK"), cancel: button("Cancel"), ..Default::default() };
    let is_agreed = dialogs::message(app, asked).await.unwrap_or(false);
    message(200, if is_agreed { "true" } else { "false" })
}

/// Opens the first window of `tauri.conf.json` at the app's home page.
pub fn open(app: &tauri::App) -> Result<(), Problem> {
    let mut config = app.config().app.windows.first().cloned().unwrap_or_default();
    config.label = "main".into();
    config.url = WebviewUrl::CustomProtocol(Url::parse(&format!("{PAGE}/"))?);
    let downloads = app.path().download_dir().ok();
    WebviewWindowBuilder::from_config(app, &config)?
        .initialization_script(PAGE_SCRIPT)
        .on_navigation(|url| {
            let ours = is_ours(url);
            if !ours {
                open_outside(url)
            }
            ours
        })
        .on_new_window(|url, _| {
            open_outside(&url);
            NewWindowResponse::Deny
        })
        .on_page_load(|window, load| {
            if let PageLoadEvent::Started = load.event() {
                window.state::<Streams>().close_all()
            }
        })
        .on_download(move |_, event| {
            if let (DownloadEvent::Requested { destination, .. }, Some(folder)) = (event, &downloads) {
                let name = destination.file_name().map_or("download".into(), |name| name.to_string_lossy().to_string());
                *destination = free_name(folder, &name);
            }
            true
        })
        .build()?;
    Ok(())
}

fn is_ours(url: &Url) -> bool {
    match url.scheme() {
        "app" => url.host_str() == Some("localhost"),
        "blob" => url.path().starts_with(PAGE),
        _ => url.as_str() == "about:blank",
    }
}

/// A link to a website or a mail address opens where the person reads such things, never in the app's window.
fn open_outside(url: &Url) {
    if !matches!(url.scheme(), "http" | "https" | "mailto") {
        return;
    }
    let program = if cfg!(target_os = "macos") { "open" } else { "xdg-open" };
    match std::process::Command::new(program).arg(url.as_str()).spawn() {
        Ok(mut child) => {
            std::thread::spawn(move || child.wait());
        }
        Err(error) => eprintln!("[shell] a link could not be opened: {error}"),
    }
}

/// *name* in *folder*, or `name (1)` when a file of that name is there.
fn free_name(folder: &Path, name: &str) -> PathBuf {
    let path = Path::new(name);
    let stem = path.file_stem().unwrap_or_default().to_string_lossy();
    let end = path.extension().map(|end| format!(".{}", end.to_string_lossy())).unwrap_or_default();
    std::iter::once(folder.join(name))
        .chain((1..).map(|number| folder.join(format!("{stem} ({number}){end}"))))
        .find(|path| !path.exists())
        .expect("endless names")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_apps_pages_open_in_the_window() {
        for (url, ours) in [
            ("app://localhost/posts", true),
            ("blob:app://localhost/1-2", true),
            ("about:blank", true),
            ("app://other/", false),
            ("https://example.com/", false),
            ("blob:https://example.com/1", false),
            ("file:///etc/passwd", false),
            ("data:text/html,x", false),
        ] {
            assert_eq!(is_ours(&Url::parse(url).unwrap()), ours, "{url}");
        }
    }

    #[test]
    fn a_download_replaces_nothing() {
        let home = tempfile::tempdir().unwrap();
        assert_eq!(free_name(home.path(), "a.csv"), home.path().join("a.csv"));
        std::fs::write(home.path().join("a.csv"), "").unwrap();
        std::fs::write(home.path().join("a (1).csv"), "").unwrap();
        assert_eq!(free_name(home.path(), "a.csv"), home.path().join("a (2).csv"));
    }

    #[tokio::test]
    async fn a_request_waits_for_the_app_and_learns_that_it_failed() {
        let serving = Arc::new(Serving::default());
        let waiting = serving.clone();
        let answer = tokio::spawn(async move { waiting.answer(Request::new(Vec::new())).await });
        tokio::task::yield_now().await;
        assert!(!answer.is_finished());
        serving.state.send_replace(State::Failed("It could not start.".into()));
        assert_eq!(answer.await.unwrap().status(), 503);
    }

    #[tokio::test]
    async fn another_sites_frame_is_refused() {
        let request = Request::builder().header("Origin", "https://evil.example").body(Vec::new()).unwrap();
        assert_eq!(Serving::default().answer(request).await.status(), 403);
    }
}
