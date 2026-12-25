//! Native calls of the app, and events for it: one JSON object per line. `Azu::Native::Bridge` is the other side.
use crate::features;
use serde::Deserialize;
use serde_json::{json, Value};
use std::path::Path;
use tauri::{AppHandle, Manager};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
    sync::mpsc,
};

#[derive(Debug, Deserialize)]
struct Call {
    id: i64,
    call: String,
    #[serde(default)]
    with: Value,
}

#[derive(Debug, PartialEq)]
pub enum Failure {
    Unsupported(String),
    Failed(String),
}

impl From<tauri::Error> for Failure {
    fn from(error: tauri::Error) -> Self {
        Self::Failed(error.to_string())
    }
}

pub type Outcome = Result<Value, Failure>;

/// What the shell tells the app without being asked.
pub struct Events(mpsc::UnboundedSender<Value>);

impl Events {
    pub fn tell(&self, event: &str, data: Value) {
        let _ = self.0.send(json!({ "event": event, "data": data }));
    }
}

/// Waits for the app at *path*. One connection is taken: the app's.
pub fn listen(path: &Path, app: AppHandle) -> std::io::Result<()> {
    let listener = std::os::unix::net::UnixListener::bind(path)?;
    listener.set_nonblocking(true)?;
    let (tell, told) = mpsc::unbounded_channel();
    app.manage(Events(tell.clone()));
    tauri::async_runtime::spawn(async move {
        let Ok(listener) = UnixListener::from_std(listener) else { return };
        if let Ok((io, _)) = listener.accept().await {
            serve(io, (tell, told), move |call, with| features::answer(app.clone(), call, with)).await;
        }
    });
    Ok(())
}

type Queue = (mpsc::UnboundedSender<Value>, mpsc::UnboundedReceiver<Value>);

async fn serve<F, W>(io: UnixStream, (tell, mut told): Queue, answer: F)
where
    F: Fn(String, Value) -> W,
    W: std::future::Future<Output = Outcome> + Send + 'static,
{
    let (read, mut write) = io.into_split();
    let writer = tokio::spawn(async move {
        while let Some(message) = told.recv().await {
            if write.write_all(format!("{message}\n").as_bytes()).await.is_err() {
                break;
            }
        }
    });
    let mut lines = BufReader::new(read).lines();
    while let Ok(Some(line)) = lines.next_line().await {
        let Ok(Call { id, call, with }) = serde_json::from_str(&line) else {
            eprintln!("[shell] the app sent a line that is not a call");
            continue;
        };
        // each in a task of its own: a dialog that is open must not hold up the others
        let (outcome, tell) = (answer(call, with), tell.clone());
        tokio::spawn(async move {
            let _ = tell.send(reply(id, outcome.await));
        });
    }
    writer.abort(); // the app is gone
}

fn reply(id: i64, outcome: Outcome) -> Value {
    match outcome {
        Ok(value) => json!({ "id": id, "ok": value }),
        Err(Failure::Unsupported(message)) => json!({ "id": id, "error": { "kind": "unsupported", "message": message } }),
        Err(Failure::Failed(message)) => json!({ "id": id, "error": { "kind": "failed", "message": message } }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    #[tokio::test]
    async fn a_slow_call_does_not_hold_up_the_next() {
        let (ours, theirs) = UnixStream::pair().unwrap();
        tokio::spawn(serve(theirs, mpsc::unbounded_channel(), |call, with| async move {
            match call.as_str() {
                "slow" => {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                    Ok(with)
                }
                "fast" => Err(Failure::Failed("no".into())),
                _ => Err(Failure::Unsupported("what".into())),
            }
        }));
        let (read, mut write) = ours.into_split();
        write
            .write_all(
                b"{\"id\":1,\"call\":\"slow\",\"with\":{\"a\":1}}\nnot json\n{\"id\":2,\"call\":\"fast\"}\n{\"id\":3,\"call\":\"x\"}\n",
            )
            .await
            .unwrap();
        let mut lines = BufReader::new(read).lines();
        let mut got = Vec::new();
        for _ in 0..3 {
            got.push(serde_json::from_str::<Value>(&lines.next_line().await.unwrap().unwrap()).unwrap())
        }
        assert_eq!(got[2], json!({ "id": 1, "ok": { "a": 1 } }));
        got.sort_by_key(|answer| answer["id"].as_i64());
        assert_eq!(got[1]["error"]["kind"], "failed");
        assert_eq!(got[2]["error"]["kind"], "unsupported");
    }
}
