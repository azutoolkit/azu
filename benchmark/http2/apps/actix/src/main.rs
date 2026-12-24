// server [CERTIFICATE KEY]; WORKERS=n threads (default 1). Prints its port.
use actix_web::{body::{BodySize, MessageBody}, http::header::{HeaderName, HeaderValue}, web, App, HttpResponse, HttpServer};
use bytes::Bytes;
use futures_util::StreamExt;
use std::{collections::HashMap, convert::Infallible, pin::Pin, sync::OnceLock, task::{Context, Poll}};
static CHUNK: [u8; 65536] = [b'x'; 65536];
static HEADERS: OnceLock<Vec<(&'static str, &'static str)>> = OnceLock::new();
struct Many { size: u64, left: u64 }
impl MessageBody for Many {
    type Error = Infallible;
    fn size(&self) -> BodySize { BodySize::Sized(self.size) }
    fn poll_next(mut self: Pin<&mut Self>, _: &mut Context<'_>) -> Poll<Option<Result<Bytes, Infallible>>> {
        if self.left == 0 { return Poll::Ready(None); }
        let n = self.left.min(65536);
        self.left -= n;
        Poll::Ready(Some(Ok(Bytes::from_static(&CHUNK[..n as usize]))))
    }
}
async fn hello() -> HttpResponse { HttpResponse::Ok().insert_header(("content-type", "text/plain")).body("Hello, World!") }
async fn bytes_(q: web::Query<HashMap<String, u64>>) -> HttpResponse { HttpResponse::Ok().body(Many { size: q["n"], left: q["n"] }) }
async fn headers() -> HttpResponse {
    let mut r = HttpResponse::Ok().body("ok");
    let h = r.headers_mut();
    for (n, v) in HEADERS.get().unwrap() { h.insert(HeaderName::from_static(n), HeaderValue::from_static(v)); }
    r
}
async fn upload(mut b: web::Payload) -> HttpResponse { while let Some(f) = b.next().await { if f.is_err() { break; } } HttpResponse::Ok().finish() }
#[actix_web::main]
async fn main() -> std::io::Result<()> {
    let leak = |s: String| -> &'static str { Box::leak(s.into_boxed_str()) };
    let _ = HEADERS.set((0..30).map(|i| (leak(format!("x-field-{i}")), leak(format!("value {i}")))).collect());
    let a: Vec<String> = std::env::args().collect();
    let n: usize = std::env::var("WORKERS").ok().and_then(|n| n.parse().ok()).unwrap_or(1);
    let s = HttpServer::new(|| App::new().route("/", web::get().to(hello)).route("/bytes", web::get().to(bytes_))
        .route("/headers", web::get().to(headers)).route("/upload", web::post().to(upload))).workers(n);
    let s = if a.len() > 2 {
        let rd = |p: &str| std::io::BufReader::new(std::fs::File::open(p).unwrap());
        let certs = rustls_pemfile::certs(&mut rd(&a[1])).collect::<Result<Vec<_>, _>>().unwrap();
        let key = rustls_pemfile::private_key(&mut rd(&a[2])).unwrap().unwrap();
        s.bind_rustls_0_23("127.0.0.1:0", rustls::ServerConfig::builder().with_no_client_auth().with_single_cert(certs, key).unwrap())?
    } else { s.bind("127.0.0.1:0")? };
    println!("{}", s.addrs()[0].port());
    s.run().await
}
