use crate::{cookies::Jar, Problem};
use http_body_util::{BodyExt, Full};
use hyper::{
    body::{Bytes, Incoming},
    header,
    http::request::Parts,
    HeaderMap, Method, Request, Response,
};
use hyper_util::rt::TokioIo;
use std::path::PathBuf;
use tokio::net::UnixStream;
use url::Url;

/// The page's origin, and what the app is told instead: it checks that a write comes from its own pages.
pub const PAGE: &str = "app://localhost";
pub const ORIGIN: &str = "http://localhost";

/// Never passed on: they belong to one connection, or the shell decides them.
const OWN: [&str; 14] = [
    "connection",
    "keep-alive",
    "te",
    "trailer",
    "transfer-encoding",
    "upgrade",
    "content-length",
    "host",
    "origin",
    "cookie",
    "forwarded",
    "x-forwarded-for",
    "x-forwarded-host",
    "x-forwarded-proto",
];

const MOST_REDIRECTS: usize = 20;

/// The app, reached over its private socket.
pub struct Backend {
    pub socket: PathBuf,
    pub jar: Jar,
}

impl Backend {
    /// Answers a request of the page. A webview follows no redirect at a private address, so the shell does: for a
    /// script it asks again, and a page load goes on to the new address itself, or the window would show the old one.
    pub async fn answer(&self, request: Request<Vec<u8>>) -> Result<Response<Vec<u8>>, Problem> {
        let (mut parts, body) = request.into_parts();
        let mut body = Bytes::from(body);
        let is_page = is_page_load(&parts.headers);
        let mut path = path_of(&parts);
        for _ in 0..=MOST_REDIRECTS {
            let answer = self.send(parts.method.clone(), &path, &parts.headers, body.clone()).await?;
            let Some(target) = redirect(&answer) else { return collect(answer).await };
            let Some(next) = local(&path, &target) else {
                return Ok(message(502, "The app sent this window to an address outside the app."));
            };
            if is_page {
                return Ok(onward(&next));
            }
            if becomes_get(answer.status().as_u16(), &parts.method) {
                parts.method = Method::GET;
                parts.headers.remove(header::CONTENT_TYPE);
                body = Bytes::new();
            }
            path = next.split('#').next().unwrap_or("/").to_string();
        }
        Ok(message(502, "The app sent this window in a circle."))
    }

    /// Sends one request, with the app's cookies, and keeps the cookies it sets.
    pub async fn send(&self, method: Method, path: &str, headers: &HeaderMap, body: Bytes) -> Result<Response<Incoming>, Problem> {
        let stream = TokioIo::new(UnixStream::connect(&self.socket).await?);
        let (mut sender, connection) = hyper::client::conn::http1::handshake(stream).await?;
        tokio::spawn(connection);
        let mut request = Request::builder().method(method).uri(path).body(Full::new(body))?;
        *request.headers_mut() = self.headers(path, headers)?;
        let answer = sender.send_request(request).await?;
        self.jar.take(path, answer.headers());
        Ok(answer)
    }

    /// The headers the app sees: the page's, except those the shell decides.
    pub fn headers(&self, path: &str, given: &HeaderMap) -> Result<HeaderMap, Problem> {
        let mut headers: HeaderMap =
            given.iter().filter(|(name, _)| !OWN.contains(&name.as_str())).map(|(name, value)| (name.clone(), value.clone())).collect();
        headers.insert(header::HOST, "localhost".parse()?);
        headers.insert(header::ORIGIN, ORIGIN.parse()?);
        match given.get(header::REFERER).and_then(|value| value.to_str().ok()).and_then(|from| from.strip_prefix(PAGE)) {
            Some(page) => {
                headers.insert(header::REFERER, format!("{ORIGIN}{page}").parse()?);
            }
            None => {
                headers.remove(header::REFERER);
            }
        }
        if let Some(cookies) = self.jar.header(path) {
            headers.insert(header::COOKIE, cookies.parse()?);
        }
        Ok(headers)
    }
}

pub fn path_of(parts: &Parts) -> String {
    parts.uri.path_and_query().map_or("/", |path| path.as_str()).to_string()
}

