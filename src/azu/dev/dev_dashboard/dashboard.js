/*
 * Azu development dashboard behaviour. Vanilla JS, no dependencies, no build step.
 *
 * Layout of this file:
 *   state    one object holding everything the UI can change
 *   helpers  DOM shortcuts and guarded localStorage
 *   views    small functions that apply `state` to the DOM (tabs, filters, theme, ...)
 *   drawers  one trace over the list, and one box of the architecture map beside it, each taken from a page of its own
 *   palette  the Ctrl/Cmd+K command palette (a native modal <dialog>, so focus is trapped)
 *   refresh  soft auto-refresh that swaps the server-rendered `[data-live]` regions
 *   database the Database tab's sections, rows and SQL editor live in `database.js`, the CQL Runner in `cql.js`; their
 *            editor is `editor.js`
 *   diagrams the Catalog's map and tables are drawn by `map.js` and `erd.js`, both on `canvas.js`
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
  const FOLLOW_MS = 1500; // while a workflow is going on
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

  // On a narrow page the tabs are a row that scrolls: the open one goes to its middle. The page itself never moves.
  function centreTab(tab) {
    const nav = tab.closest('.azd-nav');
    if (nav.scrollWidth > nav.clientWidth) nav.scrollLeft += tab.getBoundingClientRect().left - nav.getBoundingClientRect().left - (nav.clientWidth - tab.offsetWidth) / 2;
  }

  function selectTab(id, { focus = false, hash = true } = {}) {
    const tab = document.getElementById(`tab-${id}`);
    if (!tab) return;
    const entering = state.tab !== id;
    state.tab = id;
    if (id !== 'catalog') showBox(null);
    tabs().forEach((t) => {
      t.setAttribute('aria-selected', String(t === tab));
      t.tabIndex = t === tab ? 0 : -1;
    });
    centreTab(tab);
    // It fades in when a person opens it, never when a refresh puts new markup in its place
    $$('.azd-panel').forEach((panel) => {
      const open = panel.id === `panel-${id}`;
      panel.classList.toggle('is-active', open);
      panel.classList.toggle('is-entering', open && entering);
    });
    if (focus) tab.focus();
    if (hash) { try { history.replaceState(null, '', `#${id}${addressOf(id)}`); } catch { /* sandboxed frame */ } }
    announceFilter();
    drawCharts();
    diagrams.forEach((diagram) => diagram.start());
  }

  // ---------- chart (Mermaid): the middleware flowchart ----------
  // The server writes a chart's structure; the colours come from the theme's tokens, resolved here because
  // Mermaid needs plain colours. Mermaid is fetched from the dashboard's own path the first time a chart is shown.
  // Until it has drawn, and if it cannot, the plain list under it stays. A drawing is kept, so a refresh that
  // brings the same chart puts it back at once.
  let mermaidLoad = null;
  const drawings = new Map(); // id of the chart's box -> { source, svg }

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

  const chartSource = (box) => `${$('pre', box).textContent}\n${pipelineStyle(box)}`;

  function showChart(box, svg) {
    $('.azd-mermaid-out', box).innerHTML = svg;
    box.hidden = false;
    box.nextElementSibling.hidden = true;
  }

  const loadScript = (src) => new Promise((resolve, reject) => {
    document.head.append(Object.assign(document.createElement('script'), { src, onload: resolve, onerror: reject }));
  });

  // Draws the charts of the tab that is open: a hidden one has no size to lay it out by.
  function drawCharts() {
    $$('.azd-panel.is-active .azd-mermaid').forEach((box) => {
      const source = chartSource(box);
      const drawn = drawings.get(box.id);
      if (drawn?.source === source) { showChart(box, drawn.svg); return; }
      mermaidLoad ??= loadScript(box.dataset.mermaid).then(() => window.mermaid);
      mermaidLoad.then((mermaid) => {
        mermaid.initialize({
          startOnLoad: false, securityLevel: 'strict', theme: 'base',
          flowchart: { htmlLabels: true, curve: 'basis', nodeSpacing: 36, rankSpacing: 30, wrappingWidth: 520, padding: 14, useMaxWidth: false },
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

  // Goes to a table of the Catalog's diagram.
  function findTable({ dataset: { table } }) {
    showBox(null);
    clearFilters();
    showPart('catalog', 'data');
    selectTab('catalog');
    erd.find(table);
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
    diagrams.forEach((diagram) => diagram.filter(query));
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

  // ---------- drawers ----------
  // What the page at *url* has in its `main`, or why it could not be read. The server escaped it.
  async function readPage(url, selector) {
    try {
      const response = await fetch(url, { cache: 'no-store', credentials: 'same-origin' });
      const main = new DOMParser().parseFromString(await response.text(), 'text/html').querySelector(selector);
      if (!main) throw new Error(`The page could not be read: HTTP ${response.status}`); // one of what is no longer kept says so itself
      $('.azd-page-back', main)?.remove();
      return [...document.importNode(main, true).childNodes];
    } catch (error) {
      return [sqlNode('p', error.message, 'azd-sql-error')];
    }
  }

  const drawer = { dialog: $('#azd-drawer'), body: $('#azd-drawer-body'), page: $('#azd-drawer-page'), from: null, wanted: '' };

  // Shows the trace a link leads to.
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
    const content = await readPage(url, '.azd-trace-page');
    if (drawer.wanted !== url || !drawer.dialog.open) return; // another one was asked for, or it was closed
    drawer.body.replaceChildren(...content);
    drawer.body.scrollTop = 0;
  }

  drawer.dialog.addEventListener('close', () => {
    drawer.wanted = '';
    drawer.body.replaceChildren();
    if (drawer.from?.isConnected) drawer.from.focus();
  });

  // The box of the map that is shown, beside it. `steps` are the boxes that were looked at, `at` is this one's place there.
  const box = { drawer: $('#azd-box'), body: $('#azd-box-body'), page: $('#azd-box-page'), name: null, steps: [], at: -1, from: null };
  const covers = matchMedia('(max-width: 860px)'); // the drawer is over the map then

  // Opens the drawer for the box *name* (`services/Orders`), or closes it without one. *focus* goes into the drawer, and
  // back to *from*, or to the box on the map, when it closes.
  function showBox(name, { focus = false, from = null, step = false } = {}) {
    if (name === box.name) { if (name && focus) box.body.focus(); return; }
    const inside = box.drawer.contains(document.activeElement);
    const last = box.name;
    box.name = name;
    map.mark(name);
    root.classList.toggle('has-box', !!name);
    box.drawer.hidden = !name;
    if (!name) {
      box.body.replaceChildren();
      box.steps = [];
      box.at = -1;
      if (inside) (box.from?.isConnected ? box.from : map.element(last))?.focus({ preventScroll: true });
      box.from = null;
      return;
    }
    if (!last) box.from = from;
    if (!step) {
      box.steps = [...box.steps.slice(0, box.at + 1), name];
      box.at = box.steps.length - 1;
    }
    $('[data-action="box-back"]').disabled = box.at === 0;
    $('[data-action="box-forward"]').disabled = box.at === box.steps.length - 1;
    box.drawer.setAttribute('aria-label', `${name.slice(name.indexOf('/') + 1)}: details`);
    box.body.replaceChildren(sqlNode('p', 'Loading', 'azd-muted'));
    if (focus || inside || covers.matches) box.body.focus();
    readBox();
  }

  function stepBox(by) {
    box.at += by;
    showBox(box.steps[box.at], { step: true });
  }

  // Reads the open box's page. *again* is for a refresh: what the reader opened and where they are stays.
  async function readBox(again = false) {
    const { name } = box;
    box.page.href = `${location.pathname}/catalog/box?name=${encodeURIComponent(name)}`;
    const content = await readPage(box.page.href, '.azd-box-page');
    if (box.name !== name || (again && readingBox())) return;
    const open = again ? new Set($$('[data-fold][open]', box.body).map((el) => el.dataset.fold)) : new Set();
    const at = again ? box.body.scrollTop : 0;
    box.body.replaceChildren(...content);
    $$('[data-filter]', box.body).forEach((el) => el.removeAttribute('data-filter')); // the page's filter is not for these
    $$('[data-fold]', box.body).forEach((el) => { el.open ||= open.has(el.dataset.fold); });
    box.body.scrollTop = at;
  }

  // Whether new content would take the focus or the selected text away.
  const readingBox = () => (box.body !== document.activeElement && box.body.contains(document.activeElement)) || String(getSelection()).length > 0;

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
  const userBusy = () => palette.dialog.open || drawer.dialog.open || $('.azd-log[open]')
    || $('#azd-panels').contains(document.activeElement) || String(getSelection()).length > 0;

  // Re-fetch the page and swap only the [data-live] regions, so the open tab, filters and toggles survive. A workflow that
  // is going on is followed also while the user is busy: it changes in its place.
  let refreshing = false;
  async function refresh(force = false) {
    if (!force && (refreshing || document.hidden || (userBusy() && !workflows.moving()))) return;
    refreshing = true;
    try {
      const response = await fetch(location.pathname + location.search, { cache: 'no-store', credentials: 'same-origin' });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const next = new DOMParser().parseFromString(await response.text(), 'text/html');
      if (!force && userBusy()) { workflows.news(next); return; }
      const focused = document.activeElement;
      const scrolled = [];
      $$('[data-live]').forEach((el) => {
        const fresh = next.getElementById(el.id);
        if (!fresh) return;
        const clone = document.importNode(fresh, true);
        $$('[data-keep], [data-keep] *', el).filter((node) => node.scrollTop || node.scrollLeft)
          .forEach((node) => scrolled.push([node, node.scrollLeft, node.scrollTop]));
        $$('[data-keep]', clone).forEach((node) => {
          const kept = document.getElementById(node.id);
          if (kept) node.replaceWith(kept); // moved, with what was typed and shown in it
        });
        $$('[data-fold]', el).forEach((fold) => {
          const same = $(`[data-fold="${CSS.escape(fold.dataset.fold)}"]`, clone);
          if (same) same.open = fold.open; // as the reader left it
        });
        diagrams.forEach((diagram) => diagram.keep(clone));
        const follow = workflows.keep(clone);
        el.replaceWith(clone);
        follow();
      });
      database.refreshed();
      cql.start();
      rest.start();
      showParts();
      selectTab(state.tab, { hash: false });
      // What is kept lost its focus and its scroll offset when it was moved: what is typed next would go nowhere. Given
      // back only here, as the new markup comes with the first tab open, and what is hidden takes neither.
      if (focused?.isConnected && focused !== document.activeElement) focused.focus({ preventScroll: true });
      scrolled.forEach(([node, left, top]) => { node.scrollLeft = left; node.scrollTop = top; });
      syncToggles();
      applyFilters();
      workflows.start();
      if (box.name && !readingBox()) readBox(true);
      state.updatedAt = Date.now();
    } catch {
      $('#azd-updated').textContent = 'Offline';
      $('#azd-age').textContent = '';
    } finally {
      refreshing = false;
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
    if (!response.ok) throw Object.assign(new Error(answer.message || answer.error || `HTTP ${response.status}`), { answer });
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

  // ---------- edit mode of a deployed app ----------
  // The page only asks. The change waits for the person's answer and signature in the terminal, which the page cannot give.
  let changeShown = null;
  const WAITS = 'Nothing has changed yet. Read it in the terminal where azu connect runs, and answer there.';
  const CHANGE_STATES = { waiting: WAITS, running: 'It was signed and is going on…', done: 'Done.', withdrawn: 'You said no: nothing was changed.', expired: 'Nobody signed it in time: nothing was changed.', failed: 'Failed.', lost: 'This page cannot see how it goes any more. The terminal says it, and the audit log.' };

  function showChange({ state: now, message, output: printed, truncated }) {
    const out = $('#azd-change-state');
    out.replaceChildren(sqlNode('p', CHANGE_STATES[now] || now, 'azd-muted'));
    if (message) out.append(sqlNode('p', message, 'azd-sql-error'));
    if (printed) out.append(output(printed + (truncated ? '\n... (the rest was dropped)' : '')));
  }

  async function askForChange(kind, input) {
    const dialog = $('#azd-change');
    const asked = changeShown = {};
    let prepared = false;
    try {
      const { id, title } = await callTool('changes', { kind, ...input });
      prepared = true;
      $('#azd-change-title').textContent = title;
      showChange({ state: 'waiting' });
      if (!dialog.open) dialog.showModal();
      while (changeShown === asked && dialog.open) {
        const change = await callTool(`changes/${id}`);
        showChange(change);
        if (change.state !== 'waiting' && change.state !== 'running') break;
        await new Promise((resolve) => { setTimeout(resolve, 1000); });
      }
    } catch (error) {
      // it may be made all the same: the page only lost sight of it
      if (prepared) showChange({ state: 'lost', message: error.message }); else toast(error.message);
    }
    refresh(true);
  }

  const editMode = () => !!$('#azd-change');

  // Arguments left empty are not sent: the task's own default counts.
  async function runTask(button) {
    const given = [...button.closest('td').querySelectorAll('[data-argument]')].filter((field) => field.value !== '');
    const asked = { name: button.dataset.task, arguments: given.map((field) => `${field.dataset.argument}=${field.value}`) };
    if (editMode()) { askForChange('tasks', asked); return; }
    try {
      const { id } = await callTool('tasks/run', asked);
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

  // ---------- inbound mail ----------
  // Has the app's mailbox process a mail: one written here, or a kept one again.
  async function runMail(path, body, { dataset }, buttons) {
    if (dataset.confirm && !confirm(dataset.confirm)) return;
    const out = $('#azd-mailbox-result');
    buttons.forEach((el) => { el.disabled = true; });
    out.replaceChildren(sqlNode('p', 'Your mailbox is at it…', 'azd-muted'));
    try {
      const { message, error, page } = await callTool(path, body);
      const link = Object.assign(sqlNode('a', 'Open it', 'azd-link'), { href: page });
      const line = sqlNode('p', `${message}. `);
      line.append(link);
      out.replaceChildren(line);
      if (error) out.append(sqlNode('p', error, 'azd-sql-error'));
    } catch (error) {
      out.replaceChildren(sqlNode('p', error.message, 'azd-sql-error'));
    }
    buttons.forEach((el) => { el.disabled = false; });
    out.scrollIntoView({ block: 'nearest' });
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
    mailbox: (form) => runMail('mailbox/receive', Object.fromEntries(new FormData(form)), form, $$('button', form)),
    panel: ({ dataset, elements }) => runPanel({ dataset: { ...dataset, value: elements.value.value.trim() } }),
    setting: (form) => submitDialog(form, 'settings', { action: 'save', name: form.elements.name.value, secret: form.elements.secret.value }),
    flag: ({ elements, elements: { name, description, percentage } }) => submitDialog(name.form, 'features', {
      action: 'create', name: name.value, description: description.value, default: elements.default.checked,
      percentage: percentage.value === '' ? null : Number(percentage.value),
    }),
  };

  async function switchFlag({ name, to }) {
    if (editMode()) { askForChange('flags', { name, to }); return; }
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

  // A page for another machine comes without these.
  const absent = { actions: {}, start() {}, run() {}, open() {} };
  const cql = !window.azdCQL ? absent : window.azdCQL({ $, $$, callTool, node: sqlNode, output, resultTable, remember, readHistory, renderHistory });

  const rest = !window.azdRest ? absent : window.azdRest({ $, $$, callTool, node: sqlNode, output, resultTable, remember, readHistory, toast, copyText, showTab });

  const workflows = window.azdWorkflow({ $, $$ });

  const erd = window.azdERD({ $, $$, store });
  const map = window.azdMap({ $, $$, store, showBox });
  const diagrams = [erd, map];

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
    ...rest.actions,
    ...workflows.actions,
    ...erd.actions,
    ...map.actions,
    'task-run': (el) => runTask(el),
    'task-show': (el) => followTask(el.dataset.run),
    'panel-run': runPanel,
    'mailbox-run': (el) => runMail('mailbox/again', { id: el.dataset.id }, el, [el]),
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
    'catalog-table': findTable,
    'box-open': (el) => showBox(el.dataset.box, { focus: true, from: el }),
    'box-back': () => stepBox(-1),
    'box-forward': () => stepBox(1),
    'box-close': () => showBox(null),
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
  $('#azd-setting')?.addEventListener('close', ({ target }) => $('form', target).reset());

  document.addEventListener('keydown', (event) => {
    if (event.defaultPrevented) return; // an editor's
    if (event.key === 'Escape' && box.name && !$('dialog[open]') && !isTyping(event.target)) { showBox(null); return; }
    if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') {
      event.preventDefault();
      palette.dialog.open ? palette.dialog.close() : openPalette();
    } else if (event.key === 'Enter' && event.target.dataset?.argument) {
      runTask(event.target.closest('td').querySelector('[data-action="task-run"]'));
    } else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && event.target.closest?.('#azd-cql')) {
      event.preventDefault();
      cql.run();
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
    }
  });

  document.addEventListener('change', (event) => {
    const { id, value } = event.target;
    if (!value) return;
    if (id === 'azd-cql-history') {
      cql.open(readHistory('cql')[value]);
      event.target.selectedIndex = 0;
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
  rest.start();
  database.refreshed();
  openHash('overview');
  workflows.start();
  renderStatus();
  setInterval(renderStatus, 1000);
  setInterval(() => { if (state.auto) refresh(); }, REFRESH_MS);
  setInterval(() => { if (state.auto && workflows.moving()) refresh(); }, FOLLOW_MS);
})();
