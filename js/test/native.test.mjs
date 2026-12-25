// azu-native.js in a page of plain objects, with a fake shell in place of Tauri's `invoke`.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source = readFileSync(new URL("../azu-native.js", import.meta.url), "utf8");
// events of the browser that Node does not have
globalThis.ProgressEvent ??= class extends Event {};
globalThis.CloseEvent ??= class extends Event {
  constructor(type, init) { super(type); Object.assign(this, init); }
};
const soon = () => new Promise((done) => setTimeout(done, 5));

/** Loads the script in a page of its own. *answers* maps a command to what the shell does. */
function page(answers = {}, platform = "Linux x86_64") {
  const calls = [], fetched = [], sent = [], asked = [];
  class XMLHttpRequest extends EventTarget {
    open(method, path, later) { this.asks = later === false && `${method} ${path}`; }
    abort() { this.aborted = true; }
    setRequestHeader(name, value) { (this.headers ??= {})[name] = value; }
    send(body) {
      if (!this.asks) return void sent.push({ body, headers: this.headers ?? {} });
      asked.push([this.asks, body]);
      this.responseText = String(body === "yes?");
    }
  }
  class Channel { onmessage = null; }
  const invoke = async (name, given, options) => {
    calls.push({ name, given, options });
    return answers[name]?.(given, options);
  };
  const plain = class { static CLOSED = 3; constructor(url) { this.plain = String(url); } };
  const globals = {
    navigator: { platform }, alert: "the browser's", confirm: "the browser's",
    location: { href: "app://localhost/posts/", host: "localhost", origin: "app://localhost" },
    XMLHttpRequest, WebSocket: plain, EventSource: plain, __TAURI__: { core: { invoke, Channel } },
    fetch: async (input, init) => { fetched.push({ input, init }); return new Response("plain"); },
  };
  globals.window = globals.top = globals;
  const names = ["window", "location", "navigator", "XMLHttpRequest"];
  new Function(...names, source)(...names.map((name) => globals[name]));
  return { page: globals, calls, fetched, sent, asked, named: (name) => calls.filter((call) => call.name === name) };
}

test("files and forms are sent as bytes with their type; other bodies are left alone", async () => {
  const { page: at, fetched } = page();
  await at.fetch("/a", { method: "POST", body: new Blob(["hi"], { type: "text/csv" }) });
  assert.deepEqual([...fetched[0].init.body], [104, 105]);
  assert.equal(fetched[0].init.headers.get("Content-Type"), "text/csv");

  const form = new FormData();
  form.set("logo", new File(["x"], "é.png"));
  await at.fetch("/a", { method: "POST", body: form, headers: { "X-CSRF-Token": "t" } });
  assert.match(fetched[1].init.headers.get("Content-Type"), /^multipart\/form-data; boundary=/);
  assert.equal(fetched[1].init.headers.get("X-CSRF-Token"), "t");

  const init = { method: "POST", body: "{}" };
  await at.fetch("/a", init);
  assert.equal(fetched[2].init, init);
});

test("XMLHttpRequest sends bytes, keeps a type that was set, and can be aborted before it is sent", async () => {
  const { page: at, sent } = page();
  const one = new at.XMLHttpRequest();
  one.open("POST", "/a");
  one.send(new Blob(["hi"], { type: "text/csv" }));
  const two = new at.XMLHttpRequest();
  two.open("POST", "/a");
  two.setRequestHeader("Content-Type", "text/plain");
  two.send(new Blob(["yo"], { type: "text/csv" }));
  const three = new at.XMLHttpRequest();
  let ended = false;
  three.addEventListener("abort", () => { ended = true; });
  three.open("POST", "/a");
  three.send(new Blob(["no"]));
  three.abort();
  await soon();
  assert.deepEqual(sent.map(({ headers }) => headers["Content-Type"]), ["text/csv", "text/plain"]);
  assert.ok(ended);
});

