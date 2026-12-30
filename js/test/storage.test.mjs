// azu-storage.js in a happy-dom page, with a fake app (fetch) and a fake storage service (XMLHttpRequest).
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { beforeEach, describe, it } from "node:test";
import { Window } from "happy-dom";

const window = new Window({ url: "http://localhost/" });
for (const name of ["document", "location", "CustomEvent"]) Object.defineProperty(globalThis, name, { value: window[name], configurable: true, writable: true });
globalThis.window = window;

let asked, stored, refuse, address, alerts, hold;
globalThis.fetch = async (url, options) => {
  asked.push({ url, headers: options.headers, ...JSON.parse(options.body) });
  await hold;
  if (refuse.ask) return new Response(refuse.ask.body, { status: refuse.ask.status });
  return Response.json({ signed_id: `id-${asked.length}`, url: address, headers: { "Content-Type": "text/plain" } }, { status: 201 });
};
globalThis.XMLHttpRequest = class extends EventTarget {
  upload = new EventTarget();
  headers = {};
  open(method, url) { Object.assign(this, { method, url }); }
  setRequestHeader(name, value) { this.headers[name] = value; }
  send(body) {
    stored.push({ method: this.method, url: this.url, headers: this.headers, body });
    queueMicrotask(() => {
      this.upload.dispatchEvent(Object.assign(new Event("progress"), { loaded: 2 }));
      this.status = refuse.put ?? 204;
      this.dispatchEvent(new Event(this.status ? "load" : "error"));
    });
  }
};
window.alert = (text) => alerts.push(text);

const { checksum, upload } = await import("../azu-storage.js");
const file = (content = "pixels", name = "me.txt") => new File([content], name, { type: "text/plain" });
const settled = () => new Promise((done) => setTimeout(done, 20));

/** A form with files chosen in its inputs, and what it sent. */
function page(files, attributes = "", more = "") {
  document.body.innerHTML = `<form action="/save"><input type="file" name="avatar" data-direct-upload="/direct_uploads" ${attributes}>${more}<button name="go" value="1">Save</button></form>`;
  const form = document.querySelector("form"), input = form.querySelector("input"), sends = [], events = [];
  Object.defineProperty(input, "files", { value: files, configurable: true });
  form.addEventListener("submit", (event) => {
    event.preventDefault();
    sends.push({ fields: Array.from(form.elements).filter((field) => field.name && !field.disabled && field.type !== "submit").map((field) => [field.name, field.value]), submitter: event.submitter });
  });
  for (const name of ["start", "progress", "done", "error"]) document.addEventListener(`azu-upload:${name}`, (event) => { if (event.target === input) events.push([name, event.detail]); });
  return { form, input, sends, events, button: form.querySelector("button") };
}

beforeEach(() => {
  asked = []; stored = []; alerts = []; refuse = {}; hold = undefined;
  address = "/files/upload?token=x";
  document.head.innerHTML = '<meta name="_csrf" content="secret">';
});

describe("checksum", () => {
  it("is the MD5 at every length around a block, and across chunks", async () => {
    for (const size of [0, 1, 3, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 129, 191, 192, 193, 1000, 4096]) {
      const bytes = Buffer.from(Array.from({ length: size }, (_, i) => (i * 31 + size) & 255));
      const expected = createHash("md5").update(bytes).digest("base64");
      for (const chunk of [64, 128, undefined]) assert.equal(await checksum(new Blob([bytes]), chunk), expected, `${size} bytes, chunk ${chunk}`);
    }
  });

  it("counts more than 2^32 bits", async () => {
    // Not a real file of 513 MB: the same zeros for each chunk
    const size = 513 * 1024 * 1024, zeros = new Uint8Array(2 * 1024 * 1024);
    const long = { size, slice: (from, to = size) => ({ arrayBuffer: async () => zeros.buffer.slice(0, to - from) }) };
    const hash = createHash("md5");
    for (let left = size; left > 0; left -= zeros.length) hash.update(zeros.subarray(0, Math.min(left, zeros.length)));
    assert.equal(await checksum(long), hash.digest("base64"));
  });
});

