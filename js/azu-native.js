// What a page needs in the desktop shell of a native Azu app (native/shell). It is loaded before the page's own code.
//
// The page lives at the private address app://localhost, where a webview leaves a few things out. They are filled in
// here with the browser's own interfaces, so the page's code is the same as on the web:
//
// - a file, blob or form as the body of a request (WebKitGTK crashes on one): it is sent as bytes;
// - WebSocket: carried by the shell;
// - EventSource, and fetch of an event stream: carried by the shell too, as a webview hands over a private address's
//   response only when it is complete;
// - alert and confirm on macOS, where a webview shows nothing and every question is answered with no.
(() => {
  if (window.top !== window || !window.__TAURI__) return;
  const { invoke, Channel } = window.__TAURI__.core;
  const isOurs = (url) => url.host === location.host && ["app:", "ws:", "wss:"].includes(url.protocol);

  // --- questions ---

  if (navigator.platform.startsWith("Mac")) {
    // only a synchronous request can hold up the page's code until the person has answered
    const ask = (kind, text) => {
      const request = new XMLHttpRequest();
      request.open("POST", `/_azu/${kind}`, false);
      request.send(String(text ?? ""));
      return request.responseText === "true";
    };
    window.alert = (text) => void ask("alert", text);
    window.confirm = (text) => ask("confirm", text);
  }

  // --- bodies ---

  const isHeavy = (body) => body instanceof Blob || body instanceof FormData;
  const pack = async (body) => {
    const made = new Response(body);
    return { type: made.headers.get("Content-Type"), bytes: new Uint8Array(await made.arrayBuffer()) };
  };

  const plainFetch = window.fetch.bind(window);
  window.fetch = async (input, init) => {
    const headers = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
    const url = new URL(input instanceof Request ? input.url : input, location.href);
    if (isOurs(url) && headers.get("Accept")?.includes("text/event-stream")) return streamed(url, input, init, headers);
    if (!isHeavy(init?.body)) return plainFetch(input, init);
    const { type, bytes } = await pack(init.body);
    if (type && !headers.has("Content-Type")) headers.set("Content-Type", type);
    return plainFetch(input, { ...init, headers, body: bytes });
  };

  const xhr = XMLHttpRequest.prototype;
  const { open, setRequestHeader, abort, send } = xhr;
  const typed = new WeakSet();
  const packing = new WeakMap();
  xhr.open = function (...given) {
    typed.delete(this);
    packing.delete(this);
    return open.apply(this, given);
  };
  xhr.setRequestHeader = function (name, value) {
    if (String(name).toLowerCase() === "content-type") typed.add(this);
    return setRequestHeader.call(this, name, value);
  };
  xhr.abort = function () {
    const early = packing.delete(this);
    abort.call(this);
    if (early) for (const type of ["abort", "loadend"]) this.dispatchEvent(new ProgressEvent(type));
  };
  xhr.send = function (body) {
    if (!isHeavy(body)) return send.call(this, body);
    const turn = {};
    packing.set(this, turn);
    pack(body).then(({ type, bytes }) => {
      if (packing.get(this) !== turn) return;
      packing.delete(this);
      if (type && !typed.has(this)) setRequestHeader.call(this, "Content-Type", type);
      send.call(this, bytes);
    }).catch(() => {
      packing.delete(this);
      for (const type of ["error", "loadend"]) this.dispatchEvent(new ProgressEvent(type));
    });
  };

  // --- event streams ---

  async function streamed(url, input, init, headers) {
    const signal = init?.signal ?? (input instanceof Request ? input.signal : undefined);
    signal?.throwIfAborted();
    const body = init?.body ?? (input instanceof Request && input.body ? await input.clone().text() : null);
    if (body !== null && typeof body !== "string") throw new TypeError("An event stream's request takes a text body");
    const events = new Channel();
    let id, ended = false, controller;
    const stop = () => { if (!ended && id !== undefined) invoke("stream_close", { id }).catch(() => {}); ended = true; };
    const stream = new ReadableStream({ start: (given) => { controller = given; }, cancel: stop });
    events.onmessage = (got) => {
      if (ended) return;
      if (got instanceof ArrayBuffer) return controller.enqueue(new Uint8Array(got));
      ended = true;
      got.kind === "end" ? controller.close() : controller.error(new TypeError("The stream was cut"));
    };
    signal?.addEventListener("abort", () => { if (!ended) controller.error(signal.reason); stop(); }, { once: true });
    const method = init?.method ?? (input instanceof Request ? input.method : "GET");
    const head = await invoke("stream_open", { method, path: url.pathname + url.search, headers: [...headers], body, events })
      .catch((reason) => { throw new TypeError(String(reason)); });
    id = head.id;
    if (signal?.aborted) {
      invoke("stream_close", { id }).catch(() => {});
      throw signal.reason;
    }
    return new Response([204, 205, 304].includes(head.status) ? null : stream, { status: head.status, headers: head.headers });
  }

  class Target extends EventTarget {
    emit(event) {
      this["on" + event.type]?.call(this, event);
      this.dispatchEvent(event);
    }
  }

  class ShellEventSource extends Target {
    static CONNECTING = 0; static OPEN = 1; static CLOSED = 2;
    CONNECTING = 0; OPEN = 1; CLOSED = 2;
    readyState = 0; withCredentials = false;
    onopen = null; onmessage = null; onerror = null;
    #stop = new AbortController(); #last = ""; #wait = 3000;

    constructor(url) {
      super();
      this.url = url.href;
      this.#run();
    }

    close() {
      this.readyState = 2;
      this.#stop.abort();
    }

    async #run() {
      while (this.readyState !== 2) {
        try {
          const headers = { Accept: "text/event-stream", "Cache-Control": "no-cache" };
          if (this.#last) headers["Last-Event-ID"] = this.#last;
          const answer = await window.fetch(this.url, { headers, signal: this.#stop.signal });
          if (answer.status !== 200 || !answer.headers.get("Content-Type")?.startsWith("text/event-stream")) {
            answer.body?.cancel();
            this.readyState = 2;
            return this.emit(new Event("error"));
          }
          this.readyState = 1;
          this.emit(new Event("open"));
          await this.#read(answer.body.pipeThrough(new TextDecoderStream()).getReader());
        } catch { /* cut: tried again below */ }
        if (this.readyState === 2) return;
        this.readyState = 0;
        this.emit(new Event("error"));
        await new Promise((done) => setTimeout(done, this.#wait));
      }
    }

    async #read(reader) {
      let rest = "", type = "", data = [];
      for (;;) {
        const { done, value } = await reader.read();
        if (done) return;
        // a \r at the end of a piece may be the first half of a \r\n
        const lines = (rest + value).split(/\r\n|\n|\r(?!$)/);
        rest = lines.pop();
        for (const line of lines) {
          if (line === "") {
            if (data.length && this.readyState === 1) {
              this.emit(new MessageEvent(type || "message", { data: data.join("\n"), lastEventId: this.#last, origin: location.origin }));
            }
            type = ""; data = [];
            continue;
          }
          const [, field, text] = /^([^:]*):? ?(.*)$/s.exec(line);
          if (field === "data") data.push(text);
          else if (field === "event") type = text;
          else if (field === "id" && !text.includes("\0")) this.#last = text;
          else if (field === "retry" && /^\d+$/.test(text)) this.#wait = Number(text);
        }
      }
    }
  }

  // --- sockets ---

  class ShellSocket extends Target {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3;
    CONNECTING = 0; OPEN = 1; CLOSING = 2; CLOSED = 3;
    readyState = 0; bufferedAmount = 0; protocol = ""; extensions = ""; binaryType = "blob";
    onopen = null; onmessage = null; onclose = null; onerror = null;
    #id; #line = Promise.resolve();

    constructor(url, protocols) {
      super();
      this.url = url.href.replace(/^app:/, "ws:");
      const events = new Channel();
      const early = [];
      events.onmessage = (got) => (this.readyState === 0 ? early.push(got) : this.#take(got));
      invoke("socket_open", { path: url.pathname + url.search, protocols: [protocols ?? []].flat(), events }).then(({ id, protocol }) => {
        this.#id = id;
        this.protocol = protocol;
        if (this.readyState !== 0) return invoke("socket_close", { id, code: 1000, reason: "" });
        this.readyState = 1;
        this.emit(new Event("open"));
        early.forEach((got) => this.#take(got));
      }).catch(() => {
        this.emit(new Event("error"));
        this.#end(1006, "");
      });
    }

    send(data) {
      if (this.readyState === 0) throw new DOMException("The socket is still connecting", "InvalidStateError");
      if (this.readyState !== 1) return;
      const size = typeof data === "string" ? data.length : data.size ?? data.byteLength;
      this.bufferedAmount += size;
      // copied now: the caller may change its buffer before its turn comes
      const bytes = ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength).slice()
        : data instanceof ArrayBuffer ? new Uint8Array(data.slice(0)) : null;
      this.#next(async () => {
        if (typeof data === "string") await invoke("socket_text", { id: this.#id, text: data });
        else await invoke("socket_bytes", bytes ?? new Uint8Array(await data.arrayBuffer()), { headers: { socket: String(this.#id) } });
      }).finally(() => { this.bufferedAmount -= size; });
    }

    close(code = 1000, reason = "") {
      if (code !== 1000 && !(code >= 3000 && code <= 4999)) throw new DOMException("The code must be 1000 or 3000 to 4999", "InvalidAccessError");
      if (this.readyState >= 2) return;
      const wasOpen = this.readyState === 1;
      this.readyState = 2;
      if (wasOpen) this.#next(() => invoke("socket_close", { id: this.#id, code, reason }));
      else queueMicrotask(() => this.#end(1006, ""));
    }

    #next(step) {
      return (this.#line = this.#line.then(step).catch(() => {}));
    }

    #take(got) {
      if (got instanceof ArrayBuffer) this.emit(new MessageEvent("message", { data: this.binaryType === "blob" ? new Blob([got]) : got }));
      else if (got.kind === "text") this.emit(new MessageEvent("message", { data: got.text }));
      else this.#end(got.code, got.text);
    }

    #end(code, reason) {
      if (this.readyState === 3) return;
      this.readyState = 3;
      this.emit(new CloseEvent("close", { code, reason, wasClean: code !== 1006 }));
    }
  }

  // An address elsewhere keeps the browser's own class, which the page's content policy decides about.
  const forOurs = (Plain, Shell) => new Proxy(Plain, {
    construct: (Target, [address, option]) => {
      const url = new URL(address, location.href);
      return isOurs(url) ? new Shell(url, option) : new Target(address, option);
    },
  });
  window.WebSocket = forOurs(window.WebSocket, ShellSocket);
  window.EventSource = forOurs(window.EventSource, ShellEventSource);
})();
