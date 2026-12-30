/*
 * The Database tab of the Azu development dashboard: its two sections, the rows of a table and the SQL editor.
 * Vanilla JS, no dependencies; `dashboard.js` calls it with its own helpers and passes events on.
 *
 *   sections  Activity | Browse; `#database/browse/<table>` is a link to one
 *   rows      one page of a table from `<dashboard>/data`: sort, filter, follow foreign keys, show a hidden column
 *   editor    a <textarea> over a coloured copy of its text; the browser keeps typing, undo, selection and input methods
 *   check     the server's word on the statement while it is written, underlined at its place
 *   suggest   keywords, tables and columns of the declared schema
 *
 * What the server sends is written with textContent, never innerHTML.
 */
window.azdDatabase = (helpers) => {
  'use strict';

  const { $, $$, callTool, node, remember, readHistory, renderHistory, showTab } = helpers;

  const NAME = '[\\p{L}_][\\p{L}\\p{N}_$]*';
  const schema = () => JSON.parse($('#azd-tables')?.dataset.schema || '[]');
  const dialect = () => $('#azd-tables')?.dataset.dialect || '';
  const tableNamed = (name) => schema().find((table) => table.name.toLowerCase() === String(name).toLowerCase());
  const button = (text, action, data = {}, className = 'azd-btn') => {
    const el = node('button', text, className);
    el.type = 'button';
    Object.assign(el.dataset, { action, ...data });
    return el;
  };

  // ---------- sections ----------
  let view = 'activity';

  function showView(next = view, { focus = false } = {}) {
    view = next;
    $$('[data-database]').forEach((el) => { el.hidden = el.dataset.database !== view; });
    $$('[data-action="database-view"]').forEach((el) => {
      el.setAttribute('aria-pressed', String(el.dataset.view === view));
      if (focus && el.dataset.view === view) el.focus();
    });
    if (view === 'browse') paint(); // hidden, the editor had no height
  }

  // What follows `#database`: the section and the table that are open.
  const route = () => (view === 'browse' ? `/browse${rows.query ? `/${encodeURIComponent(rows.query.table)}` : ''}` : '');

  function follow(path) {
    const [section, table] = path.split('/');
    showView(section === 'browse' ? 'browse' : 'activity');
    if (section !== 'browse' || !table) return;
    let name = table;
    try { name = decodeURIComponent(table); } catch { /* not ours */ }
    if (rows.query?.table !== name && tableNamed(name)) browse({ table: name });
  }

  // ---------- rows ----------
  const rows = { query: null, page: null, error: null, busy: false, trail: [], asked: 0 };

  async function browse(change, { back = false } = {}) {
    const before = rows.query;
    const same = before && (!change.table || change.table === before.table);
    const query = { sort: null, desc: false, filters: [], page: 1, reveal: [], ...(same && !back ? before : {}), ...change };
    if (!back && before && (change.table || change.filters)) rows.trail = [...rows.trail, before].slice(-20);
    rows.query = query;
    rows.busy = true;
    const asked = ++rows.asked;
    if (!same || back) rows.page = null;
    showTab('database');
    renderRows();
    if (!same) reveal();
    try {
      const page = await callTool('data', query);
      if (asked !== rows.asked) return; // another table was asked for meanwhile
      Object.assign(rows, { page, error: null, busy: false });
    } catch (error) {
      if (asked !== rows.asked) return;
      Object.assign(rows, { page: null, error: error.message, busy: false });
    }
    renderRows();
  }

  // The rows stand below the editor and its result: a table that was just chosen is brought into view.
  function reveal() {
    const card = $('#azd-browse-main');
    const { top } = card.getBoundingClientRect();
    if (top < 0 || top > window.innerHeight * 0.6) card.scrollIntoView({ block: 'start' });
  }

  function renderRows() {
    const box = $('#azd-rows');
    markTable();
    if (!box || !rows.query) return;
    const focused = box.contains(document.activeElement) ? document.activeElement.dataset.key : null;
    const { query, page, error } = rows;
    const table = tableNamed(query.table) || { name: query.table, columns: [], references: [] };
    box.setAttribute('aria-busy', String(rows.busy));
    box.replaceChildren(rowsHead(table), filterForm(table));
    if (query.filters.length) box.append(filterChips());
    if (error) box.append(node('p', error, 'azd-sql-error'));
    if (page) box.append(page.rows.length ? rowsGrid(table) : node('p', query.filters.length ? 'No row matches.' : 'The table is empty.', 'azd-muted'), pager());
    else if (rows.busy) box.append(node('p', 'Reading', 'azd-muted'));
    if (focused) $(`[data-key="${CSS.escape(focused)}"]`, box)?.focus();
  }

  function markTable() {
    $$('[data-action="browse-table"]', $('#azd-tables') || undefined).forEach((el) => {
      if (el.dataset.table === rows.query?.table) el.setAttribute('aria-current', 'true');
      else el.removeAttribute('aria-current');
    });
  }

  function rowsHead(table) {
    const head = node('div', '', 'azd-rows-head');
    const name = node('h4', table.name, 'azd-mono');
    name.id = 'azd-rows-name';
    head.append(name);
    if (rows.page) head.append(node('span', `${rows.page.duration_ms.toFixed(1)} ms`, 'azd-muted'));
    const tools = node('div', '', 'azd-rows-tools');
    if (rows.trail.length) tools.append(button('Back', 'rows-back', { key: 'back' }));
    tools.append(button('Reload', 'rows-reload', { key: 'reload' }));
    if (rows.page) tools.append(button('Open as SQL', 'sql-open', { key: 'sql', sql: rows.page.sql }));
    head.append(tools);
    return head;
  }

  function select(label, options, key) {
    const el = document.createElement('select');
    el.className = 'azd-input';
    el.setAttribute('aria-label', label);
    el.dataset.key = key;
    options.forEach((option) => el.append(new Option(option, option)));
    return el;
  }

  const OPERATORS = ['=', '!=', '<', '<=', '>', '>=', 'contains', 'is null', 'is not null'];

  function filterForm(table) {
    const form = node('form', '', 'azd-rows-filter');
    const column = select('Column to filter by', table.columns.map((c) => c.name), 'column');
    const op = select('Comparison', OPERATORS, 'op');
    const value = document.createElement('input');
    Object.assign(value, { className: 'azd-input', placeholder: 'Value', autocomplete: 'off' });
    value.setAttribute('aria-label', 'Value to compare with');
    value.dataset.key = 'value';
    op.addEventListener('change', () => { value.hidden = op.value.startsWith('is '); });
    const add = node('button', 'Filter', 'azd-btn');
    add.dataset.key = 'filter';
    form.append(column, op, value, add);
    form.addEventListener('submit', (event) => {
      event.preventDefault();
      browse({ filters: [...rows.query.filters, { column: column.value, op: op.value, value: value.hidden ? '' : value.value }], page: 1 });
    });
    return form;
  }

  function filterChips() {
    const list = node('ul', '', 'azd-seg');
    list.setAttribute('aria-label', 'Filters');
    rows.query.filters.forEach((filter, index) => {
      const words = [filter.column, filter.op, filter.op.startsWith('is ') ? '' : filter.value].join(' ').trim();
      const chip = button(`${words} ×`, 'rows-unfilter', { index, key: `filter-${index}` }, 'azd-seg-btn');
      chip.setAttribute('aria-label', `Remove the filter ${words}`);
      const item = node('li', '');
      item.append(chip);
      list.append(item);
    });
    return list;
  }

  // A key of one column can be followed; one of several would need them all.
  const reference = (table, column) => table.references.find((ref) => ref.columns.length === 1 && ref.columns[0] === column);
  const referrers = (table) => schema().flatMap((other) => other.references
    .filter((ref) => ref.table === table.name && ref.columns.length === 1)
    .map((ref) => ({ table: other.name, column: ref.columns[0], to: ref.references[0] })));

  function rowsGrid(table) {
    const { page, query } = rows;
    const from = referrers(table);
    const grid = node('table', '', 'azd-table');
    grid.setAttribute('aria-labelledby', 'azd-rows-name');
    const head = grid.createTHead().insertRow();
    page.columns.forEach((name) => {
      const column = table.columns.find((c) => c.name === name);
      const th = node('th', '');
      th.scope = 'col';
      const sorted = query.sort === name;
      if (sorted) th.setAttribute('aria-sort', query.desc ? 'descending' : 'ascending');
      const sort = button(name, 'rows-sort', { column: name, key: `sort-${name}` }, 'azd-sort');
      if (sorted) sort.append(node('span', query.desc ? ' ↓' : ' ↑', ''));
      th.append(sort);
      const about = [column?.primary && 'primary key', column?.type, column?.null && 'null'].filter(Boolean).join(' · ');
      th.append(node('span', about, 'azd-column-type'));
      head.append(th);
    });
    if (from.length) {
      const th = node('th', 'Referred to by');
      th.scope = 'col';
      head.append(th);
    }
    const body = grid.createTBody();
    page.rows.forEach((row) => {
      const tr = body.insertRow();
      row.forEach((value, index) => tr.append(rowCell(table, page.columns[index], value, page.hidden)));
      if (from.length) tr.append(referrerCell(from, row));
    });
    const scroll = node('div', '', 'azd-scroll azd-rows-grid');
    scroll.tabIndex = 0;
    scroll.setAttribute('role', 'group');
    scroll.setAttribute('aria-label', `Rows of ${table.name}`);
    scroll.append(grid);
    return scroll;
  }

  function nullCell() { return node('span', 'NULL', 'azd-null'); }

  function rowCell(table, name, value, hidden) {
    const td = node('td', '', 'azd-mono');
    const ref = reference(table, name);
    if (value === null) td.append(nullCell());
    else if (hidden.includes(name)) {
      const show = button('Hidden', 'rows-reveal', { column: name }, 'azd-link');
      show.title = `Show the values of ${name}`;
      show.setAttribute('aria-label', `Hidden: show the values of ${name}`);
      td.append(show);
    } else if (ref && tableNamed(ref.table)) {
      const go = button(value, 'rows-follow', { table: ref.table, column: ref.references[0], value }, 'azd-link');
      go.title = `Open ${ref.table} where ${ref.references[0]} = ${value}`;
      td.append(go);
    } else td.append(node('div', value, 'azd-cell'));
    return td;
  }

  function referrerCell(from, row) {
    const td = node('td', '', 'azd-mono');
    from.forEach(({ table, column, to }) => {
      const value = row[rows.page.columns.indexOf(to)];
      if (value === null || value === undefined) return;
      const go = button(table, 'rows-follow', { table, column, value }, 'azd-link');
      go.title = `Open ${table} where ${column} = ${value}`;
      td.append(go);
    });
    return td;
  }

  function pager() {
    const { page } = rows;
    const first = (page.page - 1) * 50 + 1;
    const bar = node('div', '', 'azd-rows-pager');
    const range = page.rows.length ? `${first}–${first + page.rows.length - 1} of ` : '';
    const words = node('span', `${range}${page.total === null ? 'more than 10,000' : page.total.toLocaleString('en')} rows`, 'azd-muted');
    words.setAttribute('role', 'status');
    const previous = button('Previous', 'rows-page', { step: -1, key: 'previous' });
    const next = button('Next', 'rows-page', { step: 1, key: 'next' });
    previous.disabled = page.page === 1;
    next.disabled = !page.more;
    bar.append(words, previous, next);
    return bar;
  }

  // ---------- editor: colours, lines, the underline ----------
  const KEYWORDS = `select from where join left right inner outer full cross on using group by order having limit offset distinct as and or not in is null
    like ilike between exists case when then else end union all intersect except with recursive asc desc nulls first last explain analyze
    cast over partition window filter true false`.split(/\s+/);
  const FUNCTIONS = 'count sum avg min max coalesce lower upper length substr trim replace round abs nullif'.split(' ');
  const TOKEN = new RegExp([
    '(?<comment>--[^\\n]*|/\\*[\\s\\S]*?(?:\\*/|$))', "(?<text>'(?:[^']|'')*(?:'|$))", '(?<quoted>"(?:[^"]|"")*(?:"|$)|`[^`]*(?:`|$))',
    '(?<number>\\b\\d+(?:\\.\\d+)?\\b)', `(?<word>${NAME})`,
  ].join('|'), 'gu');

  const area = () => $('#azd-sql');
  let problem = null; // { start, end } of the underline, in the text it was found in
  let problemText = '';

  // The parts of the text with the class each one is coloured by; what no rule names is left plain.
  function* parts(text) {
    const names = schema();
    const tables = new Set(names.map((table) => table.name.toLowerCase()));
    const columns = new Set(names.flatMap((table) => table.columns.map((column) => column.name.toLowerCase())));
    let at = 0;
    for (const match of text.matchAll(TOKEN)) {
      if (match.index > at) yield [text.slice(at, match.index), ''];
      const { comment, text: string, number, word, quoted } = match.groups;
      const name = (word || quoted?.slice(1, -1) || '').toLowerCase();
      const kind = comment ? 'comment' : string ? 'text' : number ? 'number'
        : word && KEYWORDS.includes(name) ? 'keyword' : tables.has(name) ? 'table' : columns.has(name) ? 'column'
          : word && text[match.index + word.length] === '(' ? 'function' : '';
      yield [match[0], kind];
      at = match.index + match[0].length;
    }
    if (at < text.length) yield [text.slice(at), ''];
  }

  function paint() {
    const input = area();
    if (!input) return;
    const text = input.value;
    const marked = problem && problemText === text ? problem : null;
    const layer = $('.azd-editor-paint');
    const pieces = [];
    let at = 0;
    for (const [part, kind] of parts(text)) {
      const cuts = marked ? [marked.start, marked.end].map((cut) => Math.min(Math.max(cut - at, 0), part.length)) : [0, 0];
      [[part.slice(0, cuts[0]), ''], [part.slice(...cuts), ' is-wrong'], [part.slice(cuts[1]), '']].forEach(([piece, wrong]) => {
        if (piece) pieces.push(node('span', piece, `${kind && `azd-sql-${kind}`}${wrong}`.trim()));
      });
      at += part.length;
    }
    layer.replaceChildren(...pieces, '\n');
    const count = text.split('\n').length;
    const wrongLine = marked ? text.slice(0, marked.start).split('\n').length : 0;
    $('.azd-editor-lines').replaceChildren(...Array.from({ length: count }, (_, i) => node('span', String(i + 1), i + 1 === wrongLine ? 'is-wrong' : '')));
    input.rows = Math.min(Math.max(count, 4), 18);
    follows();
  }

  // The coloured copy and the line numbers go where the textarea is scrolled to.
  function follows() {
    const input = area();
    $('.azd-editor-paint').style.transform = `translate(${-input.scrollLeft}px, ${-input.scrollTop}px)`;
    $('.azd-editor-lines').style.transform = `translateY(${-input.scrollTop}px)`;
  }

  // Replaces a stretch of the text as typing does, so that undo takes it back.
  function write(start, end, text) {
    const input = area();
    input.focus();
    input.setSelectionRange(start, end);
    if (!document.execCommand('insertText', false, text)) {
      input.setRangeText(text, start, end, 'end');
      edited();
    }
  }

  function edited({ suggest = false } = {}) {
    paint();
    suggest ? openSuggestions() : closeSuggestions();
    checkSoon();
  }

  function openStatement(sql) {
    showView('browse');
    showTab('database');
    area().value = sql;
    $('#azd-sql-result').replaceChildren();
    edited();
    $('#azd-editor').scrollIntoView({ block: 'center' });
    area().focus({ preventScroll: true });
  }

  // ---------- check ----------
  let checkTimer;
  let checks = 0;

  function checkSoon() {
    clearTimeout(checkTimer);
    checks += 1; // an answer on its way is about an older text
    verdict('');
    checkTimer = setTimeout(check, 350);
  }

  // Characters as the server counts them, in the units a textarea counts in.
  const unit = (text, characters) => [...text].slice(0, characters).join('').length;

  async function check() {
    const text = area()?.value;
    if (text === undefined) return;
    const asked = ++checks;
    if (!text.trim()) { problem = null; paint(); verdict(''); return; }
    let answer;
    try { answer = await callTool('sql', { sql: text, mode: 'validate' }); } catch (error) { answer = { valid: false, problem: { error: error.message } }; }
    if (asked === checks) showCheck(text, answer);
  }

  function showCheck(text, { valid, planned, problem: found }) {
    problem = null;
    if (!valid && Number.isInteger(found.offset)) {
      const start = unit(text, found.offset);
      problem = { start, end: Math.max(unit(text, found.offset + (found.length || 1)), start + 1) };
      problemText = text;
    }
    paint();
    if (valid) verdict(planned ? 'The database accepts this statement.' : 'One statement that reads. The database checks an EXPLAIN when it runs.', 'is-good');
    else verdict(found.error, 'is-bad', found);
  }

  function verdict(words, status = '', found = {}) {
    const box = $('#azd-sql-check');
    box.className = `azd-sql-check ${status}`.trim();
    box.replaceChildren();
    if (found.line) box.append(button(`Line ${found.line}, column ${found.column}`, 'sql-goto', {}, 'azd-link'));
    box.append(node('span', words, ''));
    if (found.suggestion && problem) box.append(button(`Use ${found.suggestion}`, 'sql-fix', { name: found.suggestion }, 'azd-link'));
  }

  // ---------- run ----------
  let running = false;

  async function run(mode = 'run') {
    const input = area();
    if (!input || running) return;
    const text = input.value;
    const out = $('#azd-sql-result');
    running = true;
    $$('[data-action="sql-run"]').forEach((el) => { el.disabled = true; });
    out.replaceChildren(node('p', 'Running', 'azd-muted'));
    closeSuggestions();
    if (text.trim()) remember('sql', text);
    history();
    try {
      const response = await callTool('sql', { sql: text, mode });
      showResult(out, response);
    } catch (error) {
      out.replaceChildren(node('p', error.message, 'azd-sql-error'));
      if (error.answer?.error && input.value === text) { checks += 1; showCheck(text, { valid: false, problem: error.answer }); }
    }
    running = false;
    $$('[data-action="sql-run"]').forEach((el) => { el.disabled = false; });
  }

  function showResult(out, result) {
    const count = `${result.rows.length}${result.truncated ? ' rows shown, there are more' : result.rows.length === 1 ? ' row' : ' rows'}`;
    const grid = node('table', '', 'azd-table');
    const head = grid.createTHead().insertRow();
    result.columns.forEach((column) => { const th = node('th', column); th.scope = 'col'; head.append(th); });
    const body = grid.createTBody();
    result.rows.forEach((row) => {
      const tr = body.insertRow();
      row.forEach((value, index) => {
        const td = node('td', '', 'azd-mono');
        if (value === null) td.append(nullCell());
        else if (result.secrets.includes(result.columns[index])) {
          const show = button('Hidden', 'sql-reveal', {}, 'azd-link');
          show.setAttribute('aria-label', `Hidden: show this ${result.columns[index]}`);
          secret.set(show, value);
          td.append(show);
        } else td.append(node('div', value, 'azd-cell'));
        tr.append(td);
      });
    });
    const scroll = node('div', '', 'azd-scroll azd-rows-grid');
    scroll.tabIndex = 0;
    scroll.setAttribute('role', 'group');
    scroll.setAttribute('aria-label', 'Result');
    scroll.append(grid);
    out.replaceChildren(node('p', `${count}, ${result.duration_ms.toFixed(2)} ms`, 'azd-muted'));
    if (result.columns.length) out.append(scroll);
  }

  const secret = new WeakMap(); // the button -> the value behind it
  const history = () => renderHistory($('#azd-sql-history'), 'sql', (sql) => sql.replace(/\s+/g, ' '));

  // ---------- suggestions ----------
  const suggest = { items: [], active: 0, start: 0 };
  const quoteName = (name) => {
    if (/^[a-z_][a-z0-9_]*$/.test(name) && !KEYWORDS.includes(name)) return name;
    return dialect() === 'mysql' ? `\`${name.replaceAll('`', '``')}\`` : `"${name.replaceAll('"', '""')}"`;
  };

  // The tables of the statement by the name they go by in it.
  function aliases(text) {
    const found = new Map();
    const pattern = new RegExp(`(?:\\b(?:from|join)|,)\\s*["\`]?(${NAME})["\`]?(?:\\s+(?:as\\s+)?(${NAME}))?`, 'giu');
    for (const [, name, alias] of text.matchAll(pattern)) {
      const table = tableNamed(name);
      if (!table) continue;
      found.set(name.toLowerCase(), table);
      if (alias && !KEYWORDS.includes(alias.toLowerCase())) found.set(alias.toLowerCase(), table);
    }
    return found;
  }

  function insideText(text, caret) {
    for (const match of text.matchAll(TOKEN)) {
      if (match.index >= caret) return false;
      const open = match.groups.comment || match.groups.text;
      if (open && caret < match.index + open.length + (/^--|[^']$/.test(open) ? 1 : 0)) return true;
    }
    return false;
  }

  function candidates(text, caret, asked) {
    const before = text.slice(0, caret);
    const word = before.match(new RegExp(`${NAME}$`, 'u'))?.[0] || '';
    const lead = before.slice(0, before.length - word.length);
    const owner = lead.match(new RegExp(`(${NAME})\\.$`, 'u'))?.[1];
    const used = aliases(text);
    const columns = (tables) => [...new Map(tables.flatMap((table) => table.columns.map((c) => [c.name, { name: c.name, note: `${table.name} · ${c.type}`, quote: true }]))).values()];
    const tables = schema().map((table) => ({ name: table.name, note: 'table', quote: true }));
    let pool;
    if (owner) pool = used.has(owner.toLowerCase()) ? columns([used.get(owner.toLowerCase())]) : [];
    else if (/\b(?:from|join)\s+$/i.test(lead) || /\bfrom\s+[^()]*,\s*$/i.test(lead)) pool = tables;
    else if (!word && !asked) pool = [];
    else pool = [...columns([...new Set(used.values())]), ...tables, ...KEYWORDS.map((name) => ({ name: name.toUpperCase(), note: '' })), ...FUNCTIONS.map((name) => ({ name, note: 'function' }))];
    const typed = word.toLowerCase();
    const starts = pool.filter(({ name }) => name.toLowerCase().startsWith(typed));
    const holds = typed.length > 1 ? pool.filter(({ name, quote }) => quote && name.toLowerCase().indexOf(typed) > 0) : [];
    const items = [...starts, ...holds].slice(0, 8);
    const finished = items.some(({ name }) => name.toLowerCase() === typed); // nothing left to complete
    return { items: finished ? [] : items, start: caret - word.length };
  }

  function openSuggestions(asked = false) {
    const input = area();
    const caret = input.selectionStart;
    if (caret !== input.selectionEnd || insideText(input.value, caret)) { closeSuggestions(); return; }
    Object.assign(suggest, candidates(input.value, caret, asked), { active: 0 });
    const list = $('#azd-sql-suggest');
    list.hidden = !suggest.items.length;
    list.replaceChildren(...suggest.items.map((item, index) => {
      const option = node('li', item.name, '');
      option.id = `azd-suggest-${index}`;
      option.setAttribute('role', 'option');
      option.dataset.index = index;
      if (item.note) option.append(node('span', item.note, 'azd-muted'));
      return option;
    }));
    placeSuggestions(list, input);
    markSuggestion();
  }

  function placeSuggestions(list, input) {
    if (list.hidden) return;
    const range = document.createRange();
    const walker = document.createTreeWalker($('.azd-editor-paint'), NodeFilter.SHOW_TEXT);
    let left = suggest.start;
    let text = walker.nextNode();
    while (text && left > text.length) { left -= text.length; text = walker.nextNode(); }
    if (!text) return;
    range.setStart(text, left);
    range.collapse(true);
    const place = range.getClientRects()[0] || text.parentElement.getBoundingClientRect();
    const box = input.getBoundingClientRect();
    list.style.top = `${place.bottom - box.top + 2}px`;
    list.style.left = `${Math.max(0, Math.min(place.left - box.left, box.width - list.offsetWidth))}px`;
  }

  function markSuggestion() {
    const input = area();
    $$('#azd-sql-suggest [role="option"]').forEach((option, index) => {
      option.setAttribute('aria-selected', String(index === suggest.active));
      if (index === suggest.active) option.scrollIntoView({ block: 'nearest' });
    });
    if (suggest.items.length) input.setAttribute('aria-activedescendant', `azd-suggest-${suggest.active}`);
    else input.removeAttribute('aria-activedescendant');
  }

  function closeSuggestions() {
    suggest.items = [];
    const list = $('#azd-sql-suggest');
    if (!list) return;
    list.hidden = true;
    markSuggestion();
  }

  function accept(index = suggest.active) {
    const item = suggest.items[index];
    if (!item) return;
    write(suggest.start, area().selectionStart, item.quote ? quoteName(item.name) : item.name);
    closeSuggestions();
  }

  // ---------- events ----------
  const actions = {
    'database-view': (el) => { showView(el.dataset.view); showTab('database'); },
    'browse-table': (el) => { showView('browse'); browse({ table: el.dataset.table, sort: null, desc: false, filters: [], page: 1, reveal: [] }); },
    'rows-reload': () => browse({}),
    'rows-back': () => { const last = rows.trail.pop(); if (last) browse(last, { back: true }); },
    'rows-sort': ({ dataset }) => browse({ sort: dataset.column, desc: rows.query.sort === dataset.column && !rows.query.desc, page: 1 }),
    'rows-page': ({ dataset }) => browse({ page: rows.query.page + Number(dataset.step) }),
    'rows-unfilter': ({ dataset }) => browse({ filters: rows.query.filters.filter((_, index) => index !== Number(dataset.index)), page: 1 }),
    'rows-reveal': ({ dataset }) => browse({ reveal: [...rows.query.reveal, dataset.column] }),
    'rows-follow': ({ dataset }) => browse({ table: dataset.table, sort: null, desc: false, page: 1, reveal: [], filters: [{ column: dataset.column, op: '=', value: dataset.value }] }),
    'sql-run': (el) => run(el.dataset.mode),
    'sql-open': (el) => openStatement(el.dataset.sql),
    'sql-goto': () => { if (problem) { area().focus(); area().setSelectionRange(problem.start, problem.end); } },
    'sql-fix': (el) => { if (problem && problemText === area().value) write(problem.start, problem.end, quoteName(el.dataset.name)); },
    'sql-reveal': (el) => el.replaceWith(node('div', secret.get(el), 'azd-cell')),
  };

  // Whether the key was the editor's.
  function key(event) {
    if (event.target !== area()) return false;
    if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) { run(); return true; }
    if (event.key === ' ' && event.ctrlKey) { openSuggestions(true); return true; }
    if (!suggest.items.length || event.isComposing) return false;
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      const count = suggest.items.length;
      suggest.active = (suggest.active + (event.key === 'ArrowDown' ? 1 : -1) + count) % count;
      markSuggestion();
    } else if (event.key === 'Enter' || (event.key === 'Tab' && !event.shiftKey)) accept();
    else if (event.key === 'Escape') closeSuggestions();
    else return false;
    return true;
  }

  function input(event) {
    if (event.target !== area()) return false;
    edited({ suggest: (event.inputType === 'insertText' && event.data?.length === 1) || (event.inputType?.startsWith('delete') && suggest.items.length > 0) });
    return true;
  }

  function start() {
    history();
    if (!area()) return;
    area().addEventListener('scroll', () => { follows(); closeSuggestions(); });
    area().addEventListener('blur', closeSuggestions);
    $('#azd-sql-suggest').addEventListener('mousedown', (event) => {
      event.preventDefault(); // the caret stays where it is
      const option = event.target.closest('[role="option"]');
      if (option) accept(Number(option.dataset.index));
    });
    $('#azd-sql-history').addEventListener('change', (event) => {
      const sql = readHistory('sql')[event.target.value];
      event.target.selectedIndex = 0;
      if (sql) openStatement(sql);
    });
    paint();
  }

  // After a refresh: the list of tables is new, what is `data-keep` is not.
  function refreshed() {
    showView();
    markTable();
  }

  const palette = () => schema().map((table) => ({ name: table.name, run: () => actions['browse-table']({ dataset: { table: table.name } }) }));

  return { actions, key, input, start, refreshed, follow, route, palette };
};
