// server [CERTIFICATE KEY]; WORKERS=n threads (default 1). Prints its port.
use axum::{body::Body, extract::{Query, Request}, http::{header, HeaderMap, HeaderName, HeaderValue}, response::IntoResponse, routing::{get, post}, Router};
use bytes::Bytes;
use http_body::Frame;
use http_body_util::BodyExt;
use std::{collections::HashMap, convert::Infallible, pin::Pin, sync::OnceLock, task::{Context, Poll}};
static CHUNK: [u8; 65536] = [b'x'; 65536];
static HEADERS: OnceLock<Vec<(&'static str, &'static str)>> = OnceLock::new();
struct Many(u64);
impl http_body::Body for Many {
    type Data = Bytes;
    type Error = Infallible;
    fn poll_frame(mut self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<Option<Result<Frame<Bytes>, Infallible>>> {
        if self.0 == 0 { return Poll::Ready(None); }
        let n = self.0.min(65536);
        self.0 -= n;
        Poll::Ready(Some(Ok(Frame::data(Bytes::from_static(&CHUNK[..n as usize])))))
    }
    fn is_end_stream(&self) -> bool { self.0 == 0 }
}
async fn hello() -> impl IntoResponse { ([(header::CONTENT_TYPE, "text/plain")], "Hello, World!") }
async fn bytes_(Query(q): Query<HashMap<String, u64>>) -> impl IntoResponse {
    let n = q["n"];
    ([(header::CONTENT_LENGTH, n)], Body::new(Many(n)))
}
async fn headers() -> impl IntoResponse {
    let mut h = HeaderMap::new();
    for (n, v) in HEADERS.get().unwrap() { h.insert(HeaderName::from_static(n), HeaderValue::from_static(v)); }
    (h, "ok")
}
async fn upload(r: Request) { let mut b = r.into_body(); while let Some(f) = b.frame().await { if f.is_err() { break; } } }
async fn run() {
    let a: Vec<String> = std::env::args().collect();
    let app = Router::new().route("/", get(hello)).route("/bytes", get(bytes_)).route("/headers", get(headers)).route("/upload", post(upload));
    let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    l.set_nonblocking(true).unwrap();
    println!("{}", l.local_addr().unwrap().port());
    if a.len() > 2 {
        let c = axum_server::tls_rustls::RustlsConfig::from_pem_file(&a[1], &a[2]).await.unwrap();
        let acc = axum_server::tls_rustls::RustlsAcceptor::new(c).acceptor(axum_server::accept::NoDelayAcceptor::new());
        axum_server::from_tcp(l).unwrap().acceptor(acc).serve(app.into_make_service()).await.unwrap();
    } else {
        use axum::serve::ListenerExt;
        let l = tokio::net::TcpListener::from_std(l).unwrap().tap_io(|s| { let _ = s.set_nodelay(true); });
        axum::serve(l, app).await.unwrap();
    }
}
fn main() {
    let leak = |s: String| -> &'static str { Box::leak(s.into_boxed_str()) };
    let _ = HEADERS.set((0..30).map(|i| (leak(format!("x-field-{i}")), leak(format!("value {i}")))).collect());
    let n: usize = std::env::var("WORKERS").ok().and_then(|n| n.parse().ok()).unwrap_or(1);
    let mut b = if n > 1 { tokio::runtime::Builder::new_multi_thread() } else { tokio::runtime::Builder::new_current_thread() };
    if n > 1 { b.worker_threads(n); }
    b.enable_all().build().unwrap().block_on(async { tokio::spawn(run()).await.unwrap() });
}
