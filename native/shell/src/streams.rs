//! What a private address cannot carry: the page's WebSockets and event streams, over a channel to the page.
use crate::{backend::Backend, window::Serving, Problem};
use futures_util::{SinkExt, StreamExt};
use http_body_util::BodyExt;
use hyper::{body::Bytes, header, HeaderMap, Method};
use serde::Serialize;
use std::{
    collections::HashMap,
    sync::{
        atomic::{AtomicU32, Ordering},
        Arc, Mutex,
    },
};
use tauri::{
    ipc::{Channel, InvokeBody, InvokeResponseBody, Request},
    State,
};
use tokio::{
    net::UnixStream,
    sync::{mpsc, oneshot},
};
use tokio_tungstenite::{
    tungstenite::{client::IntoClientRequest, protocol::CloseFrame, Message},
    WebSocketStream,
};

/// The page's open sockets and streams.
#[derive(Default)]
pub struct Streams {
    last: AtomicU32,
    sockets: Arc<Mutex<HashMap<u32, mpsc::Sender<Message>>>>,
    streams: Arc<Mutex<HashMap<u32, oneshot::Sender<()>>>>,
}

#[derive(Serialize)]
pub struct Opened {
    id: u32,
    protocol: String,
}

#[derive(Serialize)]
pub struct Head {
    id: u32,
    status: u16,
    headers: Vec<(String, String)>,
}

fn note(kind: &str, code: u16, text: &str) -> InvokeResponseBody {
    InvokeResponseBody::Json(serde_json::json!({ "kind": kind, "code": code, "text": text }).to_string())
}

fn checked(path: &str) -> Result<&str, String> {
    if path.starts_with('/') {
        Ok(path)
    } else {
        Err("Not an address of the app".into())
    }
}

#[tauri::command]
pub async fn socket_open(
    path: String,
    protocols: Vec<String>,
    events: Channel<InvokeResponseBody>,
    streams: State<'_, Streams>,
    serving: State<'_, Arc<Serving>>,
) -> Result<Opened, String> {
    let backend = serving.backend().await?;
    let (socket, protocol) = connect(&backend, checked(&path)?, &protocols).await.map_err(|error| error.to_string())?;
    let id = streams.last.fetch_add(1, Ordering::Relaxed);
    let (tell, told) = mpsc::channel(64);
    streams.sockets.lock().unwrap().insert(id, tell);
    let open = streams.sockets.clone();
    tauri::async_runtime::spawn(async move {
        carry(socket, told, |body| events.send(body).is_ok()).await;
        open.lock().unwrap().remove(&id);
    });
    Ok(Opened { id, protocol })
}

async fn connect(backend: &Backend, path: &str, protocols: &[String]) -> Result<(WebSocketStream<UnixStream>, String), Problem> {
    let mut request = format!("ws://localhost{path}").into_client_request()?;
    for (name, value) in backend.headers(path, &HeaderMap::new())? {
        if let Some(name) = name {
            request.headers_mut().insert(name, value);
        }
    }
    if !protocols.is_empty() {
        request.headers_mut().insert(header::SEC_WEBSOCKET_PROTOCOL, protocols.join(", ").parse()?);
    }
    let io = UnixStream::connect(&backend.socket).await?;
    let (socket, answer) = tokio_tungstenite::client_async(request, io).await?;
    backend.jar.take(path, answer.headers());
    let protocol = answer.headers().get(header::SEC_WEBSOCKET_PROTOCOL).and_then(|value| value.to_str().ok()).unwrap_or("").to_string();
    Ok((socket, protocol))
}

/// Carries both ways until either side ends; *send* says whether the page still listens.
async fn carry(socket: WebSocketStream<UnixStream>, mut told: mpsc::Receiver<Message>, send: impl Fn(InvokeResponseBody) -> bool) {
    let (mut out, mut incoming) = socket.split();
    let mut ending = (1006, String::new());
    loop {
        tokio::select! {
            message = told.recv() => {
                let Some(message) = message else { break };
                if out.send(message).await.is_err() { break }
            }
            message = incoming.next() => match message {
                Some(Ok(Message::Text(text))) => if !send(note("text", 0, text.as_str())) { break },
                Some(Ok(Message::Binary(bytes))) => if !send(InvokeResponseBody::Raw(bytes.to_vec())) { break },
                Some(Ok(Message::Close(frame))) => {
                    ending = frame.map_or((1005, String::new()), |frame| (frame.code.into(), frame.reason.to_string()));
                    break;
                }
                Some(Ok(_)) => {}
                Some(Err(_)) | None => break,
            }
        }
    }
    // also sends the answer to the app's close
    let _ = out.close().await;
    send(note("close", ending.0, &ending.1));
}

async fn pass(streams: &Streams, id: u32, message: Message) -> Result<(), String> {
    let tell = streams.sockets.lock().unwrap().get(&id).cloned();
    let Some(tell) = tell else { return Ok(()) };
    tell.send(message).await.map_err(|error| error.to_string())
}

#[tauri::command]
pub async fn socket_text(id: u32, text: String, streams: State<'_, Streams>) -> Result<(), String> {
    pass(&streams, id, Message::text(text)).await
}

#[tauri::command]
pub async fn socket_bytes(request: Request<'_>, streams: State<'_, Streams>) -> Result<(), String> {
    let id = request.headers().get("socket").and_then(|id| id.to_str().ok()?.parse().ok()).ok_or("The socket is not named")?;
    let InvokeBody::Raw(bytes) = request.body() else { return Err("Not bytes".into()) };
    pass(&streams, id, Message::binary(bytes.clone())).await
}