describe("upload", () => {
  it("describes the file, sends it, and answers the signed id", async () => {
    const seen = [];
    assert.equal(await upload(file(), { url: "/direct_uploads", onProgress: (...at) => seen.push(at) }), "id-1");
    const { headers, ...described } = asked[0];
    assert.deepEqual(described, { url: "/direct_uploads", filename: "me.txt", content_type: "text/plain", byte_size: 6, checksum: "05mEggjai4CjBq8P1iuwPw==" });
    assert.equal(headers["X-CSRF-TOKEN"], "secret");
    assert.deepEqual([stored[0].method, stored[0].url], ["PUT", address]);
    assert.deepEqual(stored[0].headers, { "Content-Type": "text/plain", "X-CSRF-TOKEN": "secret" });
    assert.deepEqual(seen, [[2, 6]]);
  });

  it("tells the CSRF token to no other origin", async () => {
    for (const other of ["https://bucket.example/x", "//localhost.example/x", "http://localhost:81/x"]) {
      address = other;
      await upload(file(), { url: "/direct_uploads", csrfToken: "given" });
      assert.deepEqual(stored.at(-1).headers, { "Content-Type": "text/plain" }, other);
    }
    assert.equal(asked[0].headers["X-CSRF-TOKEN"], "given");
  });

  it("says why it failed", async () => {
    refuse.ask = { status: 422, body: "too big" };
    await assert.rejects(upload(file(), { url: "/d" }), { name: "UploadError", status: 422, body: "too big" });
    refuse.ask = { status: 200, body: "<h1>Sign in</h1>" };
    await assert.rejects(upload(file(), { url: "/d" }), { name: "UploadError", status: 200 });
    assert.equal(stored.length, 0);
    refuse = { put: 403 };
    await assert.rejects(upload(file(), { url: "/d" }), { name: "UploadError", status: 403 });
    refuse = { put: 0 };
    await assert.rejects(upload(file(), { url: "/d" }), { name: "UploadError", status: 0 });
  });
});

describe("a form", () => {
  it("is sent once, with the ids in place of the files, by the button that was pressed", async () => {
    const { form, input, sends, events, button } = page([file("a"), file("b")], "multiple");
    form.requestSubmit(button);
    form.requestSubmit(button);
    assert.equal(form.getAttribute("aria-busy"), "true");
    assert.equal(sends.length, 0);
    await settled();
    assert.equal(sends.length, 1);
    assert.deepEqual(sends[0].fields, [["avatar", "id-1"], ["avatar", "id-2"]]);
    assert.equal(sends[0].submitter, button);
    assert.deepEqual(events.map(([name]) => name), ["start", "progress", "done", "start", "progress", "done"]);
    assert.equal(input.disabled, false);
    assert.equal(form.hasAttribute("aria-busy"), false);
  });

  it("sent again does not upload the same file again, and replaces the ids", async () => {
    const { form, input, sends } = page([file()]);
    form.requestSubmit();
    await settled();
    form.requestSubmit();
    await settled();
    assert.equal(asked.length, 1);
    assert.deepEqual(sends[1].fields, [["avatar", "id-1"]]);
    Object.defineProperty(input, "files", { value: [], configurable: true });
    form.requestSubmit();
    assert.deepEqual(sends[2].fields.filter(([, value]) => value), []);
  });

  it("is not sent when an upload fails, says so, and can be tried again", async () => {
    const { form, input, sends, events } = page([file("a", "a.txt"), file("b", "b.txt")]);
    refuse.put = 500;
    form.requestSubmit();
    await settled();
    assert.equal(sends.length, 0);
    assert.equal(events.at(-1)[0], "error");
    assert.equal(events.at(-1)[1].error.status, 500);
    assert.deepEqual(alerts, ["a.txt: The file was not stored"]);
    assert.equal(input.disabled, false);

    input.addEventListener("azu-upload:error", (event) => event.preventDefault());
    form.requestSubmit();
    await settled();
    assert.equal(alerts.length, 1);

    refuse = {};
    form.requestSubmit();
    await settled();
    assert.equal(sends.length, 1);
  });

  it("without files, or without the attribute, is left alone", async () => {
    const { form, sends } = page([]);
    form.requestSubmit();
    assert.equal(sends.length, 1);
    const other = page([file()]);
    other.input.removeAttribute("data-direct-upload");
    other.form.requestSubmit();
    assert.equal(other.sends.length, 1);
    assert.equal(asked.length, 0);
  });

  it("takes the token of its own field", async () => {
    const { form } = page([file()], "", '<input type="hidden" name="_csrf" value="of the form">');
    document.head.innerHTML = "";
    form.requestSubmit();
    await settled();
    assert.equal(asked[0].headers["X-CSRF-TOKEN"], "of the form");
  });
});

it("azu-storage-global.d.ts declares every member of window.AzuStorage", () => {
  const typings = readFileSync(new URL("../azu-storage-global.d.ts", import.meta.url), "utf8");
  for (const member of Object.keys(window.AzuStorage)) assert.match(typings, new RegExp(`^  ${member}:`, "m"));
});
