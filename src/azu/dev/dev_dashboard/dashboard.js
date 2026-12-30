/*
 * Azu development dashboard behaviour. Vanilla JS, no dependencies, no build step.
 *
 * Layout of this file:
 *   state    one object holding everything the UI can change
 *   helpers  DOM shortcuts and guarded localStorage
 *   views    small functions that apply `state` to the DOM (tabs, filters, theme, ...)
 *   drawer   one trace beside the list, taken from the trace's own page
 *   palette  the Ctrl/Cmd+K command palette (a native modal <dialog>, so focus is trapped)
 *   refresh  soft auto-refresh that swaps the server-rendered `[data-live]` regions
 *   database the Database tab's sections, rows and SQL editor live in `database.js`
 *   tools    the CQL runner, REST client and task runner; their forms are `[data-keep]`, so a refresh leaves them alone
 *   wiring   one delegated click handler (data-action), one keydown and one input handler
 *
 * All server data is read from the DOM and written back with textContent / DOM
 * APIs, never innerHTML, so request data shown in the page cannot execute.
 */
(() => {
  'use strict';

  const root = document.body;
  const $ = (selector, scope = root) => scope.querySelector(selector);
  const $$ = (selector, scope = root) => [...scope.querySelectorAll(selector)];
  const store = {
    get(key) { try { return localStorage.getItem(`azu-dashboard-${key}`); } catch { return null; } },
    set(key, value) { try { localStorage.setItem(`azu-dashboard-${key}`, value); } catch { /* storage blocked */ } },
  };

  const REFRESH_MS = 15000;
  const state = {
    tab: 'overview',
    query: '',
    methods: new Set(), // HTTP verbs the route list is limited to (empty = all)
    levelsOff: new Set(['debug']), // log levels currently hidden
    flags: {}, // the flag each `[data-flag-list]` is narrowed to ('' or missing = all)
    auto: store.get('auto') !== 'off',
    updatedAt: Date.now(),
  };

  const filterInput = $('#azd-filter');
  const toggleSet = (set, value) => (set.has(value) ? set.delete(value) : set.add(value));
  const isTyping = (el) => el.matches?.('input, textarea, select, [contenteditable]');

  // ---------- tabs ----------
  const tabs = () => $$('[role="tab"]');

  // What follows a tab's name in the address: the open table, or the requests that are shown.
  function addressOf(id) {
    if (id === 'database') return database.route();
    return id === 'requests' && state.flags.requests ? `/${state.flags.requests}` : '';
  }

  function selectTab(id, { focus = false, hash = true } = {}) {
    const tab = document.getElementById(`tab-${id}`);
    if (!tab) return;
    state.tab = id;
    tabs().forEach((t) => {
      t.setAttribute('aria-selected', String(t === tab));
      t.tabIndex = t === tab ? 0 : -1;
    });
    $$('.azd-panel').forEach((panel) => panel.classList.toggle('is-active', panel.id === `panel-${id}`));
    if (focus) tab.focus();
    if (hash) { try { history.replaceState(null, '', `#${id}${addressOf(id)}`); } catch { /* sandboxed frame */ } }
    announceFilter();
    drawCharts();
  }

  // ---------- charts (Mermaid): the middleware flowchart and the architecture map ----------
  // The server writes a chart's structure; the colours come from the theme's tokens, resolved here because
  // Mermaid needs plain colours. Mermaid is fetched from the dashboard's own path the first time a chart is shown.
  // Until it has drawn, and if it cannot, the plain list under it stays. A drawing is kept, so a refresh that
  // brings the same chart puts it back at once.
  let mermaidLoad = null;
  const drawings = new Map(); // id of the chart's box -> { source, svg }
  const listsClosed = new Set(); // boxes whose list was folded once; after that it is the reader's

  // A theme token as #rrggbb: painted on a canvas pixel, since a token may be any CSS colour and Mermaid's
  // style lines take neither commas nor functions.
  function token(name) {
    const probe = document.createElement('i');
    probe.style.cssText = `position:absolute;visibility:hidden;color:var(${name})`;
    root.append(probe);
    const context = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d');
    context.fillStyle = getComputedStyle(probe).color;
    probe.remove();
    context.fillRect(0, 0, 1, 1);
    return `#${[...context.getImageData(0, 0, 1, 1).data].slice(0, 3).map((part) => part.toString(16).padStart(2, '0')).join('')}`;
  }

  function pipelineStyle(box) {
    const count = Number(box.dataset.steps) + 2; // edges each way: client, the handlers, router, endpoint
    const down = Array.from({ length: count }, (_, i) => i).join(',');
    const up = Array.from({ length: count }, (_, i) => i + count).join(',');
    const [text, muted, accent, chart, good, strong, panel] = ['--text', '--muted', '--accent', '--chart', '--good', '--border-strong', '--glass-solid'].map(token);
    return `  classDef step fill:${panel},stroke:${strong},color:${text},stroke-width:1px,rx:6,ry:6
  classDef self fill:${panel},stroke:${accent},color:${text},stroke-width:2px,rx:6,ry:6
  classDef edge fill:${panel},stroke:${strong},color:${muted},stroke-dasharray:4 3
  classDef target fill:${panel},stroke:${good},color:${text},stroke-width:2px
  linkStyle ${down} stroke:${chart},stroke-width:2px
  linkStyle ${up} stroke:${good},stroke-width:1.5px
`;
  }

  // The kinds of box differ by shape first; the colour of the border only helps.
  function mapStyle() {
    const [text, muted, accent, chart, good, warn, strong, panel] = ['--text', '--muted', '--accent', '--chart', '--good', '--warn', '--border-strong', '--glass-solid'].map(token);
    const kind = (names, stroke, width = 1.5) => names.map((name) => `  classDef ${name} fill:${panel},stroke:${stroke},color:${text},stroke-width:${width}px\n`).join('');
    return `${kind(['services'], accent, 2)}${kind(['tables'], chart)}${kind(['jobs', 'schedules', 'runs'], good)}${kind(['mailers'], warn)}${kind(['hosts', 'models', 'stores'], strong)}`
      + `  linkStyle default stroke:${muted},stroke-width:1.5px\n`;
  }

  const chartSource = (box) => `${$('pre', box).textContent}\n${box.dataset.chart === 'map' ? mapStyle() : pipelineStyle(box)}`;

  function showChart(box, svg) {
    $('.azd-mermaid-out', box).innerHTML = svg;
    box.hidden = false;
    const list = box.nextElementSibling;
    if (list.tagName !== 'DETAILS') { list.hidden = true; return; }
    if (!listsClosed.has(box.id)) list.open = false;
    listsClosed.add(box.id);
  }

  // Draws the charts of the tab that is open: a hidden one has no size to lay it out by.
  function drawCharts() {
    $$('.azd-panel.is-active .azd-mermaid').forEach((box) => {
      const source = chartSource(box);
      const drawn = drawings.get(box.id);
      if (drawn?.source === source) { showChart(box, drawn.svg); return; }
      mermaidLoad ??= new Promise((resolve, reject) => {
        const script = document.createElement('script');
        script.src = box.dataset.mermaid;
        script.onload = () => resolve(window.mermaid);
        script.onerror = reject;
        document.head.append(script);
      });
      mermaidLoad.then((mermaid) => {
        mermaid.initialize({
          startOnLoad: false, securityLevel: 'strict', theme: 'base',
          flowchart: { htmlLabels: true, curve: 'basis', nodeSpacing: 36, rankSpacing: box.dataset.chart === 'map' ? 60 : 30, wrappingWidth: 520, padding: 14, useMaxWidth: false },
          themeVariables: {
            fontFamily: getComputedStyle($('pre', box)).fontFamily, fontSize: '13px', primaryTextColor: token('--text'),
            lineColor: token('--chart'), edgeLabelBackground: token('--glass-solid'),
          },
        });
        return mermaid.render(`${box.id}-svg`, source);
      }).then(({ svg }) => {
        drawings.set(box.id, { source, svg });
        const now = document.getElementById(box.id); // a refresh may have replaced it meanwhile
        if (now && chartSource(now) === source) showChart(now, svg);
      }).catch((error) => { console.warn(`azu dashboard: ${box.dataset.chart} not drawn`, error); });
    });
  }

  // Arrow keys move between tabs (roving tabindex, automatic activation).
  function tabKey(event) {
    const list = tabs();
    const index = list.indexOf(event.target);
    const step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[event.key];
    let next;
    if (event.key === 'Home') next = 0;
    else if (event.key === 'End') next = list.length - 1;
    else if (step) next = (index + step + list.length) % list.length;
    else return false;
    selectTab(list[next].dataset.tab, { focus: true });
    return true;
  }

  // ---------- filters: quick filter, verb toggles, log levels ----------
  const haystacks = new WeakMap();
  const haystack = (el) => {
    if (!haystacks.has(el)) haystacks.set(el, (el.dataset.filter || el.textContent).toLowerCase());
    return haystacks.get(el);
  };

  const flagOf = (el) => state.flags[el.closest('[data-flag-list]')?.dataset.flagList] || '';
  const flagOk = (el) => {
    const flag = el.dataset.flags !== undefined && flagOf(el);
    return !flag || el.dataset.flags.split(' ').includes(flag);
  };

  function setFlag(list, flag) {
    state.flags[list] = $(`[data-flag-list="${list}"] [data-flag="${CSS.escape(flag)}"]`) ? flag : '';
    syncToggles();
    applyFilters();
  }

  function applyFilters() {
    const query = state.query.trim().toLowerCase();
    $$('[data-filter]').forEach((el) => {
      const verb = el.dataset.method;
      const verbOk = !verb || !state.methods.size || state.methods.has(verb);
      el.hidden = !(verbOk && flagOk(el) && haystack(el).includes(query));
    });
    $$('[data-flag-list]').forEach((list) => {
      $('.azd-flag-none', list).hidden = !!$('[data-flags]:not([hidden])', list);
    });
    $$('[data-group]').forEach((group) => { group.hidden = !$('[data-filter]:not([hidden])', group); });
    announceFilter();
  }

  // Screen-reader summary of the active panel while a filter is in effect.
  function announceFilter() {
    const live = $('#azd-announce');
    const list = $('.azd-panel.is-active [data-flag-list]');
    if (!state.query.trim() && !state.methods.size && !(list && flagOf(list))) { live.textContent = ''; return; }
    const rows = $$('[data-filter]', $('.azd-panel.is-active'));
    live.textContent = `${rows.filter((row) => !row.hidden).length} of ${rows.length} results`;
  }

  function clearFilters() {
    state.query = '';
    filterInput.value = '';
    state.methods.clear();
    syncToggles();
    applyFilters();
  }

  function syncToggles() {
    $$('.azd-stream').forEach((stream) => { stream.dataset.off = [...state.levelsOff].join(' '); });
    $$('[data-action="level"]').forEach((b) => b.setAttribute('aria-pressed', String(!state.levelsOff.has(b.dataset.level))));
    $$('[data-action="method"]').forEach((b) => b.setAttribute('aria-pressed', String(state.methods.has(b.dataset.method))));
    $$('[data-action="flag"]').forEach((b) => b.setAttribute('aria-pressed', String(flagOf(b) === b.dataset.flag)));
  }

  // ---------- theme and sidebar ----------
  const prefersLight = matchMedia('(prefers-color-scheme: light)');

  function setTheme(theme, remember) {
    root.dataset.theme = theme;
    if (remember) store.set('theme', theme);
    $('[data-action="theme"]').setAttribute('aria-label', `Switch to ${theme === 'dark' ? 'light' : 'dark'} theme`);
    drawCharts();
  }
  const toggleTheme = () => setTheme(root.dataset.theme === 'dark' ? 'light' : 'dark', true);

  function setCollapsed(collapsed) {
    root.dataset.collapsed = String(collapsed);
    const button = $('[data-action="sidebar"]');
    const label = collapsed ? 'Expand sidebar' : 'Collapse sidebar';
    button.setAttribute('aria-expanded', String(!collapsed));
    button.setAttribute('aria-label', label);
    button.title = `${label} ([)`;
    store.set('sidebar', collapsed ? 'collapsed' : 'open');
    hideTip();
  }
  const toggleSidebar = () => setCollapsed(root.dataset.collapsed !== 'true');

  // The name of an icon, beside it: the sidebar scrolls, so a label inside it would be cut off.
  const tip = document.createElement('div');
  tip.className = 'azd-tip';
  tip.hidden = true;
  tip.setAttribute('aria-hidden', 'true'); // the tab is named already
  root.append(tip);
  const hideTip = () => { tip.hidden = true; };
  function showTip(event) {
    const tab = root.dataset.collapsed === 'true' && event.target.closest?.('.azd-tab');
    if (!tab) { hideTip(); return; }
    const box = tab.getBoundingClientRect();
    tip.textContent = $('.azd-tab-label', tab).textContent;
    tip.style.left = `${box.right + 10}px`;
    tip.style.top = `${box.top + box.height / 2}px`;
    tip.hidden = false;
  }
  document.addEventListener('pointerover', showTip);
  document.addEventListener('focusin', showTip);
  $('#azd-nav').addEventListener('scroll', hideTip);

  // ---------- clipboard and toast ----------
  let toastTimer;
  function toast(message) {
    const el = $('#azd-toast');
    el.textContent = message;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { el.textContent = ''; }, 1800);
  }

  async function copyText(text) {
    try {
      await navigator.clipboard.writeText(text);
      return true;
    } catch { /* insecure context or permission denied: use the textarea fallback */ }
    const previous = document.activeElement;
    const area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.cssText = 'position:fixed;top:0;left:0;opacity:0';
    root.append(area);
    area.select();
    let copied = false;
    try { copied = document.execCommand('copy'); } catch { /* ignore */ }
    area.remove();
    previous?.focus();
    return copied;
  }

  // Copy source: an explicit data-copy, else the nearest code block, else the row's search text.
  async function copyFrom(button) {
    const text = button.dataset.copy
      || button.closest('.azd-code')?.querySelector('pre')?.textContent
      || button.closest('[data-filter]')?.dataset.filter
      || '';
    const what = (button.getAttribute('aria-label') || '').replace(/^Copy /, '');
    toast((await copyText(text)) ? `Copied ${what}` : 'Copy failed: select the text manually');
  }

  // ---------- trace drawer ----------
  const drawer = { dialog: $('#azd-drawer'), body: $('#azd-drawer-body'), page: $('#azd-drawer-page'), from: null, wanted: '' };

  // Shows the trace a link leads to: the content of its page, which the server escaped.
  async function openTrace(link) {
    const url = link.href;
    drawer.wanted = url;
    drawer.page.href = url;
    if (!drawer.dialog.open) {
      drawer.from = link;
      drawer.dialog.showModal();
    }
    drawer.body.replaceChildren(sqlNode('p', 'Loading', 'azd-muted'));
    drawer.body.focus();
    let content;
    try {
      const response = await fetch(url, { cache: 'no-store', credentials: 'same-origin' });
      const main = new DOMParser().parseFromString(await response.text(), 'text/html').querySelector('.azd-trace-page');
      if (!main) throw new Error(`The trace could not be read: HTTP ${response.status}`); // one no longer kept has a page that says so
      $('.azd-trace-back', main)?.remove();
      content = [...document.importNode(main, true).childNodes];
    } catch (error) {
      content = [sqlNode('p', error.message, 'azd-sql-error')];
    }
    if (drawer.wanted !== url || !drawer.dialog.open) return; // another one was asked for, or it was closed
    drawer.body.replaceChildren(...content);
    drawer.body.scrollTop = 0;
  }

  drawer.dialog.addEventListener('close', () => {
    drawer.wanted = '';
    drawer.body.replaceChildren();
    if (drawer.from?.isConnected) drawer.from.focus();
  });

  // ---------- command palette ----------
  const palette = { dialog: $('#azd-palette'), input: $('#azd-palette-input'), list: $('#azd-palette-list'), sources: [], items: [], active: 0 };

  function showRoute(row) {
    selectTab('routes');
    clearFilters();
    row.closest('details').open = true;
    row.tabIndex = -1;
    row.scrollIntoView({ block: 'center' });
    row.focus();
  }

  function showLog(entry) {
    selectTab('logs');
    clearFilters();
    state.levelsOff.delete(entry.dataset.level);
    syncToggles();
    entry.open = true;
    entry.scrollIntoView({ block: 'center' });
    $('summary', entry).focus();
  }

  // Palette entries: what is shown (`label`), what is searched (`search`, lower-cased once) and what runs.
  // Log entries are searched by their full text (request id, endpoint, ...), not just the visible summary.
  function paletteSources() {
    const item = (kind, label, run, search = label) => ({ kind, label, run, search: search.toLowerCase() });
    const go = tabs().map((tab) => item('Tab', `Go to ${$('.azd-tab-label', tab).textContent}`, () => selectTab(tab.dataset.tab, { focus: true })));
    const actions = [
      item('Action', 'Toggle light / dark theme', toggleTheme),
      item('Action', 'Refresh data now', () => refresh(true)),
      item('Action', 'Toggle live auto-refresh', toggleAuto),
      item('Action', 'Collapse / expand sidebar', toggleSidebar),
      item('Action', 'Clear recorded metrics', clearMetrics),
    ];
    const routes = $$('[data-route]').map((row) => item('Route', `${row.dataset.method} ${row.dataset.route}`, () => showRoute(row)));
    const logs = $$('[data-palette="log"]').map((entry) => item(
      'Log', $$('summary > *', entry).map((part) => part.textContent).join(' '), () => showLog(entry), entry.dataset.filter,
    ));
    const tables = database.palette().map(({ name, run }) => item('Table', name, run));
    return [...go, ...actions, ...routes, ...tables, ...logs];
  }

  function renderPalette() {
    const terms = palette.input.value.toLowerCase().split(/\s+/).filter(Boolean);
    const pool = terms.length ? palette.sources : palette.sources.filter((item) => item.kind === 'Tab' || item.kind === 'Action');
    palette.items = pool.filter((item) => terms.every((term) => item.search.includes(term))).slice(0, 50);
    palette.active = 0;
    const rows = palette.items.map((item, i) => {
      const row = document.createElement('li');
      row.id = `azd-option-${i}`;
      row.dataset.index = i;
      row.setAttribute('role', 'option');
      const label = document.createElement('span');
      label.textContent = item.label;
      const kind = document.createElement('span');
      kind.className = 'azd-palette-kind';
      kind.textContent = item.kind;
      row.append(label, kind);
      return row;
    });
    if (!rows.length) {
      const none = document.createElement('li');
      none.className = 'azd-palette-empty';
      none.setAttribute('role', 'presentation');
      none.textContent = 'No matches';
      rows.push(none);
    }
    palette.list.replaceChildren(...rows);
    markActive();
  }

  function markActive() {
    $$('[role="option"]', palette.list).forEach((row, i) => {
      row.setAttribute('aria-selected', String(i === palette.active));
      if (i === palette.active) row.scrollIntoView({ block: 'nearest' });
    });
    palette.input.setAttribute('aria-activedescendant', palette.items.length ? `azd-option-${palette.active}` : '');
  }

  function openPalette() {
    if (palette.dialog.open) return;
    if (drawer.dialog.open) drawer.dialog.close();
    palette.sources = paletteSources();
    palette.input.value = '';
    renderPalette();
    palette.dialog.showModal();
    palette.input.focus();
  }

  function runPaletteItem(index) {
    const item = palette.items[index];
    if (!item) return;
    palette.dialog.close();
    item.run();
  }

  function paletteKey(event) {
    const count = palette.items.length;
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault();
      palette.active = (palette.active + (event.key === 'ArrowDown' ? 1 : -1) + count) % Math.max(count, 1);
      markActive();
    } else if (event.key === 'Enter') {
      event.preventDefault();
      runPaletteItem(palette.active);
    }
  }

  // ---------- live refresh ----------
  function toggleAuto() {
    state.auto = !state.auto;
    store.set('auto', state.auto ? 'on' : 'off');
    $('[data-action="auto"]').setAttribute('aria-pressed', String(state.auto));
    renderStatus();
  }

  function renderStatus() {
    const age = Math.floor((Date.now() - state.updatedAt) / 1000);
    $('#azd-updated').textContent = state.auto ? 'Live' : 'Paused';
    $('#azd-age').textContent = state.auto ? `${age}s` : '';
  }

  // Automatic refreshes wait while the user is mid-task: palette open, an inspector drawer open,
  // focus inside the panels (it would be lost on swap) or text selected for copying.
  const userBusy = () => document.hidden || palette.dialog.open || drawer.dialog.open || $('.azd-log[open]')
    || $('#azd-panels').contains(document.activeElement) || String(getSelection()).length > 0;

  // Re-fetch the page and swap only the [data-live] regions, so the open tab, filters and toggles survive.
  async function refresh(force = false) {
    if (!force && userBusy()) return;
    try {
      const response = await fetch(location.pathname + location.search, { cache: 'no-store', credentials: 'same-origin' });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const next = new DOMParser().parseFromString(await response.text(), 'text/html');
      $$('[data-live]').forEach((el) => {
        const fresh = next.getElementById(el.id);
        if (!fresh) return;
        const clone = document.importNode(fresh, true);
        const scrolled = $$('[data-keep], [data-keep] *', el).filter((node) => node.scrollTop || node.scrollLeft)
          .map((node) => [node, node.scrollLeft, node.scrollTop]);
        $$('[data-keep]', clone).forEach((node) => {
          const kept = document.getElementById(node.id);
          if (kept) node.replaceWith(kept); // moved, with what was typed and shown in it
        });
        $$('[data-fold]', el).forEach((fold) => {
          const same = $(`[data-fold="${CSS.escape(fold.dataset.fold)}"]`, clone);
          if (same) same.open = fold.open; // as the reader left it
        });
        el.replaceWith(clone);
        scrolled.forEach(([node, left, top]) => { node.scrollLeft = left; node.scrollTop = top; }); // lost on the way
      });
      database.refreshed();
      selectTab(state.tab, { hash: false });
      syncToggles();
      applyFilters();
      state.updatedAt = Date.now();
    } catch {
      $('#azd-updated').textContent = 'Offline';
      $('#azd-age').textContent = '';
    }
  }

  // ---------- results ----------
  const sqlNode = (tag, text, className) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    node.textContent = text;
    return node;
  };

  function resultTable(columns, rows) {
    const table = sqlNode('table', '', 'azd-table');
    const head = table.createTHead().insertRow();
    columns.forEach((column) => { const th = sqlNode('th', column); th.scope = 'col'; head.append(th); });
    const body = table.createTBody();
    rows.forEach((row) => {
      const tr = body.insertRow();
      row.forEach((value) => tr.append(sqlNode('td', value === null ? 'NULL' : value, 'azd-mono azd-wrap')));
    });
    const scroll = sqlNode('div', '', 'azd-scroll');
    scroll.append(table);
    return scroll;
  }

  // ---------- tools: shared ----------
  const HISTORY = 20;

  // Calls one of the dashboard's own endpoints; throws the server's reason when it refuses.
  async function callTool(path, body) {
    const response = await fetch(`${location.pathname}/${path}`, {
      method: body ? 'POST' : 'GET',
      cache: 'no-store',
      credentials: 'same-origin',
      headers: { 'X-Requested-With': 'azu-dashboard', ...(body && { 'Content-Type': 'application/json' }) },
      body: body && JSON.stringify(body),
    });
    const answer = await response.json().catch(() => ({}));
    if (!response.ok) throw Object.assign(new Error(answer.error || `HTTP ${response.status}`), { answer });
    return answer;
  }

  function readHistory(key) {
    try { const list = JSON.parse(store.get(key)); return Array.isArray(list) ? list : []; } catch { return []; }
  }

  function remember(key, entry) {
    const same = JSON.stringify(entry);
    store.set(key, JSON.stringify([entry, ...readHistory(key).filter((old) => JSON.stringify(old) !== same)].slice(0, HISTORY)));
  }

  // Fills a history <select>, whose first option is its title.
  function renderHistory(select, key, label) {
    if (!select) return;
    select.replaceChildren(select.options[0], ...readHistory(key).map((entry, i) => new Option(label(entry).slice(0, 80), i)));
    select.selectedIndex = 0;
  }

  const output = (text) => { const node = sqlNode('pre', text, 'azd-output'); node.tabIndex = 0; return node; };

  // ---------- tools: CQL runner ----------
  const cqlHistory = () => renderHistory($('#azd-cql-history'), 'cql', (code) => code.replace(/\s+/g, ' '));

  async function runCql(mode = 'run') {
    const code = $('#azd-cql-code')?.value;
    const buttons = $$('[data-action="cql-run"]');
    if (!code?.trim() || buttons[0].disabled) return;
    const commit = $('#azd-cql-commit').checked;
    const out = $('#azd-cql-result');
    remember('cql', code);
    cqlHistory();
    const focused = document.activeElement;
    buttons.forEach((button) => { button.disabled = true; });
    out.replaceChildren(sqlNode('p', 'Compiling and running. The first run takes longest.', 'azd-muted'));
    try {
      showCql(out, await callTool('cql', { code, commit, mode }), mode);
    } catch (error) {
      out.replaceChildren(sqlNode('p', error.message, 'azd-sql-error'));
    }
    buttons.forEach((button) => { button.disabled = false; });
    if (document.activeElement === document.body && buttons.includes(focused)) focused.focus(); // disabling took it away
  }

  // The database's plan for each statement the snippet sent.
  function showPlans(out, result, mode) {
    const analyze = mode === 'explain_analyze';
    if (analyze && !result.analyzes) out.append(sqlNode('p', 'The runner can only time statements on PostgreSQL. This is the plan without times.', 'azd-muted'));
    if (!result.plans.length) out.append(sqlNode('p', 'The snippet sent no statement that has a plan.', 'azd-muted'));
    for (const plan of result.plans) {
      out.append(sqlNode('h4', plan.count > 1 ? `Plan (sent ${plan.count} times)` : 'Plan'), sqlNode('code', plan.sql, 'azd-plan-sql'));
      if (analyze && result.analyzes && !plan.analyzed && !plan.error) out.append(sqlNode('p', 'Not timed: only a read is run a second time.', 'azd-muted'));
      if (plan.error) out.append(sqlNode('p', plan.error, 'azd-sql-error'));
      else out.append(plan.text ? output(plan.text) : sqlNode('p', 'The database has no steps to show for it.', 'azd-muted'));
    }
    const more = result.plan_count - result.plans.length;
    if (more > 0) out.append(sqlNode('p', `${more} more statement(s) were not explained.`, 'azd-muted'));
  }

  function showCql(out, run, mode) {
    const result = run.result;
    const error = run.error || result?.error;
    const times = [`compiled in ${(run.compile_ms / 1000).toFixed(1)} s`];
    if (result && !result.plans) times.unshift(`ran in ${result.ms.toFixed(1)} ms`); // with plans, the time to explain is in it
    if (result) times.unshift(result.committed ? 'Committed' : 'Rolled back');
    out.replaceChildren(sqlNode('p', times.join(', '), 'azd-muted'));
    if (error) out.append(sqlNode('p', run.line ? `Line ${run.line}: ${error}` : error, 'azd-sql-error'));
    if (result?.plans) showPlans(out, result, mode);
    const value = result?.plans ? null : result?.value; // the plans are what was asked for
    if (value?.columns) {
      out.append(sqlNode('p', `${value.rows.length} row(s)${value.truncated ? ', more were left out' : ''}`, 'azd-muted'));
      out.append(resultTable(value.columns, value.rows));
    } else if (value) {
      out.append(output(value.text + (value.truncated ? '\n... (cut)' : '')));
    }
    if (run.output) out.append(sqlNode('h4', 'Printed'), output(run.output));
    if (result?.statements.length) {
      const more = result.statement_count - result.statements.length;
      out.append(sqlNode('h4', `SQL${more > 0 ? ` (the first ${result.statements.length} of ${result.statement_count})` : ''}`));
      out.append(resultTable(['Statement', 'Time'], result.statements.map((s) => [s.error ? `${s.sql}\n${s.error}` : s.sql, `${s.ms.toFixed(2)} ms`])));
    }
  }

  // ---------- tools: REST client ----------
  const REST_SHOWN = 1000000; // characters of a response body that are shown
  let restAbort = null;
  const restField = (name) => $(`#azd-rest-${name}`);
  const restHistory = () => renderHistory(restField('history'), 'rest', (entry) => `${entry.method} ${entry.path}`);

  // One input per `:param` or `*glob` in the path; values already typed stay.
  function renderRestParams() {
    const box = restField('params');
    if (!box) return;
    const typed = Object.fromEntries($$('input', box).map((input) => [input.dataset.param, input.value]));
    const names = [...restField('path').value.matchAll(/\/([:*]\w+)/g)].map((found) => found[1]);
    if (names.join() === Object.keys(typed).join()) return;
    box.replaceChildren(...names.map((name) => {
      const field = sqlNode('div', '', 'azd-rest-field');
      const title = sqlNode('label', name);
      const input = document.createElement('input');
      input.id = `azd-rest-param-${name.slice(1)}`;
      input.className = 'azd-input azd-mono';
      input.dataset.param = name;
      input.value = typed[name] || '';
      title.htmlFor = input.id;
      field.append(title, input);
      return field;
    }));
  }

  function fillRest({ method, path, query = '', body = '' }) {
    restField('method').value = method;
    restField('path').value = path;
    restField('query').value = query;
    restField('body').value = body;
    renderRestParams();
  }

  function tryRoute(button) {
    selectTab('rest');
    fillRest({ method: button.dataset.verb, path: button.dataset.path });
    restField('route').value = `${button.dataset.verb} ${button.dataset.path}`;
    ($('input', restField('params')) || restField('path')).focus();
  }

  const lines = (text, separator) => text.split('\n').filter((line) => line.trim()).map((line) => {
    const at = line.indexOf(separator);
    return at < 0 ? [line.trim(), ''] : [line.slice(0, at).trim(), line.slice(at + 1).trim()];
  });

  // The request the form describes; throws with what is wrong with it.
  function restRequest() {
    const method = restField('method').value;
    const params = Object.fromEntries($$('input', restField('params')).map((input) => [input.dataset.param, input.value]));
    const path = restField('path').value.trim().replace(/\/([:*]\w+)/g, (_, name) => {
      if (!params[name]) throw new Error(`Give ${name} a value`);
      return `/${name[0] === '*' ? params[name].split('/').map(encodeURIComponent).join('/') : encodeURIComponent(params[name])}`;
    });
    const url = new URL(path, location.origin);
    if (!path.startsWith('/') || url.origin !== location.origin) throw new Error('The path must start with / and stay in this app');
    lines(restField('query').value, '=').forEach(([name, value]) => url.searchParams.append(name, value));
    const headers = new Headers(lines(restField('headers').value, ':'));
    const text = restField('body').value;
    const body = text && !['GET', 'HEAD'].includes(method) ? text : undefined;
    if (body && !headers.has('Content-Type')) headers.set('Content-Type', 'application/json');
    return { method, url, headers, body };
  }

  async function sendRest() {
    if (restAbort) return;
    const out = restField('result');
    let request;
    try {
      request = restRequest();
    } catch (error) {
      out.replaceChildren(sqlNode('p', error.message, 'azd-sql-error'));
      return;
    }
    remember('rest', Object.fromEntries(['method', 'path', 'query', 'body'].map((name) => [name, restField(name).value])));
    restHistory();
    restAbort = new AbortController();
    restButtons();
    out.replaceChildren(sqlNode('p', 'Sending', 'azd-muted'));
    const cookies = restField('cookies').checked;
    try {
      if (cookies && restField('csrf')?.checked && !['GET', 'HEAD', 'OPTIONS'].includes(request.method)) {
        const { header, token } = await callTool('csrf.json');
        if (header && !request.headers.has(header)) request.headers.set(header, token);
      }
      const started = performance.now();
      const response = await fetch(request.url, {
        method: request.method, headers: request.headers, body: request.body, cache: 'no-store',
        credentials: cookies ? 'same-origin' : 'omit', signal: restAbort.signal,
      });
      await showResponse(out, response, started);
    } catch (error) {
      const stopped = error.name === 'AbortError';
      if (!stopped || !$('.azd-output', out)) out.replaceChildren();
      out.append(sqlNode('p', stopped ? 'Stopped' : error.message, stopped ? 'azd-muted' : 'azd-sql-error'));
    }
    restAbort = null;
    restButtons();
  }

  function restButtons() {
    $('[data-action="rest-send"]').disabled = !!restAbort;
    $('[data-action="rest-stop"]').disabled = !restAbort;
  }

  // Shows the status and headers at once and the body as it arrives, so an event stream can be watched.
  async function showResponse(out, response, started) {
    const summary = sqlNode('p', '');
    const badge = sqlNode('strong', `${response.status} ${response.statusText}`.trim(), response.ok ? '' : 'azd-sql-error');
    const facts = sqlNode('span', '', 'azd-muted');
    summary.append(badge, facts);
    const body = output('');
    out.replaceChildren(summary);
    if (response.redirected) out.append(sqlNode('p', `Redirected to ${response.url}`, 'azd-muted'));
    out.append(sqlNode('h4', 'Body'), body, sqlNode('h4', 'Headers'), resultTable(['Name', 'Value'], [...response.headers]));

    const type = response.headers.get('Content-Type') || '';
    const readable = !type || /^text\/|json|xml|javascript|x-www-form-urlencoded/i.test(type);
    const decoder = new TextDecoder();
    let text = '';
    let size = 0;
    const measure = () => { facts.textContent = ` in ${Math.round(performance.now() - started)} ms, ${size} bytes`; };
    measure();
    const reader = response.body?.getReader();
    while (reader) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.length;
      measure();
      if (!readable || text.length >= REST_SHOWN) continue;
      text += decoder.decode(value, { stream: true });
      body.textContent = text;
    }
    if (!readable) text = `${size} bytes of ${type}`;
    else if (text.length > REST_SHOWN) text = `${text.slice(0, REST_SHOWN)}\n... (cut)`;
    else if (/json/i.test(type)) { try { text = JSON.stringify(JSON.parse(text), null, 2); } catch { /* shown as it came */ } }
    body.textContent = text || '(empty)';
  }

  async function copyAsCommand() {
    const quote = (text) => `'${text.replaceAll("'", "'\\''")}'`;
    try {
      const { method, url, headers, body } = restRequest();
      const parts = ['curl', method === 'HEAD' ? '--head' : `-X ${method}`, quote(url.href)];
      headers.forEach((value, name) => parts.push(`-H ${quote(`${name}: ${value}`)}`));
      if (body) parts.push(`--data-raw ${quote(body)}`);
      toast((await copyText(parts.join(' '))) ? 'Copied as curl' : 'Copy failed');
    } catch (error) {
      toast(error.message);
    }
  }

  // ---------- tools: task runner ----------
  let taskShown = null; // the run whose output is on screen

  function showTask(run) {
    const seconds = `${(run.duration_ms / 1000).toFixed(1)} s`;
    const summary = run.state === 'running' ? `${run.task} has been running for ${seconds}` : `${run.task}: ${run.state} in ${seconds}`;
    const out = $('#azd-task-result');
    const before = $('.azd-output', out);
    const follow = !before || before.scrollTop + before.clientHeight >= before.scrollHeight - 4;
    const top = before?.scrollTop;
    const printed = output(run.output + (run.truncated ? '\n... (the rest was dropped)' : '') || '(no output)');
    out.replaceChildren(sqlNode('p', summary, 'azd-muted'));
    if (run.error) out.append(sqlNode('p', run.error, 'azd-sql-error'));
    out.append(printed);
    printed.scrollTop = follow ? printed.scrollHeight : top;
  }

  async function followTask(id) {
    taskShown = id;
    try {
      while (taskShown === id) {
        const run = await callTool(`tasks/runs/${id}`);
        if (taskShown !== id) return;
        showTask(run);
        if (run.state !== 'running') break;
        await new Promise((resolve) => { setTimeout(resolve, 500); });
      }
    } catch (error) {
      if (taskShown === id) $('#azd-task-result').replaceChildren(sqlNode('p', error.message, 'azd-sql-error'));
    }
  }

  async function runTask(name) {
    try {
      const { id } = await callTool('tasks/run', { name });
      refresh(true);
      await followTask(id);
      refresh(true);
    } catch (error) {
      toast(error.message);
    }
  }

  // ---------- added panels ----------
  // A button of a panel made with `Azu::Dev.panel`: the server's `perform` answers the sentence to show.
  async function runPanel({ dataset }) {
    if (dataset.confirm && !confirm(dataset.confirm)) return;
    try {
      const { message } = await callTool('panels/run', { panel: dataset.panel, action: dataset.run, value: dataset.value });
      toast(message);
    } catch (error) {
      toast(error.message);
    }
    refresh(true);
  }

  async function clearMetrics() {
    if (!confirm('Clear all recorded metrics? This resets request, cache and component history.')) return;
    await fetch(`${location.pathname}?clear=true`, { redirect: 'manual' });
    await refresh(true);
    toast('Metrics cleared');
  }

  // ---------- Database tab ----------
  const showTab = (id) => selectTab(id);
  const database = window.azdDatabase({ $, $$, callTool, node: sqlNode, remember, readHistory, renderHistory, showTab });

  // ---------- wiring ----------
  const actions = {
    tab: (el) => selectTab(el.dataset.tab, { focus: el.matches('[role="tab"]') }),
    palette: openPalette,
    theme: toggleTheme,
    sidebar: toggleSidebar,
    auto: toggleAuto,
    refresh: () => refresh(true),
    clear: clearMetrics,
    ...database.actions,
    'cql-run': (el) => runCql(el.dataset.mode),
    'rest-try': tryRoute,
    'rest-send': sendRest,
    'rest-stop': () => restAbort?.abort(),
    'rest-curl': copyAsCommand,
    'task-run': (el) => runTask(el.dataset.task),
    'task-show': (el) => followTask(el.dataset.run),
    'panel-run': runPanel,
    copy: copyFrom,
    trace: openTrace,
    // A card that opens a tab, with its list narrowed to what the card counts.
    show: ({ dataset: { tab, flag } }) => {
      if (tab === 'database') database.follow('');
      setFlag(tab === 'database' ? 'queries' : tab, flag);
      selectTab(tab, { focus: true });
    },
    'drawer-close': () => drawer.dialog.close(),
    flag: (el) => {
      setFlag(el.closest('[data-flag-list]').dataset.flagList, el.dataset.flag);
      selectTab(state.tab); // the address says which
    },
    level: (el) => { toggleSet(state.levelsOff, el.dataset.level); syncToggles(); },
    method: (el) => { toggleSet(state.methods, el.dataset.method); syncToggles(); applyFilters(); },
  };

  document.addEventListener('click', (event) => {
    if (event.target === palette.dialog || event.target === drawer.dialog) { event.target.close(); return; }
    const option = event.target.closest('#azd-palette-list [data-index]');
    if (option) { runPaletteItem(Number(option.dataset.index)); return; }
    const trigger = event.target.closest('[data-action]');
    // A link opened in another tab or window goes to its page.
    if (trigger && !(trigger.href && (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey))) {
      event.preventDefault();
      actions[trigger.dataset.action]?.(trigger);
    }
  });

  document.addEventListener('keydown', (event) => {
    if (database.key(event)) { event.preventDefault(); return; }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
      event.preventDefault();
      palette.dialog.open ? palette.dialog.close() : openPalette();
    } else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && event.target.closest?.('#azd-cql, #azd-rest')) {
      event.preventDefault();
      event.target.closest('#azd-cql') ? runCql() : sendRest();
    } else if (event.target === palette.input) {
      paletteKey(event);
    } else if (event.target.matches?.('[role="tab"]') && tabKey(event)) {
      event.preventDefault();
    } else if (event.key === '/' && !isTyping(event.target) && !event.metaKey && !event.ctrlKey) {
      event.preventDefault();
      filterInput.focus();
    } else if (event.key === '[' && !isTyping(event.target) && !event.metaKey && !event.ctrlKey) {
      toggleSidebar();
    } else if (event.key === 'Escape' && event.target === filterInput) {
      if (filterInput.value) clearFilters(); else filterInput.blur();
    }
  });

  document.addEventListener('input', (event) => {
    if (event.target === filterInput) {
      state.query = filterInput.value;
      applyFilters();
    } else if (event.target === palette.input) {
      renderPalette();
    } else if (database.input(event)) {
      // the SQL editor's
    } else if (event.target.id === 'azd-rest-path') {
      renderRestParams();
    }
  });

  document.addEventListener('change', (event) => {
    const { id, value } = event.target;
    if (!value) return;
    if (id === 'azd-cql-history') {
      $('#azd-cql-code').value = readHistory('cql')[value] ?? '';
      event.target.selectedIndex = 0;
    } else if (id === 'azd-rest-history') {
      const entry = readHistory('rest')[value];
      if (entry) fillRest(entry);
      event.target.selectedIndex = 0;
    } else if (id === 'azd-rest-route') {
      const [method, path] = value.split(' ');
      fillRest({ method, path });
    }
  });

  prefersLight.addEventListener('change', () => { if (!store.get('theme')) setTheme(prefersLight.matches ? 'light' : 'dark', false); });
  // `#tab`, `#requests/<flag>` or `#database/<section>/<table>`.
  function openHash(fallback) {
    const [id, ...rest] = location.hash.slice(1).split('/');
    const known = document.getElementById(`tab-${id}`);
    if (id === 'database') database.follow(rest.join('/'));
    if (id === 'requests') setFlag('requests', rest[0] || '');
    selectTab(known ? id : fallback, { hash: false });
  }
  addEventListener('hashchange', () => openHash(state.tab));

  // The tab list is vertical beside the content and horizontal on narrow screens / small iframes.
  const narrow = matchMedia('(max-width: 860px)');
  const syncOrientation = () => $('[role="tablist"]').setAttribute('aria-orientation', narrow.matches ? 'horizontal' : 'vertical');
  narrow.addEventListener('change', syncOrientation);

  // ---------- init ----------
  const apple = /Mac|iPhone|iPad/.test(navigator.userAgentData?.platform || navigator.platform);
  $$('.azd-mod').forEach((el) => { el.textContent = apple ? '⌘K' : 'Ctrl K'; });
  setTheme(root.dataset.theme === 'light' ? 'light' : 'dark', false);
  setCollapsed(root.dataset.collapsed === 'true');
  $('[data-action="auto"]').setAttribute('aria-pressed', String(state.auto));
  syncOrientation();
  syncToggles();
  database.start();
  database.refreshed();
  openHash('overview');
  renderStatus();
  cqlHistory();
  restHistory();
  setInterval(renderStatus, 1000);
  setInterval(() => { if (state.auto) refresh(); }, REFRESH_MS);
})();
