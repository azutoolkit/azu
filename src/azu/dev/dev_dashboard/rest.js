/*
 * The REST Client tab of the Azu development dashboard. The browser sends the request itself, to this app only, so it goes
 * through the real handler chain. Vanilla JS, no dependencies; `dashboard.js` calls it with its own helpers.
 *
 *   routes    the app's routes and the recent requests, narrowed by the filter; one is filled in from its contract
 *             (`<dashboard>/example.json`)
 *   request   path values, query and headers in rows; the body in the editor (`editor.js`) with JSON's colours, its
 *             mistakes underlined, and the fields of the contract to suggest
 *   response  shown as it arrives, then in colours with parts to fold; its headers, and a page in a closed-off frame
 *
 * JSON is indented token by token, never parsed and written again: that would change numbers over 2^53.
 * What is received is written with textContent, never innerHTML.
 */
window.azdJSON = (() => {
  'use strict';

  const TOKEN = /(?<text>"(?:\\[^\n]|[^"\\\n])*"?)|(?<number>-?\d[\d.eE+-]*)|(?<word>[\p{L}_$][\p{L}\p{N}_$]*)|(?<mark>[{}[\],:])|(?<space>\s+)|(?<other>[^])/gu;

  function tokens(text) {
    const found = [];
    for (const match of text.matchAll(TOKEN)) {
      const [kind] = Object.entries(match.groups).find(([, value]) => value !== undefined);
      found.push({ piece: match[0], kind, at: match.index });
    }
    let next = null;
    for (let i = found.length - 1; i >= 0; i -= 1) { // a text before a colon is a name
      if (found[i].kind === 'text' && next === ':') found[i].kind = 'name';
      if (found[i].kind !== 'space') next = found[i].piece;
    }
    return found;
  }

  const COLOURS = { text: 'text', name: 'column', number: 'number' };
  const colour = ({ piece, kind }) => COLOURS[kind] || (/^(?:true|false|null)$/.test(piece) ? 'keyword' : '');

  // The first mistake in the text, as { error, at, length }, or null.
  function mistake(text) {
    const rest = tokens(text).filter(({ kind }) => kind !== 'space');
    let i = 0;
    const wrong = (error, token = rest[i]) => ({ error: token ? error : 'The JSON ends too early', at: token ? token.at : Math.max(text.trimEnd().length - 1, 0), length: token?.piece.length || 1 });
    const valid = ({ piece }) => { try { JSON.parse(piece); return true; } catch { return false; } };
    const open = []; // the closing marks that are waited for
    let state = 'value';
    for (; i < rest.length; i += 1) {
      const token = rest[i];
      const { piece, kind } = token;
      if (state === 'end') return wrong('Nothing may follow the value');
      if (state === 'name' || state === 'first name') {
        if (piece === '}' && state === 'first name') state = 'close';
        else if (piece === '}') return wrong('A comma may not come before }');
        else if (kind !== 'name' && kind !== 'text') return wrong('A name in double quotes goes here');
        else if (!valid(token)) return wrong('This name is not closed, or holds a wrong escape');
        else if (rest[i + 1]?.piece !== ':') { i += 1; return wrong('A colon goes after the name'); }
        else { i += 1; state = 'value'; continue; }
      } else if (state === 'after') {
        if (piece === ',') { state = open.at(-1) === '}' ? 'name' : 'value'; continue; }
        if (piece !== open.at(-1)) return wrong(`A comma or ${open.at(-1)} goes here`);
        state = 'close';
      } else if (piece === '{') { open.push('}'); state = 'first name'; continue;
      } else if (piece === '[') { open.push(']'); state = 'first value'; continue;
      } else if (piece === ']' && state === 'first value') state = 'close';
      else if (piece === ']' && open.at(-1) === ']') return wrong('A comma may not come before ]');
      else if (kind === 'mark') return wrong('A value goes here');
      else if (!valid(token)) return wrong(kind === 'text' ? 'This text is not closed, or holds a wrong escape' : `${piece} is not a JSON value`);
      if (state === 'close') open.pop();
      state = open.length ? 'after' : 'end';
    }
    return state === 'end' ? null : wrong('');
  }

  // The lines of the text, indented: each a list of [piece, kind].
  function indented(text) {
    const list = tokens(text).filter(({ kind }) => kind !== 'space');
    const result = [[]];
    let depth = 0;
    const put = (piece, kind = '') => result.at(-1).push([piece, kind]);
    const line = () => { result.push([]); if (depth) put('  '.repeat(depth)); };
    list.forEach((token, i) => {
      const { piece } = token;
      const next = list[i + 1]?.piece;
      const before = list[i - 1]?.piece;
      if (piece === '{' || piece === '[') {
        put(piece);
        if (next !== '}' && next !== ']') { depth += 1; line(); }
      } else if (piece === '}' || piece === ']') {
        if (before !== '{' && before !== '[') { depth -= 1; line(); }
        put(piece);
      } else if (piece === ',') { put(piece); line();
      } else put(piece === ':' ? ': ' : piece, colour(token));
    });
    return result;
  }
  const written = (list) => list.map((line) => line.map(([piece]) => piece).join('')).join('\n');

  return { tokens, colour, mistake, indented, written };
})();