/// A page load asks for HTML; Inertia and other scripts name themselves.
fn is_page_load(headers: &HeaderMap) -> bool {
    let html = headers.get(header::ACCEPT).and_then(|value| value.to_str().ok()).is_some_and(|accept| accept.contains("text/html"));
    html && !headers.contains_key("x-requested-with") && !headers.contains_key("x-inertia")
}

fn redirect(answer: &Response<Incoming>) -> Option<String> {
    let moved = matches!(answer.status().as_u16(), 301 | 302 | 303 | 307 | 308);
    answer.headers().get(header::LOCATION).filter(|_| moved)?.to_str().ok().map(str::to_string)
}

fn becomes_get(status: u16, method: &Method) -> bool {
    match status {
        303 => method != Method::HEAD,
        301 | 302 => method == Method::POST,
        _ => false,
    }
}

/// Where a redirect from *path* leads inside the app; nothing for an address elsewhere.
fn local(path: &str, target: &str) -> Option<String> {
    let next = Url::parse(ORIGIN).ok()?.join(path).ok()?.join(target).ok()?;
    let ours = matches!(next.scheme(), "http" | "https" | "app") && next.host_str() == Some("localhost") && next.port().is_none();
    let query = next.query().map(|query| format!("?{query}")).unwrap_or_default();
    let fragment = next.fragment().map(|fragment| format!("#{fragment}")).unwrap_or_default();
    // a path of two slashes would name another host to the page
    (ours && !next.path().starts_with("//")).then(|| format!("{}{query}{fragment}", next.path()))
}

async fn collect(answer: Response<Incoming>) -> Result<Response<Vec<u8>>, Problem> {
    let (mut parts, body) = answer.into_parts();
    let kind = parts.headers.get(header::CONTENT_TYPE).and_then(|value| value.to_str().ok()).unwrap_or("");
    if kind.starts_with("text/event-stream") {
        return Ok(message(502, "Ask for this event stream with EventSource, or with fetch and the header Accept: text/event-stream."));
    }
    for name in [header::SET_COOKIE, header::TRANSFER_ENCODING, header::CONNECTION] {
        parts.headers.remove(name);
    }
    Ok(Response::from_parts(parts, body.collect().await?.to_bytes().to_vec()))
}

/// A page that goes on to *path* at once.
fn onward(path: &str) -> Response<Vec<u8>> {
    let page = format!("<!doctype html><meta http-equiv=\"refresh\" content=\"0;url={}\">", escape(path));
    Response::builder()
        .header(header::CONTENT_TYPE, "text/html; charset=utf-8")
        .header(header::CACHE_CONTROL, "no-store")
        .body(page.into_bytes())
        .expect("fixed headers")
}

pub fn message(status: u16, text: &str) -> Response<Vec<u8>> {
    Response::builder().status(status).header(header::CONTENT_TYPE, "text/plain; charset=utf-8").body(text.into()).expect("fixed headers")
}