#[tauri::command]
pub async fn socket_close(id: u32, code: u16, reason: String, streams: State<'_, Streams>) -> Result<(), String> {
    pass(&streams, id, Message::Close(Some(CloseFrame { code: code.into(), reason: reason.into() }))).await
}

/// Opens a response that is read while it is written, such as an event stream.
#[tauri::command]
#[allow(clippy::too_many_arguments)] // a command's arguments are the page's message
pub async fn stream_open(
    method: String,
    path: String,
    headers: Vec<(String, String)>,
    body: Option<String>,
    events: Channel<InvokeResponseBody>,
    streams: State<'_, Streams>,
    serving: State<'_, Arc<Serving>>,
) -> Result<Head, String> {
    let backend = serving.backend().await?;
    let method = Method::from_bytes(method.as_bytes()).map_err(|error| error.to_string())?;
    let given = headers.iter().filter_map(|(name, value)| Some((name.parse().ok()?, value.parse().ok()?))).collect::<HeaderMap>();
    let answer =
        backend.send(method, checked(&path)?, &given, Bytes::from(body.unwrap_or_default())).await.map_err(|error| error.to_string())?;
    let (head, mut body) = answer.into_parts();
    let id = streams.last.fetch_add(1, Ordering::Relaxed);
    let (stop, mut stopped) = oneshot::channel();
    streams.streams.lock().unwrap().insert(id, stop);
    let open = streams.streams.clone();
    tauri::async_runtime::spawn(async move {
        loop {
            let frame = tokio::select! { _ = &mut stopped => break, frame = body.frame() => frame };
            let sent = match frame {
                Some(Ok(frame)) => frame.into_data().map_or(true, |bytes| events.send(InvokeResponseBody::Raw(bytes.to_vec())).is_ok()),
                Some(Err(_)) => {
                    let _ = events.send(note("cut", 0, ""));
                    false
                }
                None => {
                    let _ = events.send(note("end", 0, ""));
                    false
                }
            };
            if !sent {
                break;
            }
        }
        open.lock().unwrap().remove(&id);
    });
    let headers = head
        .headers
        .iter()
        .filter(|(name, _)| *name != header::SET_COOKIE)
        .filter_map(|(name, value)| Some((name.to_string(), value.to_str().ok()?.to_string())))
        .collect();
    Ok(Head { id, status: head.status.as_u16(), headers })
}

#[tauri::command]
pub fn stream_close(id: u32, streams: State<'_, Streams>) {
    // dropping its sender stops the stream
    streams.streams.lock().unwrap().remove(&id);
}

impl Streams {
    /// Ends everything the page had open: a page that was left cannot close it.
    pub fn close_all(&self) {
        self.sockets.lock().unwrap().clear();
        self.streams.lock().unwrap().clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cookies::Jar;
    use tokio::net::UnixListener;

    #[tokio::test]
    #[allow(clippy::result_large_err)] // the handshake's own type
    async fn a_socket_is_carried_both_ways_with_the_apps_cookies_and_its_ending() {
        let home = tempfile::tempdir().unwrap();
        let socket = home.path().join("app.sock");
        let listener = UnixListener::bind(&socket).unwrap();
        let server = tokio::spawn(async move {
            let (io, _) = listener.accept().await.unwrap();
            let mut seen = HeaderMap::new();
            let mut ws =
                tokio_tungstenite::accept_hdr_async(io, |request: &tokio_tungstenite::tungstenite::handshake::server::Request, answer| {
                    seen = request.headers().clone();
                    Ok(answer)
                })
                .await
                .unwrap();
            while let Some(Ok(message)) = ws.next().await {
                if message.is_text() && message.to_text().unwrap() == "end" {
                    ws.close(Some(CloseFrame { code: 4001.into(), reason: "done".into() })).await.unwrap();
                } else if !message.is_close() {
                    ws.send(message).await.unwrap();
                }
            }
            seen
        });
        let backend = Backend { socket, jar: Jar::open(home.path().join("cookies.json")) };
        backend.jar.take("/", &HeaderMap::from_iter([(header::SET_COOKIE, "s=1; Path=/".parse().unwrap())]));
        let (client, _) = connect(&backend, "/live?x=1", &[]).await.unwrap();
        let (tell, told) = mpsc::channel(4);
        for message in [Message::text("é"), Message::binary(vec![0, 255]), Message::text("end")] {
            tell.send(message).await.unwrap()
        }
        let got = Mutex::new(Vec::new());
        carry(client, told, |body| {
            got.lock().unwrap().push(body);
            true
        })
        .await;
        let got: Vec<_> = got
            .into_inner()
            .unwrap()
            .into_iter()
            .map(|body| match body {
                InvokeResponseBody::Json(text) => text,
                InvokeResponseBody::Raw(bytes) => format!("{bytes:?}"),
            })
            .collect();
        assert!(got[0].contains("é") && got[1] == "[0, 255]" && got[2].contains("4001") && got[2].contains("done"), "{got:?}");
        let seen = server.await.unwrap();
        assert_eq!((&seen["cookie"], &seen["origin"]), (&"s=1".parse().unwrap(), &"http://localhost".parse().unwrap()));
    }
}