window.azdRest = (helpers) => {
  'use strict';

  const { $, $$, callTool, node, output, resultTable, remember, readHistory, toast, copyText } = helpers;

  const SHOWN = 1000000; // characters of a response that are shown
  const COLOURED = 5000; // lines of a response that get colours and folds
  const TYPES = { json: 'application/json', form: 'application/x-www-form-urlencoded', text: 'text/plain' };
  const field = (name) => $(`#azd-rest-${name}`);
  const bodiless = (method) => method === 'GET' || method === 'HEAD';

  const { tokens, colour, mistake, indented, written } = window.azdJSON;

  // ---------- the body's editor ----------
  let fields = []; // of the contract: { name, value }

  const type = () => field('type').value;
  const language = {
    * parts(text) {
      if (type() !== 'json') { yield [text, '']; return; }
      for (const token of tokens(text)) yield [token.piece, colour(token)];
    },
    candidates(text, caret, asked) {
      const [word] = text.slice(0, caret).match(/[\p{L}_][\p{L}\p{N}_]*$/u) || [''];
      if (type() !== 'json' || (!word && !asked)) return { items: [], start: caret };
      const before = tokens(text.slice(0, caret - word.length)).filter(({ kind }) => kind !== 'space').at(-1)?.piece;
      if (before === ':' || before === '[') return window.azdEditor.match([{ name: 'true' }, { name: 'false' }, { name: 'null' }], word, caret - word.length);
      const used = new Set(tokens(text).filter(({ kind }) => kind === 'name').map(({ piece }) => piece));
      const pool = fields.filter(({ name }) => !used.has(JSON.stringify(name))).map(({ name, value }) => ({ name, note: value.slice(0, 40), insert: `${JSON.stringify(name)}: ${value}`, within: true }));
      return window.azdEditor.match(pool, word, caret - word.length);
    },
    insert: ({ name, insert = name }) => insert,
    check(text) {
      if (type() !== 'json') return null;
      const found = mistake(text);
      if (!found) return { good: true, words: 'Valid JSON' };
      const before = text.slice(0, found.at);
      return { problem: {
        error: found.error, offset: [...before].length, length: [...text.slice(found.at, found.at + found.length)].length,
        line: before.split('\n').length, column: [...before.slice(before.lastIndexOf('\n') + 1)].length + 1,
      } };
    },
    run: () => send(),
    indents: true,
  };
  const editor = window.azdEditor(helpers, 'azd-rest-body', language);

  function format() {
    const text = editor.text();
    if (type() !== 'json' || !text.trim()) return;
    if (mistake(text)) editor.judge(language.check);
    else editor.fill(written(indented(text)));
  }

  // ---------- rows: query, headers ----------
  function row(kind, name = '', value = '', on = true) {
    const line = node('div', '', 'azd-rest-row');
    const what = kind === 'query' ? 'parameter' : 'header';
    const check = document.createElement('input');
    Object.assign(check, { type: 'checkbox', checked: on });
    check.setAttribute('aria-label', `Send this ${what}`);
    const [first, second] = [name, value].map((text, i) => {
      const input = document.createElement('input');
      Object.assign(input, { type: 'text', value: text, placeholder: i ? 'value' : 'name', className: 'azd-input azd-mono', autocomplete: 'off', spellcheck: false });
      input.setAttribute('aria-label', `${i ? 'Value' : 'Name'} of the ${what}`);
      return input;
    });
    if (kind === 'headers') first.setAttribute('list', 'azd-rest-header-names');
    const remove = node('button', '×', 'azd-rest-remove');
    remove.type = 'button';
    remove.dataset.action = 'rest-remove';
    remove.setAttribute('aria-label', `Remove this ${what}`);
    line.append(check, first, second, remove);
    return line;
  }

  function fillRows(kind, pairs) {
    field(kind).replaceChildren(...pairs.map(([name, value]) => row(kind, name, value)), row(kind));
  }

  const rows = (kind) => $$('.azd-rest-row', field(kind)).map((line) => {
    const [on, name, value] = $$('input', line);
    return { on: on.checked, name: name.value.trim(), value: value.value.trim() };
  }).filter(({ on, name }) => on && name).map(({ name, value }) => [name, value]);

  // There is always an empty row to write in.
  function spareRow(kind) {
    const last = field(kind).lastElementChild;
    if (!last || $$('input[type="text"]', last).some((input) => input.value)) field(kind).append(row(kind));
  }

  const pairs = (text) => text.split('\n').filter((line) => line.trim()).map((line) => {
    const at = line.indexOf('=');
    return at < 0 ? [line.trim(), ''] : [line.slice(0, at).trim(), line.slice(at + 1).trim()];
  });

  // One field per `:param` or `*glob` in the path; values already typed stay.
  function renderPathValues(values = {}) {
    const box = field('params');
    const typed = pathValues();
    const names = [...field('path').value.matchAll(/\/([:*]\w+)/g)].map((found) => found[1]);
    box.replaceChildren(...names.map((name) => {
      const label = node('label', '', 'azd-rest-param');
      const input = document.createElement('input');
      Object.assign(input, { id: `azd-rest-param-${name.slice(1)}`, type: 'text', className: 'azd-input azd-mono', value: values[name.slice(1)] ?? typed[name] ?? '', autocomplete: 'off', spellcheck: false });
      input.dataset.param = name;
      label.append(node('span', name, 'azd-mono'), input);
      return label;
    }));
  }
  const pathValues = () => Object.fromEntries($$('[data-param]', field('params')).map((input) => [input.dataset.param, input.value]));

  // ---------- the form ----------
  function showPart(part, { focus = false } = {}) {
    $$('[data-rest-part]').forEach((el) => { el.hidden = el.dataset.restPart !== part; });
    $$('[data-action="rest-part"]').forEach((el) => {
      el.setAttribute('aria-pressed', String(el.dataset.part === part));
      if (focus && el.dataset.part === part) el.focus();
    });
    if (part === 'body') editor.paint(); // hidden, the editor had no height
  }

  // What follows from the form: the address in full, the counts on the parts, the verb's colour.
  function follow() {
    if (!field('path')) return;
    const method = field('method').value;
    field('method').className = `azd-rest-method v-${/^(?:GET|POST|PUT|PATCH|DELETE)$/.test(method) ? method.toLowerCase() : 'other'}`;
    const count = { params: $$('[data-param]', field('params')).length + rows('query').length, headers: rows('headers').length };
    Object.entries(count).forEach(([part, number]) => { $(`[data-count="${part}"]`).textContent = number || ''; });
    const signed = field('signed').checked;
    $('[data-count="who"]').textContent = signed ? field('name').value.trim() || field('name').placeholder : 'nobody';
    field('no-body').hidden = !bodiless(method);
    field('no-body').textContent = `${method} sends no body`;
    try { field('url').textContent = address().href; } catch (error) { field('url').textContent = error.message; }
    markRoute();
  }

  function fill({ method, path, params = {}, query = '', body = '', type: kind = 'json' }) {
    if (method) field('method').value = method;
    if (path) field('path').value = path;
    field('type').value = TYPES[kind] ? kind : 'json';
    fillRows('query', pairs(query));
    renderPathValues(params);
    editor.fill(body);
    showPart(body || !bodiless(field('method').value) ? 'body' : 'params');
    follow();
  }

  let route = ''; // the one that was picked
  let access = '';
  let examples = [];

  function forget() {
    route = '';
    access = '';
    fields = [];
    field('access').hidden = true;
    showExamples([]);
  }

  // Fills in a route: its first example and who may call it. What is typed meanwhile is not overwritten.
  async function pick(method, path) {
    forget();
    route = `${method} ${path}`;
    const picked = route;
    fill({ method, path });
    const untouched = () => route === picked && field('path').value === path && !editor.text() && !rows('query').length;
    try {
      const example = await callTool(`example.json?${new URLSearchParams({ method, path })}`);
      if (!untouched()) return;
      showExamples(example.variants);
      field('roles').value = example.roles.join(' ');
      field('scopes').value = example.scopes.join(' ');
      field('mfa').checked = example.mfa;
      access = example.access;
      field('access').textContent = `Who may call it: ${access}`;
      field('access').hidden = false;
      fields = members(example.variants[0].body);
      fill(example.variants[0]);
    } catch { /* a route without a description is filled in by hand */ }
  }

  // The names of an example's body with their values, for the suggestions.
  function members(body) {
    try { return Object.entries(JSON.parse(body)).map(([name, value]) => ({ name, value: JSON.stringify(value) })); } catch { return []; }
  }

  function showExamples(variants) {
    examples = variants;
    const select = field('example');
    select.replaceChildren(select.options[0], ...variants.map((variant, i) => new Option(variant.name, i)));
    select.hidden = !variants.length;
    select.value = variants.length ? '0' : '';
  }

  function tryRoute({ dataset: { verb, path } }) {
    helpers.showTab('rest');
    pick(verb, path);
    $('[data-action="rest-send"]').focus();
  }

  // ---------- the list: routes, recent requests ----------
  function markRoute() {
    const now = `${field('method').value} ${field('path').value}`;
    $$('[data-action="rest-route"]').forEach((el) => {
      if (`${el.dataset.verb} ${el.dataset.path}` === now) el.setAttribute('aria-current', 'true');
      else el.removeAttribute('aria-current');
    });
  }

  function narrow() {
    const wanted = field('filter').value.trim().toLowerCase().split(/\s+/);
    let shown = 0;
    $$('#azd-rest-routes button, #azd-rest-recent button').forEach((el) => {
      el.hidden = !wanted.every((word) => el.dataset.find.includes(word));
      if (!el.hidden) shown += 1;
    });
    field('none').hidden = shown > 0;
  }

  function showRecent() {
    const list = readHistory('rest').filter((entry) => entry?.method && entry.path);
    field('recent-title').hidden = !list.length;
    field('recent').replaceChildren(...list.map((entry, i) => {
      const button = node('button', '', 'azd-rest-route');
      const verb = node('span', entry.method, `azd-rest-verb v-${/^(?:GET|POST|PUT|PATCH|DELETE)$/.test(entry.method) ? entry.method.toLowerCase() : 'other'}`);
      const path = entry.path.replace(/\/[:*](\w+)/g, (all, name) => (entry.params?.[name] ? `/${entry.params[name]}` : all));
      button.type = 'button';
      button.title = `${entry.method} ${path}`;
      Object.assign(button.dataset, { action: 'rest-again', index: i, find: `${entry.method} ${path}`.toLowerCase() });
      button.append(verb, node('span', path, 'azd-rest-path'));
      return button;
    }));
    narrow();
  }

  function again({ dataset: { index } }) {
    const entry = readHistory('rest')[index];
    if (!entry) return;
    forget();
    fill(entry);
  }

  // ---------- the request ----------
  // Who the request is from, for `Dev::SignIn`; ASCII, since it goes in a header.
  function signIn() {
    if (!field('signed').checked) return null;
    const words = (name) => field(name).value.split(/[\s,]+/).filter(Boolean);
    const person = { name: field('name').value.trim(), roles: words('roles'), scopes: words('scopes'), mfa: field('mfa').checked };
    return JSON.stringify(person).replace(/[\u007f-\uffff]/g, (char) => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`);
  }

  function address() {
    const values = pathValues();
    const path = field('path').value.trim().replace(/\/([:*]\w+)/g, (_, name) => {
      if (!values[name]) throw Object.assign(new Error(`Give ${name} a value`), { param: name });
      return `/${name[0] === '*' ? values[name].split('/').map(encodeURIComponent).join('/') : encodeURIComponent(values[name])}`;
    });
    const url = new URL(path, location.origin);
    if (!path.startsWith('/') || url.origin !== location.origin) throw new Error('The path must start with / and stay in this app');
    rows('query').forEach(([name, value]) => url.searchParams.append(name, value));
    return url;
  }

  // The request the form describes; throws with what is wrong with it.
  function request() {
    const method = field('method').value;
    const url = address();
    const headers = new Headers(rows('headers'));
    const person = signIn();
    if (person) {
      headers.set('X-Azu-Sign-In', person);
      headers.set('X-Requested-With', 'azu-dashboard');
    }
    let body = bodiless(method) ? undefined : editor.text() || undefined;
    if (body && type() === 'form') body = new URLSearchParams(pairs(body)).toString();
    if (body && !headers.has('Content-Type')) headers.set('Content-Type', TYPES[type()]);
    return { method, url, headers, body };
  }

  let abort = null;

  function busy(controller) {
    abort = controller;
    $('[data-action="rest-send"]').hidden = !!abort;
    $('[data-action="rest-stop"]').hidden = !abort;
  }

  async function send() {
    if (abort) return;
    const out = field('result');
    const problem = (text) => node('p', text, 'azd-sql-error');
    let asked;
    try {
      asked = request();
    } catch (error) {
      out.replaceChildren(problem(error.message));
      if (error.param) {
        showPart('params');
        field(`param-${error.param.slice(1)}`).focus();
      }
      return;
    }
    remember('rest', {
      method: asked.method, path: field('path').value, query: rows('query').map((pair) => pair.join('=')).join('\n'), body: editor.text(), type: type(),
      params: Object.fromEntries(Object.entries(pathValues()).map(([name, value]) => [name.slice(1), value])),
    });
    showRecent();
    const controller = new AbortController();
    const hadFocus = document.activeElement?.dataset.action === 'rest-send';
    busy(controller);
    if (hadFocus) $('[data-action="rest-stop"]').focus();
    out.replaceChildren(node('p', 'Sending', 'azd-muted'));
    const cookies = field('cookies').checked;
    try {
      if (cookies && field('csrf')?.checked && !['GET', 'HEAD', 'OPTIONS'].includes(asked.method)) {
        const { header, token } = await callTool('csrf.json');
        if (header && !asked.headers.has(header)) asked.headers.set(header, token);
      }
      const started = performance.now();
      const response = await fetch(asked.url, {
        method: asked.method, headers: asked.headers, body: asked.body, cache: 'no-store',
        credentials: cookies ? 'same-origin' : 'omit', signal: controller.signal,
      });
      await showResponse(out, response, started);
    } catch (error) {
      const stopped = error.name === 'AbortError';
      if (!stopped || !$('.azd-rest-answer', out)) out.replaceChildren();
      out.append(stopped ? node('p', 'Stopped', 'azd-muted') : problem(error.message));
    }
    const stopFocused = document.activeElement?.dataset.action === 'rest-stop';
    busy(null);
    if (stopFocused) $('[data-action="rest-send"]').focus();
  }

  // ---------- the response ----------
  const sizeOf = (bytes) => (bytes < 1000 ? `${bytes} B` : bytes < 1e6 ? `${(bytes / 1000).toFixed(1)} kB` : `${(bytes / 1e6).toFixed(1)} MB`);
  const button = (text, onclick, className = 'azd-btn') => {
    const el = node('button', text, className);
    el.type = 'button';
    el.addEventListener('click', onclick);
    return el;
  };

  // Shows the status and the headers at once and the body as it arrives, so that an event stream can be watched.
  async function showResponse(out, response, started) {
    const kind = response.ok ? 'is-good' : response.status < 400 ? 'is-info' : response.status < 500 ? 'is-warn' : 'is-bad';
    const head = node('div', '', 'azd-rest-status');
    const facts = node('span', '', 'azd-muted');
    head.append(node('strong', `${response.status} ${response.statusText}`.trim(), `azd-badge ${kind}`), facts);
    const received = [...response.headers];
    const plain = output('');
    const views = { Body: node('div', '', 'azd-rest-answer'), Headers: resultTable(['Name', 'Value'], received) };
    views.Body.append(plain);
    out.replaceChildren(head, ...(response.redirected ? [node('p', `Redirected to ${response.url}`, 'azd-muted')] : []), ...hint(response.status));
    const tabs = node('div', '', 'azd-seg');
    tabs.setAttribute('role', 'group');
    tabs.setAttribute('aria-label', 'Parts of the response');
    const tools = node('div', '', 'azd-rest-tools');
    tools.append(tabs);
    const box = node('div', '', 'azd-rest-views');
    out.append(tools, box);
    const show = (name) => {
      Object.entries(views).forEach(([key, view]) => { view.hidden = key !== name; });
      $$('button', tabs).forEach((el) => el.setAttribute('aria-pressed', String(el.dataset.view === name)));
    };
    const add = (name, count) => {
      const tab = button(name, () => show(name), 'azd-seg-btn');
      tab.dataset.view = name;
      if (count) tab.append(node('span', String(count), 'azd-count'));
      tabs.append(tab);
      box.append(views[name]);
      show('Body');
    };
    add('Body');
    add('Headers', received.length);

    const mime = response.headers.get('Content-Type') || '';
    const readable = !mime || /^text\/|json|xml|javascript|x-www-form-urlencoded/i.test(mime);
    const decoder = new TextDecoder();
    let text = '';
    let size = 0;
    const measure = () => { facts.textContent = `${Math.round(performance.now() - started)} ms, ${sizeOf(size)}`; };
    measure();
    const reader = response.body?.getReader();
    while (reader) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.length;
      measure();
      if (!readable || text.length >= SHOWN) continue;
      text += decoder.decode(value, { stream: true });
      plain.textContent = text;
    }
    if (!readable) { plain.textContent = `${sizeOf(size)} of ${mime}`; return; }
    if (!text) { plain.textContent = '(empty)'; return; }
    if (text.length > SHOWN) { plain.textContent = `${text.slice(0, SHOWN)}\n... (cut)`; return; }
    const lines = /json/i.test(mime) && !mistake(text) ? indented(text) : null;
    if (lines) lines.length > COLOURED ? plain.textContent = written(lines) : plain.replaceWith(code(lines));
    const copy = button('Copy', async () => toast((await copyText(lines ? written(lines) : text)) ? 'Copied the response' : 'Copy failed'));
    copy.classList.add('azd-rest-copy');
    tools.append(copy);
    if (/html/i.test(mime)) {
      views.Preview = document.createElement('iframe');
      views.Preview.className = 'azd-rest-preview';
      views.Preview.title = 'The page that was answered';
      views.Preview.setAttribute('sandbox', ''); // no scripts, no forms, an origin of its own
      views.Preview.srcdoc = text;
      add('Preview');
    }
  }

  // What to do about a request that was refused for who sent it.
  function hint(status) {
    if (![401, 403].includes(status) || !access) return [];
    const line = node('p', `Who may call it: ${access}. `, 'azd-muted');
    line.append(button('Change who signs in', () => showPart('who', { focus: true }), 'azd-link'));
    return [line];
  }

  // Lines of JSON in colours. A line that opens something folds it.
  function code(lines) {
    const pre = output('');
    pre.classList.add('azd-json');
    const depth = (line) => (line[0]?.[0].trim() ? 0 : (line[0]?.[0].length || 0) / 2);
    const made = lines.map((line, i) => {
      const el = node('span', '', 'azd-json-line');
      el.append(...line.map(([piece, kind]) => (kind ? node('span', piece, `azd-sql-${kind}`) : piece)), node('span', i < lines.length - 1 ? '\n' : '', 'azd-json-end'));
      return el;
    });
    const closing = [];
    lines.forEach((line, i) => {
      const last = line.at(-1)[0];
      if (last === '{' || last === '[') closing.push(i);
      else if (depth(line) < depth(lines[i - 1] || [])) {
        const from = closing.pop();
        const fold = button('', () => {
          const folded = fold.getAttribute('aria-expanded') === 'true';
          fold.setAttribute('aria-expanded', String(!folded));
          made[from].classList.toggle('is-folded', folded);
          let inner = null; // the end of a part that stays folded inside this one
          for (let at = from + 1; at < i; at += 1) {
            made[at].hidden = folded || (inner !== null && at < inner);
            if (!folded && (inner === null || at >= inner) && made[at].classList.contains('is-folded')) inner = Number(made[at].dataset.end);
          }
        }, 'azd-json-fold');
        fold.setAttribute('aria-expanded', 'true');
        fold.setAttribute('aria-label', `Lines ${from + 2} to ${i}`);
        made[from].dataset.end = i;
        made[from].prepend(fold);
      }
    });
    pre.append(...made);
    return pre;
  }

  async function copyAsCommand() {
    const quote = (text) => `'${text.replaceAll("'", "'\\''")}'`;
    try {
      const { method, url, headers, body } = request();
      const words = ['curl', method === 'HEAD' ? '--head' : `-X ${method}`, quote(url.href)];
      headers.forEach((value, name) => words.push(`-H ${quote(`${name}: ${value}`)}`));
      if (body) words.push(`--data-raw ${quote(body)}`);
      toast((await copyText(words.join(' '))) ? 'Copied as curl' : 'Copy failed');
    } catch (error) {
      toast(error.message);
    }
  }

  // ---------- events ----------
  // Listens to the form that is on the page: a refresh keeps it, and brings the routes anew.
  const known = new WeakSet();
  function start() {
    const form = field('form');
    if (!form) return;
    if (!known.has(form)) {
      known.add(form);
      form.addEventListener('input', ({ target }) => {
        const line = target.closest('.azd-rest-row');
        if (line) spareRow(line.parentElement.id.replace('azd-rest-', ''));
        if (target.id === 'azd-rest-path') renderPathValues();
        follow();
      });
      form.addEventListener('change', ({ target }) => {
        if (target.id === 'azd-rest-example' && target.value) fill(examples[target.value]);
        if (target.id === 'azd-rest-type') editor.fill(editor.text());
        follow();
      });
      form.addEventListener('keydown', (event) => {
        if (event.defaultPrevented || event.key !== 'Enter') return;
        if (event.metaKey || event.ctrlKey || event.target.id === 'azd-rest-path') { event.preventDefault(); send(); }
      });
      field('filter').addEventListener('input', narrow);
      editor.start();
      fillRows('query', []);
      fillRows('headers', []);
      showPart('params');
    }
    showRecent();
    follow();
  }

  const actions = {
    'rest-try': tryRoute,
    'rest-route': ({ dataset: { verb, path } }) => pick(verb, path),
    'rest-again': again,
    'rest-part': ({ dataset }) => showPart(dataset.part),
    'rest-remove': (el) => {
      const list = el.closest('[id]');
      const line = el.closest('.azd-rest-row');
      const near = line.nextElementSibling || line.previousElementSibling;
      line.remove();
      spareRow(list.id.replace('azd-rest-', ''));
      $('input[type="text"]', near || list).focus();
      follow();
    },
    'rest-format': format,
    'rest-send': send,
    'rest-stop': () => abort?.abort(),
    'rest-curl': copyAsCommand,
  };

  return { actions, start, paint: () => editor.paint() };
};