pub fn escape(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;").replace('\'', "&#39;")
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use tokio::{
        io::{AsyncReadExt, AsyncWriteExt},
        net::UnixListener,
    };

    /// An app that answers each request, one connection after the other, with the next of *answers*; gives what it read.
    pub fn app(answers: Vec<&'static str>) -> (Backend, tokio::task::JoinHandle<Vec<String>>, tempfile::TempDir) {
        let home = tempfile::tempdir().unwrap();
        let socket = home.path().join("app.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        let seen = tokio::spawn(async move {
            let mut seen = Vec::new();
            for answer in answers {
                let (mut io, _) = listener.accept().await.unwrap();
                let mut read = vec![0; 65536];
                let size = io.read(&mut read).await.unwrap();
                seen.push(String::from_utf8_lossy(&read[..size]).to_string());
                io.write_all(answer.as_bytes()).await.unwrap();
            }
            seen
        });
        (Backend { socket, jar: Jar::open(home.path().join("cookies.json")) }, seen, home)
    }

    fn request(method: &str, path: &str, headers: &[(&str, &str)], body: &str) -> Request<Vec<u8>> {
        let mut request = Request::builder().method(method).uri(format!("{PAGE}{path}"));
        for (name, value) in headers {
            request = request.header(*name, *value);
        }
        request.body(body.into()).unwrap()
    }

    const OK: &str = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok";
    const TO_POST: &str = "HTTP/1.1 303 See Other\r\nLocation: /posts/1\r\nSet-Cookie: s=1; Path=/\r\nContent-Length: 0\r\n\r\n";

    #[tokio::test]
    async fn the_shell_decides_who_is_asking() {
        let (backend, seen, _home) = app(vec![OK]);
        let given = [
            ("Origin", "https://evil.example"),
            ("Cookie", "s=stolen"),
            ("X-Forwarded-For", "1.2.3.4"),
            ("Referer", "app://localhost/a?b=c"),
            ("X-CSRF-Token", "t"),
        ];
        backend.answer(request("POST", "/x?y=1", &given, "body")).await.unwrap();
        let seen = seen.await.unwrap().remove(0).to_lowercase();
        assert!(seen.starts_with("post /x?y=1 http/1.1\r\n"), "{seen}");
        for part in [
            "host: localhost\r\n",
            "origin: http://localhost\r\n",
            "referer: http://localhost/a?b=c\r\n",
            "x-csrf-token: t\r\n",
            "\r\n\r\nbody",
        ] {
            assert!(seen.contains(part), "{part} is missing in {seen}");
        }
        assert!(!seen.contains("evil") && !seen.contains("stolen") && !seen.contains("1.2.3.4"), "{seen}");
    }

    #[tokio::test]
    async fn a_script_gets_the_page_behind_a_redirect_and_never_the_cookie() {
        let (backend, seen, _home) = app(vec![TO_POST, OK]);
        let answer = backend
            .answer(request(
                "PATCH",
                "/posts/1",
                &[("Accept", "text/html"), ("X-Inertia", "true"), ("Content-Type", "application/json")],
                "{}",
            ))
            .await
            .unwrap();
        assert_eq!((answer.status().as_u16(), answer.body().as_slice()), (200, b"ok".as_slice()));
        let seen = seen.await.unwrap();
        assert!(
            seen[1].starts_with("GET /posts/1 ") && seen[1].contains("cookie: s=1") && !seen[1].contains("content-type"),
            "{}",
            seen[1]
        );
    }

    #[tokio::test]
    async fn a_page_load_goes_on_to_the_new_address() {
        let (backend, _seen, _home) = app(vec![TO_POST]);
        let answer = backend.answer(request("POST", "/posts", &[("Accept", "text/html,*/*")], "title=x")).await.unwrap();
        assert!(answer.headers().get("set-cookie").is_none());
        assert!(String::from_utf8_lossy(answer.body()).contains("content=\"0;url=/posts/1\""));
    }

    #[tokio::test]
    async fn a_307_keeps_the_method_and_body() {
        let (backend, seen, _home) = app(vec!["HTTP/1.1 307 T\r\nLocation: b\r\nContent-Length: 0\r\n\r\n", OK]);
        backend.answer(request("PUT", "/x/a", &[], "body")).await.unwrap();
        let seen = seen.await.unwrap();
        assert!(seen[1].starts_with("PUT /x/b ") && seen[1].ends_with("\r\n\r\nbody"), "{}", seen[1]);
    }

    #[tokio::test]
    async fn an_event_stream_is_refused_and_not_waited_for() {
        let (backend, _seen, _home) = app(vec!["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: 1\n\n"]);
        assert_eq!(backend.answer(request("GET", "/events", &[], "")).await.unwrap().status(), 502);
    }

    #[test]
    fn redirects_stay_in_the_app() {
        assert_eq!(local("/a/b", "c?d=1#e").as_deref(), Some("/a/c?d=1#e"));
        assert_eq!(local("/a", "http://localhost/x").as_deref(), Some("/x"));
        for elsewhere in [
            "https://example.com/",
            "//example.com/",
            "http://localhost:8080/",
            "javascript:alert(1)",
            "http://localhost//example.com",
            "file:///etc/passwd",
        ] {
            assert_eq!(local("/a", elsewhere), None, "{elsewhere}");
        }
        let page = String::from_utf8(onward("/x?a=\"><script>").into_body()).unwrap();
        assert!(!page.contains("<script>"), "{page}");
    }
}
