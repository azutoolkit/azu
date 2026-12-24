// server [CERTIFICATE KEY]; WORKERS=n threads (default 1). Prints its port.
use bytes::Bytes;
use http_body::Frame;
use http_body_util::{combinators::UnsyncBoxBody, BodyExt, Full};
use hyper::{body::Incoming, header, service::service_fn, HeaderMap, Request, Response};
use hyper_util::rt::{TokioExecutor, TokioIo, TokioTimer};
use std::{convert::Infallible, pin::Pin, sync::{Arc, OnceLock}, task::{Context, Poll}};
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
type B = UnsyncBoxBody<Bytes, Infallible>;
fn full(s: &'static str) -> B { Full::new(Bytes::from_static(s.as_bytes())).boxed_unsync() }
async fn handle(mut req: Request<Incoming>) -> Result<Response<B>, Infallible> {
    Ok(match req.uri().path() {
        "/bytes" => {
            let n: u64 = req.uri().query().and_then(|q| q.strip_prefix("n=")).and_then(|n| n.parse().ok()).unwrap_or(0);
            let mut r = Response::new(Many(n).boxed_unsync());
            r.headers_mut().insert(header::CONTENT_LENGTH, n.into());
            r
        }
        "/upload" => {
            while let Some(f) = req.body_mut().frame().await { if f.is_err() { break; } }
            Response::new(full(""))
        }
        "/headers" => {
            let mut r = Response::new(full("ok"));
            let h: &mut HeaderMap = r.headers_mut();
            // strings that are only known when it runs, as in the other servers
            for (n, v) in HEADERS.get().unwrap() {
                h.insert(header::HeaderName::from_static(n), header::HeaderValue::from_static(v));
            }
            r
        }
        _ => {
            let mut r = Response::new(full("Hello, World!"));
            r.headers_mut().insert(header::CONTENT_TYPE, header::HeaderValue::from_static("text/plain"));
            r
        }
    })
}
async fn conn<I: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static>(io: I) {
    let _ = hyper::server::conn::http2::Builder::new(TokioExecutor::new()).timer(TokioTimer::new())
        .serve_connection(TokioIo::new(io), service_fn(handle)).await;
}
async fn run() {
    let a: Vec<String> = std::env::args().collect();
    let tls = (a.len() > 2).then(|| {
        let rd = |p: &str| std::io::BufReader::new(std::fs::File::open(p).unwrap());
        let certs = rustls_pemfile::certs(&mut rd(&a[1])).collect::<Result<Vec<_>, _>>().unwrap();
        let key = rustls_pemfile::private_key(&mut rd(&a[2])).unwrap().unwrap();
        let mut c = rustls::ServerConfig::builder().with_no_client_auth().with_single_cert(certs, key).unwrap();
        c.alpn_protocols = vec![b"h2".to_vec()];
        tokio_rustls::TlsAcceptor::from(Arc::new(c))
    });
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    println!("{}", l.local_addr().unwrap().port());
    loop {
        let Ok((s, _)) = l.accept().await else { continue };
        let _ = s.set_nodelay(true);
        let tls = tls.clone();
        tokio::spawn(async move {
            match tls { Some(t) => if let Ok(s) = t.accept(s).await { conn(s).await }, None => conn(s).await }
        });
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