test("a socket opens, keeps the order of what it sends and gets, and ends with the app's code", async () => {
  const { page: at, named, calls } = page({
    socket_open: ({ events }) => { queueMicrotask(() => events.onmessage({ kind: "text", text: "early" })); return { id: 7, protocol: "" }; },
    socket_text: soon,
  });
  const socket = new at.WebSocket("ws://localhost/live?x=1");
  const log = [];
  for (const type of ["open", "message", "close"]) socket[`on${type}`] = (event) => log.push([type, event.data ?? event.code]);
  assert.throws(() => socket.send("too soon"), { name: "InvalidStateError" });
  await soon();
  assert.equal(named("socket_open")[0].given.path, "/live?x=1");
  const buffer = new Uint8Array([1, 2, 3]);
  socket.send("a");
  socket.send(buffer.subarray(1));
  buffer.fill(9);
  assert.equal(socket.bufferedAmount, 3);
  await soon(); await soon();
  assert.deepEqual(calls.slice(1).map(({ name }) => name), ["socket_text", "socket_bytes"]);
  assert.deepEqual([...calls[2].given], [2, 3]);
  assert.equal(calls[2].options.headers.socket, "7");
  assert.equal(socket.bufferedAmount, 0);
  const { events } = named("socket_open")[0].given;
  events.onmessage(new Uint8Array([5]).buffer);
  events.onmessage({ kind: "close", code: 4001, text: "done" });
  assert.deepEqual(log.map(([type]) => type), ["open", "message", "message", "close"]);
  assert.equal(log[1][1], "early");
  assert.ok(log[2][1] instanceof Blob);
  assert.equal(log[3][1], 4001);
  assert.equal(socket.readyState, at.WebSocket.CLOSED);
});

test("a refused socket fails and closes; one elsewhere is the browser's", async () => {
  const { page: at } = page({ socket_open: () => { throw "403"; } });
  const socket = new at.WebSocket("/live");
  const log = [];
  socket.onerror = () => log.push("error");
  socket.addEventListener("close", (event) => log.push(event.code));
  await soon();
  assert.deepEqual(log, ["error", 1006]);
  assert.equal(new at.WebSocket("wss://example.com/x").plain, "wss://example.com/x");
});

test("an event stream is read as it arrives, split anywhere", async () => {
  let events;
  const { page: at, named } = page({
    stream_open: (given) => { events = given.events; return { id: 3, status: 200, headers: [["content-type", "text/event-stream"]] }; },
  });
  const source = new at.EventSource("/events");
  const got = [];
  source.onmessage = (event) => got.push([event.data, event.lastEventId]);
  source.addEventListener("tick", (event) => got.push(["tick", event.data]));
  await soon();
  const bytes = new TextEncoder().encode(": hi\r\nid: 4\r\ndata: é\r\ndata: two\r\n\r\nevent: tick\ndata: 1\n\n");
  for (const byte of bytes) events.onmessage(new Uint8Array([byte]).buffer);
  await soon();
  assert.deepEqual(got, [["é\ntwo", "4"], ["tick", "1"]]);
  source.close();
  await soon();
  assert.equal(named("stream_close")[0].given.id, 3);
  assert.equal(source.readyState, 2);
});

test("an event stream that ends is asked for again with the last id; a refused one is not", async () => {
  let opened = 0;
  const { page: at, named } = page({
    stream_open: ({ events }) => {
      opened += 1;
      queueMicrotask(() => {
        events.onmessage(new TextEncoder().encode("retry: 1\nid: 9\ndata: x\n\n").buffer);
        events.onmessage({ kind: "end" });
      });
      return { id: opened, status: opened < 3 ? 200 : 403, headers: [["content-type", "text/event-stream"]] };
    },
  });
  const source = new at.EventSource("/events");
  for (let turn = 0; turn < 10; turn += 1) await soon();
  assert.equal(opened, 3);
  assert.ok(named("stream_open")[1].given.headers.some(([name, value]) => name === "last-event-id" && value === "9"));
  assert.equal(source.readyState, 2);
});

test("fetch of an event stream can be aborted", async () => {
  const { page: at, named, fetched } = page({ stream_open: () => ({ id: 1, status: 200, headers: [] }) });
  const stop = new AbortController();
  const answer = await at.fetch("/ask", { method: "POST", body: "{}", headers: { Accept: "text/event-stream" }, signal: stop.signal });
  const reading = answer.body.getReader().read();
  stop.abort();
  await assert.rejects(reading, { name: "AbortError" });
  assert.equal(named("stream_close").length, 1);
  assert.equal(named("stream_open")[0].given.body, "{}");
  assert.equal(fetched.length, 0);
});

test("the page's code runs unchanged in a browser", () => {
  const window = { fetch: 1 };
  window.top = window;
  new Function("window", source)(window);
  assert.equal(window.fetch, 1);
});

test("the shell asks the page's questions on macOS, before the page goes on", () => {
  const { page: at, asked } = page({}, "MacIntel");
  assert.equal(at.confirm("yes?"), true);
  assert.equal(at.confirm("no?"), false);
  assert.equal(at.alert("done"), undefined);
  assert.deepEqual(asked, [["POST /_azu/confirm", "yes?"], ["POST /_azu/confirm", "no?"], ["POST /_azu/alert", "done"]]);
  assert.equal(page().page.confirm, "the browser's");
});
