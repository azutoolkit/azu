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
 *   database the Database tab's sections, rows and SQL editor live in `database.js`, the CQL Runner in `cql.js`; their
 *            editor is `editor.js`
 *   tools    the REST client and task runner; their forms are `[data-keep]`, so a refresh leaves them alone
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
    parts: {}, // the open part of each tab that has parts (see `part_tabs`)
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
    if (id === 'requests') return state.flags.requests ? `/${state.flags.requests}` : '';
    const part = $$(`[data-action="part"][data-tab="${CSS.escape(id)}"]`).findIndex((el) => el.dataset.part === state.parts[id]);
    return part > 0 ? `/${state.parts[id]}` : ''; // the first is what a tab opens with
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

  const loadScript = (src) => new Promise((resolve, reject) => {
    document.head.append(Object.assign(document.createElement('script'), { src, onload: resolve, onerror: reject }));
  });

  // Draws the charts of the tab that is open: a hidden one has no size to lay it out by.
  function drawCharts() {
    drawFlows();
    $$('.azd-panel.is-active .azd-mermaid').forEach((box) => {
      const source = chartSource(box);
      const drawn = drawings.get(box.id);
      if (drawn?.source === source) { showChart(box, drawn.svg); return; }
      mermaidLoad ??= loadScript(box.dataset.mermaid).then(() => window.mermaid);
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

  // ---------- workflows (Vue Flow) ----------
  // The server writes a list of steps with their data; on a page wide enough the canvas before it draws them instead. The
  // canvas is `[data-keep]`: a refresh leaves it, and brings a new list to draw.
  let flowLoad = null;
  const wide = window.matchMedia('(min-width: 721px)');

  function drawFlows() {
    $$('.azd-panel.is-active [data-flow]').forEach((list) => {
      const box = list.previousElementSibling;
      if (!wide.matches) { box.hidden = true; list.hidden = false; return; }
      if (list.closest('[hidden]:not([data-flow])')) return; // in a part that is not open
      flowLoad ??= loadScript(`${location.pathname}/flow.js`);
      flowLoad.then(() => {
        if (!list.isConnected || list.closest('[hidden]:not([data-flow])')) return;
        box.hidden = false;
        list.hidden = true;
        const sameBefore = box.dataset.drawn === list.dataset.flow;
        box.dataset.drawn = list.dataset.flow;
        if (!sameBefore) window.AzuFlow.draw(box, JSON.parse(list.dataset.flow));
      }).catch((error) => {
        box.hidden = true;
        list.hidden = false;
        console.warn('azu dashboard: workflow not drawn', error);
      });
    });
  }
  wide.addEventListener('change', drawFlows);

  function showPart(tab, part) {
    const buttons = $$(`[data-action="part"][data-tab="${CSS.escape(tab)}"]`);
    if (!buttons.length) return;
    const open = buttons.find((el) => el.dataset.part === part) || buttons[0];
    state.parts[tab] = open.dataset.part;
    buttons.forEach((el) => el.setAttribute('aria-pressed', String(el === open)));
    $$('[data-part-of]').forEach((el) => {
      const [of, name] = el.dataset.partOf.split('/');
      if (of === tab) el.hidden = name !== state.parts[tab];
    });
  }

  const showParts = () => new Set($$('[data-action="part"]').map((el) => el.dataset.tab)).forEach((tab) => showPart(tab, state.parts[tab]));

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
    toastTimer = setTimeout(() => { el.textContent = ''; }, Math.max(1800, message.length * 60));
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
      cql.start();
      showParts();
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

  // ---------- tools: REST client ----------
  const REST_SHOWN = 1000000; // characters of a response body that are shown
  let restAbort = null;
  let restExamples = []; // of the route that was picked
  const restField = (name) => $(`#azd-rest-${name}`);
  const restHistory = () => renderHistory(restField('history'), 'rest', (entry) => `${entry.method} ${entry.path}`);

  // One input per `:param` or `*glob` in the path; values already typed stay.
  function renderRestParams(values = {}) {
    const box = restField('params');
    if (!box) return;
    const typed = Object.fromEntries($$('input', box).map((input) => [input.dataset.param, input.value]));
    const names = [...restField('path').value.matchAll(/\/([:*]\w+)/g)].map((found) => found[1]);
    box.replaceChildren(...names.map((name) => {
      const field = sqlNode('label', name, 'azd-rest-param');
      const input = document.createElement('input');
      input.id = `azd-rest-param-${name.slice(1)}`;
      input.className = 'azd-input azd-mono';
      input.dataset.param = name;
      input.value = values[name.slice(1)] ?? typed[name] ?? '';
      field.append(input);
      return field;
    }));
  }

  function fillRest({ method, path, params = {}, query = '', body = '' }) {
    if (method) restField('method').value = method;
    if (path) restField('path').value = path;
    restField('query').value = query;
    restField('body').value = body;
    renderRestParams(params);
    showRestPart(body || !query ? 'body' : 'query');
  }

  function showRestPart(part) {
    $$('[data-rest-part]').forEach((el) => el.classList.toggle('is-off', el.dataset.restPart !== part));
    $$('[data-action="rest-part"]').forEach((el) => el.setAttribute('aria-pressed', String(el.dataset.part === part)));
  }

  // Fills in a route: its first example and who may call it. What is typed meanwhile is not overwritten.
  async function pickRoute(method, path) {
    const route = `${method} ${path}`;
    restField('route').value = route;
    fillRest({ method, path });
    showExamples([]);
    const untouched = () => restField('route').value === route && restField('path').value === path && !restField('body').value && !restField('query').value;
    try {
      const example = await callTool(`example.json?${new URLSearchParams({ method, path })}`);
      if (!untouched()) return;
      showExamples(example.variants);
      restField('roles').value = example.roles.join(' ');
      restField('scopes').value = example.scopes.join(' ');
      restField('mfa').checked = example.mfa;
      restField('access').textContent = `Who may call it: ${example.access}`;
      restField('access').hidden = false;
      fillRest(example.variants[0]);
    } catch { /* a route without a description is filled in by hand */ }
  }

  function showExamples(variants) {
    restExamples = variants;
    const select = restField('example');
    select.replaceChildren(select.options[0], ...variants.map((variant, i) => new Option(variant.name, i)));
    select.disabled = !variants.length;
    select.value = variants.length ? '0' : '';
  }

  function tryRoute(button) {
    selectTab('rest');
    pickRoute(button.dataset.verb, button.dataset.path);
    $('[data-action="rest-send"]').focus();
  }

  // Who the request is from, for `Dev::SignIn`; ASCII, since it goes in a header.
  function signIn() {
    if (!restField('signed').checked) return null;
    const words = (name) => restField(name).value.split(/[\s,]+/).filter(Boolean);
    const person = { name: restField('name').value.trim(), roles: words('roles'), scopes: words('scopes'), mfa: restField('mfa').checked };
    return JSON.stringify(person).replace(/[\u007f-\uffff]/g, (char) => `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`);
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
    const person = signIn();
    if (person) {
      headers.set('X-Azu-Sign-In', person);
      headers.set('X-Requested-With', 'azu-dashboard');
    }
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
    const params = Object.fromEntries($$('input', restField('params')).map((input) => [input.dataset.param.slice(1), input.value]));
    remember('rest', { ...Object.fromEntries(['method', 'path', 'query', 'body'].map((name) => [name, restField(name).value])), params });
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
    const received = [...response.headers];
    const headers = document.createElement('details');
    headers.append(sqlNode('summary', `${received.length} headers`), resultTable(['Name', 'Value'], received));
    out.append(body, headers);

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

  // Arguments left empty are not sent: the task's own default counts.
  async function runTask(button) {
    const given = [...button.closest('td').querySelectorAll('[data-argument]')].filter((field) => field.value !== '');
    try {
      const { id } = await callTool('tasks/run', { name: button.dataset.task, arguments: given.map((field) => `${field.dataset.argument}=${field.value}`) });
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

  // ---------- settings and flags ----------
  // Both are native modal dialogs with a form, outside what a refresh draws anew.
  function openDialog(id, values = {}) {
    const dialog = $(id);
    const form = $('form', dialog);
    form.reset();
    problem(form, '');
    Object.entries(values).forEach(([name, value]) => { form.elements[name].value = value; });
    dialog.showModal();
    ([...form.elements].find((el) => el.matches('input') && !el.value && !el.readOnly) || form.elements[0]).focus();
    return form;
  }

  function problem(form, message) {
    const el = $('[data-problem]', form);
    el.textContent = message;
    el.hidden = !message;
  }

  // Sends what a dialog asks for; it stays open with the reason when that is refused.
  async function submitDialog(form, path, body) {
    try {
      const { message } = await callTool(path, body);
      form.closest('dialog').close();
      form.reset();
      toast(message);
      refresh(true);
    } catch (error) {
      problem(form, error.message);
    }
  }

  function editSetting(name) {
    const form = openDialog('#azd-setting', { name });
    form.elements.name.readOnly = !!name;
    showSecret(form, false);
    $('#azd-setting-title').textContent = name ? `Change ${name}` : 'Add a setting';
    return form;
  }

  function showSecret(form, shown) {
    form.elements.secret.type = shown ? 'text' : 'password';
    $('[data-action="setting-reveal"]', form).setAttribute('aria-pressed', String(shown));
  }

  // What was typed is shown as it is; the value in use is asked for only while nothing was.
  async function revealSetting(form) {
    const { secret, name } = form.elements;
    const shown = secret.type === 'password';
    showSecret(form, shown);
    if (!shown || secret.value || !name.readOnly) return;
    try {
      const answer = await callTool('settings', { action: 'show', name: name.value });
      if (form.closest('dialog').open) secret.value = answer.secret;
    } catch (error) {
      problem(form, error.message);
    }
  }

  const forms = {
    panel: ({ dataset, elements }) => runPanel({ dataset: { ...dataset, value: elements.value.value.trim() } }),
    setting: (form) => submitDialog(form, 'settings', { action: 'save', name: form.elements.name.value, secret: form.elements.secret.value }),
    flag: ({ elements, elements: { name, description, percentage } }) => submitDialog(name.form, 'features', {
      action: 'create', name: name.value, description: description.value, default: elements.default.checked,
      percentage: percentage.value === '' ? null : Number(percentage.value),
    }),
  };

  async function switchFlag({ name, to }) {
    try {
      toast((await callTool('features', { action: to, name })).message);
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

  const cql = window.azdCQL({ $, $$, callTool, node: sqlNode, output, resultTable, remember, readHistory, renderHistory });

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
    ...cql.actions,
    'rest-try': tryRoute,
    'rest-send': sendRest,
    'rest-part': (el) => showRestPart(el.dataset.part),
    'rest-stop': () => restAbort?.abort(),
    'rest-curl': copyAsCommand,
    'task-run': (el) => runTask(el),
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
    'dialog-close': (el) => el.closest('dialog').close(),
    'setting-edit': (el) => editSetting(el.dataset.name),
    'setting-show': (el) => revealSetting(editSetting(el.dataset.name)),
    'setting-reveal': (el) => revealSetting(el.form),
    'setting-generate': ({ form }) => { if (form.reportValidity()) submitDialog(form, 'settings', { action: 'generate', name: form.elements.name.value }); },
    'flag-new': () => openDialog('#azd-flag'),
    'flag-switch': (el) => switchFlag(el.dataset),
    part: ({ dataset }) => { showPart(dataset.tab, dataset.part); selectTab(state.tab); },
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

  document.addEventListener('submit', (event) => {
    const { form } = event.target.dataset;
    if (!form) return;
    event.preventDefault();
    forms[form](event.target);
  });

  // A value that was shown or typed does not stay behind a closed dialog.
  $('#azd-setting').addEventListener('close', ({ target }) => $('form', target).reset());

  document.addEventListener('keydown', (event) => {
    if (event.defaultPrevented) return; // an editor's
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
      event.preventDefault();
      palette.dialog.open ? palette.dialog.close() : openPalette();
    } else if (event.key === 'Enter' && event.target.dataset?.argument) {
      runTask(event.target.closest('td').querySelector('[data-action="task-run"]'));
    } else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && event.target.closest?.('#azd-cql, #azd-rest')) {
      event.preventDefault();
      event.target.closest('#azd-cql') ? cql.run() : sendRest();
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
    } else if (event.target.id === 'azd-rest-path') {
      renderRestParams();
    }
  });

  document.addEventListener('change', (event) => {
    const { id, value } = event.target;
    if (!value) return;
    if (id === 'azd-cql-history') {
      cql.open(readHistory('cql')[value]);
      event.target.selectedIndex = 0;
    } else if (id === 'azd-rest-history') {
      const entry = readHistory('rest')[value];
      if (entry) {
        restField('route').value = '';
        showExamples([]);
        fillRest(entry);
      }
      event.target.selectedIndex = 0;
    } else if (id === 'azd-rest-route') {
      const [method, path] = value.split(' ');
      pickRoute(method, path);
    } else if (id === 'azd-rest-example') {
      fillRest(restExamples[value]);
    }
  });

  prefersLight.addEventListener('change', () => { if (!store.get('theme')) setTheme(prefersLight.matches ? 'light' : 'dark', false); });
  // `#tab`, `#requests/<flag>` or `#database/<section>/<table>`.
  function openHash(fallback) {
    const [id, ...rest] = location.hash.slice(1).split('/');
    const known = document.getElementById(`tab-${id}`);
    if (id === 'database') database.follow(rest.join('/'));
    if (id === 'requests') setFlag('requests', rest[0] || '');
    showPart(id, rest[0]);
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
  showParts();
  cql.start();
  database.refreshed();
  openHash('overview');
  renderStatus();
  restHistory();
  setInterval(renderStatus, 1000);
  setInterval(() => { if (state.auto) refresh(); }, REFRESH_MS);
})();
