// Direct uploads: sends the files of a form to the storage service itself, before the form is sent.
//
//   <input type="file" name="avatar" data-direct-upload="/direct_uploads">
//
// On submit each file goes to the address that the endpoint gives (Azu::Storage.direct_upload!), and the form is then
// sent with the signed ids in place of the files. It needs no set-up, and works in a form that Spark handles.
// Built by js/build.mjs into src/azu/storage/client/azu_storage.js, which Azu::Storage.app serves.

const CHUNK = 2 * 1024 * 1024;

// ---- MD5 (RFC 1321): browsers have none, and the services check it ------------------------

const SHIFTS = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];
const SINES = Int32Array.from({ length: 64 }, (_, i) => Math.floor(Math.abs(Math.sin(i + 1)) * 2 ** 32) | 0);

function md5Blocks(state, bytes) {
  const words = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const x = new Int32Array(16);
  for (let start = 0; start < bytes.length; start += 64) {
    for (let i = 0; i < 16; i++) x[i] = words.getInt32(start + i * 4, true);
    let [a, b, c, d] = state;
    for (let i = 0; i < 64; i++) {
      const round = i >> 4;
      let mix, word;
      if (round === 0) { mix = (b & c) | (~b & d); word = i; }
      else if (round === 1) { mix = (d & b) | (~d & c); word = (5 * i + 1) & 15; }
      else if (round === 2) { mix = b ^ c ^ d; word = (3 * i + 5) & 15; }
      else { mix = c ^ (b | ~d); word = (7 * i) & 15; }
      const sum = (a + mix + SINES[i] + x[word]) | 0;
      const by = SHIFTS[round * 4 + (i & 3)];
      a = d; d = c; c = b;
      b = (b + ((sum << by) | (sum >>> (32 - by)))) | 0;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d;
  }
}

/**
 * The MD5 of a file in Base64, as `Azu::Storage.checksum`. Reads a chunk at a time, so a long file is never in memory.
 * @param {Blob} file
 * @param {number} [chunk] bytes to read at once, a multiple of 64
 * @returns {Promise<string>}
 */
export async function checksum(file, chunk = CHUNK) {
  const state = Int32Array.of(0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476);
  const whole = file.size - (file.size % 64);
  for (let at = 0; at < whole; at += chunk) {
    md5Blocks(state, new Uint8Array(await file.slice(at, Math.min(at + chunk, whole)).arrayBuffer()));
  }
  const rest = new Uint8Array(await file.slice(whole).arrayBuffer());
  const last = new Uint8Array(rest.length < 56 ? 64 : 128);
  last.set(rest);
  last[rest.length] = 0x80;
  const length = new DataView(last.buffer);
  length.setUint32(last.length - 8, (file.size * 8) >>> 0, true);
  length.setUint32(last.length - 4, Math.floor(file.size / 2 ** 29), true);
  md5Blocks(state, last);
  const digest = new DataView(new ArrayBuffer(16));
  state.forEach((word, i) => digest.setInt32(i * 4, word, true));
  return btoa(String.fromCharCode(...new Uint8Array(digest.buffer)));
}

// ---- one file ---------------------------------------------------------------------------

/** What went wrong with an upload. */
export class UploadError extends Error {
  /**
   * @param {string} message
   * @param {number} [status] of the answer that refused it; 0 without an answer
   * @param {string} [body] of that answer, when it came from your endpoint
   */
  constructor(message, status = 0, body = "") {
    super(message);
    this.name = "UploadError";
    this.status = status;
    this.body = body;
  }
}

// The token of `csrf_metatag`, for this app only: a bucket must not learn it.
function csrfHeaders(url, token) {
  token ??= document.querySelector('meta[name="_csrf"]')?.content;
  return token && new URL(url, location.href).origin === location.origin ? { "X-CSRF-TOKEN": token } : {};
}

async function ask(url, file, token) {
  const body = JSON.stringify({ filename: file.name, content_type: file.type, byte_size: file.size, checksum: await checksum(file) });
  let answer, text;
  try {
    answer = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json", Accept: "application/json", ...csrfHeaders(url, token) },
      body,
    });
    text = await answer.text();
  } catch { throw new UploadError("The app could not be reached"); }
  if (!answer.ok) throw new UploadError("The file was refused", answer.status, text);
  try {
    const { signed_id, url: address, headers } = JSON.parse(text);
    if (signed_id && address) return { signed_id, address, headers };
  } catch { /* a page, such as that of a sign-in, is no answer */ }
  throw new UploadError("The app did not say where to send the file", answer.status, text);
}

// XMLHttpRequest and not fetch, which does not say how much it has sent.
function put(address, headers, file, progress) {
  return new Promise((resolve, reject) => {
    const request = new XMLHttpRequest();
    request.open("PUT", address);
    for (const [name, value] of Object.entries(headers)) request.setRequestHeader(name, value);
    request.upload.addEventListener("progress", (event) => progress(event.loaded, file.size));
    request.addEventListener("load", () => {
      if (request.status >= 200 && request.status < 300) resolve();
      else reject(new UploadError("The file was not stored", request.status));
    });
    for (const failure of ["error", "abort", "timeout"]) {
      request.addEventListener(failure, () => reject(new UploadError("The storage service could not be reached")));
    }
    request.send(file);
  });
}

/**
 * Sends one file to the storage service and answers the signed id to attach it by.
 * @param {File} file
 * @param {{url: string, onProgress?: (loaded: number, total: number) => void, csrfToken?: string}} options `url` is your
 *   endpoint that calls `Azu::Storage.direct_upload!`; `csrfToken` is that of `csrf_metatag` unless you give one
 * @returns {Promise<string>} the signed id; rejects with an `UploadError`
 */
export async function upload(file, { url, onProgress = () => {}, csrfToken }) {
  const { signed_id, address, headers = {} } = await ask(url, file, csrfToken);
  await put(address, { ...headers, ...csrfHeaders(address, csrfToken) }, file, onProgress);
  return signed_id;
}

// ---- forms ------------------------------------------------------------------------------

const busy = new WeakSet(); // forms whose files are on their way
const passing = new WeakSet(); // forms that are sent with their ids now
const sent = new WeakMap(); // the signed id of a file that arrived, for a form that is sent again

function tell(input, name, detail, cancelable = false) {
  return input.dispatchEvent(new CustomEvent(`azu-upload:${name}`, { bubbles: true, cancelable, detail }));
}

async function uploadFrom(input, file, token) {
  if (sent.has(file)) return sent.get(file);
  tell(input, "start", { file });
  try {
    const onProgress = (loaded, total) => tell(input, "progress", { file, loaded, total });
    const id = await upload(file, { url: input.dataset.directUpload, onProgress, csrfToken: token });
    sent.set(file, id);
    tell(input, "done", { file, signedId: id });
    return id;
  } catch (error) {
    throw Object.assign(error, { input, file });
  }
}

function hide(input, id) {
  const field = document.createElement("input");
  field.type = "hidden";
  field.name = input.name;
  field.value = id;
  field.dataset.directUploadId = "";
  input.before(field);
  if (input.getAttribute("form")) field.setAttribute("form", input.getAttribute("form"));
}

async function send(form, submitter, inputs) {
  busy.add(form);
  form.setAttribute("aria-busy", "true");
  const files = inputs.map((input) => Array.from(input.files));
  // Nobody chooses another file now, and the form is sent without them
  inputs.forEach((input) => { input.disabled = true; });
  let failure;
  try {
    const token = form.querySelector('input[name="_csrf"]')?.value;
    const ids = [];
    for (const [i, input] of inputs.entries()) {
      for (const file of files[i]) ids.push([input, await uploadFrom(input, file, token)]);
    }
    ids.forEach(([input, id]) => hide(input, id));
    if (form.isConnected) {
      passing.add(form);
      form.requestSubmit(submitter?.form === form ? submitter : undefined);
    }
  } catch (error) {
    failure = error;
  } finally {
    // The browser has read the fields by now
    passing.delete(form);
    busy.delete(form);
    form.removeAttribute("aria-busy");
    inputs.forEach((input) => { input.disabled = false; });
  }
  if (!failure) return;
  const { input, file } = failure;
  if (!input) throw failure;
  if (tell(input, "error", { file, error: failure }, true)) window.alert(`${file.name}: ${failure.message}`);
}

function submitted(event) {
  const form = event.target;
  if (passing.has(form) || event.defaultPrevented) return;
  const uploading = busy.has(form);
  const inputs = Array.from(form.elements).filter((field) => field.type === "file" && field.dataset.directUpload && !field.disabled && field.files.length > 0);
  if (!uploading) Array.from(form.elements).forEach((field) => { if ("directUploadId" in field.dataset) field.remove(); });
  if (!uploading && inputs.length === 0) return;
  event.preventDefault();
  event.stopImmediatePropagation();
  if (!uploading) send(form, event.submitter, inputs);
}

if (!window.AzuStorage) {
  window.AzuStorage = { upload, checksum };
  // Before every other listener: Spark's, on the document too, hears it when it bubbles
  window.addEventListener("submit", submitted, true);
}
