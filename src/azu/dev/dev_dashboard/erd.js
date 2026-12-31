/*
 * The entity-relationship diagram of the Azu development dashboard (Catalog tab, "Data").
 * Vanilla JS, no dependencies; `dashboard.js` calls it with its own helpers.
 *
 * The server writes a box for each table and the relations as JSON in `data-erd`. This script gives the boxes their places
 * (`azdERD.layout`), draws the lines between the columns, and lets a person move around:
 *
 *   view     pan and zoom: a transform on the canvas. It follows the size of the page until somebody changes it
 *   tables   dragged ones keep their place in the browser's storage; the others are laid out
 *   light    the table or line that is pointed at or focused stays bright with what it is joined to
 *
 * A refresh that brings the same tables keeps the diagram as it is.
 */
window.azdERD = (helpers) => {
  'use strict';

  const { $, $$, store } = helpers;
  const { layout } = window.azdERD;

  const SVG = $('svg').namespaceURI; // an icon's: the page names no address, not even this one
  const [SMALLEST, LARGEST] = [0.1, 2];
  const MARGIN = 24;
  const sources = new WeakMap(); // diagram -> the markup the server wrote for it
  const views = new WeakMap(); // diagram -> what is known about it (see `build`)
  let folded = false; // the list was closed once; after that it is the reader's
  let query = '';

  const clamp = (value, low, high) => Math.min(Math.max(value, low), high);
  const make = (tag, attributes) => {
    const node = document.createElementNS(SVG, tag);
    Object.entries(attributes).forEach(([name, value]) => node.setAttribute(name, value));
    return node;
  };

  // ---------- places ----------
  function places() {
    try { const found = JSON.parse(store.get('erd')); return found && typeof found === 'object' ? found : {}; } catch { return {}; }
  }

  function remember(name, { x, y }) {
    store.set('erd', JSON.stringify({ ...places(), [name]: [x, y] }));
  }

  function measure(table) {
    table.width = table.el.offsetWidth;
    table.height = table.el.offsetHeight;
  }

  function put(table, x, y) {
    [table.x, table.y] = [x, y];
    table.el.style.transform = `translate(${x}px, ${y}px)`;
  }

  function arrange(erd) {
    const kept = places();
    erd.tables.forEach(measure);
    const found = layout([...erd.tables.values()], erd.lines);
    erd.tables.forEach((table, name) => {
      const own = Object.hasOwn(kept, name) && Array.isArray(kept[name]) && kept[name].every(Number.isFinite) ? kept[name] : null;
      put(table, ...(own || found.get(name)));
    });
    erd.lines.forEach((line) => draw(erd, line));
  }

  // ---------- lines ----------
  // The middle of a column's row, or of the name when the table does not show that column.
  function height(table, column) {
    const row = table.rows.get(column);
    const at = row?.offsetParent ? row : table.head;
    return table.y + at.offsetTop + at.offsetHeight / 2;
  }

  // The end of a line at a table: a fork for many, a bar for one, and further out a circle where there may be none.
  function end(x, y, way, many, none) {
    const at = (far) => x + far * way;
    const foot = many ? `M${x} ${y - 6}L${at(12)} ${y}L${x} ${y + 6}` : `M${at(8)} ${y - 6}V${y + 6}`;
    return foot + (none ? `M${at(13)} ${y}a4 4 0 1 0 ${8 * way} 0a4 4 0 1 0 ${-8 * way} 0` : `M${at(13)} ${y - 6}V${y + 6}`);
  }

  function draw(erd, line) {
    const [from, to] = [line.from, line.to].map((name) => erd.tables.get(name));
    const [y1, y2] = [height(from, line.columns[0]), height(to, line.references[0])];
    // The sides that face each other. One above the other, or the same table: both on the right, in a loop.
    let [a, b] = [1, 1];
    if (to.x + to.width + 40 <= from.x) [a, b] = [-1, 1];
    else if (from.x + from.width + 40 <= to.x) [a, b] = [1, -1];
    const [x1, x2] = [from.x + (a > 0 ? from.width : 0), to.x + (b > 0 ? to.width : 0)];
    const bend = a === b ? 60 + Math.min(Math.abs(y1 - y2) / 6, 60) : clamp(Math.abs(x2 - x1) / 2, 40, 160);
    const [s1, s2] = [x1 + 24 * a, x2 + 24 * b];
    const path = `M${x1} ${y1}H${s1}C${s1 + bend * a} ${y1} ${s2 + bend * b} ${y2} ${s2} ${y2}H${x2}`;
    line.paths.forEach((el) => el.setAttribute('d', path));
    line.ends.setAttribute('d', end(x1, y1, a, line.many, true) + end(x2, y2, b, false, line.optional));
  }

  const redraw = (erd, table) => erd.lines.filter((line) => [line.from, line.to].includes(table.name)).forEach((line) => draw(erd, line));

  // ---------- view ----------
  function show(erd) {
    erd.canvas.style.transform = `translate(${erd.x}px, ${erd.y}px) scale(${erd.scale})`;
    $('.azd-erd-scale', erd.el).textContent = `${Math.round(erd.scale * 100)}%`;
  }

  function bounds(erd) {
    const all = [...erd.tables.values()];
    const loops = erd.lines.some((line) => line.from === line.to) ? 90 : 0; // on the right of its table
    const [left, top] = [Math.min(...all.map((t) => t.x)), Math.min(...all.map((t) => t.y))];
    return { left, top, width: Math.max(...all.map((t) => t.x + t.width)) + loops - left, height: Math.max(...all.map((t) => t.y + t.height)) - top };
  }

  // Everything in view, never larger than life. The view is as tall as that takes, up to most of the window.
  function fit(erd) {
    const { left, top, width, height: tall } = bounds(erd);
    const room = erd.view.clientWidth - 2 * MARGIN;
    const most = Math.max(320, window.innerHeight * 0.7);
    const wide = Math.min(1, room / width);
    erd.view.style.height = `${clamp(tall * wide + 2 * MARGIN, 240, most)}px`;
    const high = erd.view.clientHeight - 2 * MARGIN;
    erd.scale = clamp(Math.min(wide, high / tall), SMALLEST, 1);
    erd.x = (erd.view.clientWidth - width * erd.scale) / 2 - left * erd.scale;
    erd.y = (erd.view.clientHeight - tall * erd.scale) / 2 - top * erd.scale;
    touched(erd, false);
    show(erd);
  }

  // Once a person has chosen a view it stays, and a finger pans it; before that a finger scrolls the page.
  function touched(erd, yes = true) {
    erd.fitted = !yes;
    erd.view.classList.toggle('is-moved', yes);
  }

  function pan(erd, x, y) {
    erd.x += x;
    erd.y += y;
    touched(erd);
    show(erd);
  }

  // Around a point of the view, which stays where it is.
  function zoom(erd, by, x = erd.view.clientWidth / 2, y = erd.view.clientHeight / 2) {
    const scale = clamp(erd.scale * by, SMALLEST, LARGEST);
    erd.x = x - ((x - erd.x) * scale) / erd.scale;
    erd.y = y - ((y - erd.y) * scale) / erd.scale;
    erd.scale = scale;
    touched(erd);
    show(erd);
  }

  // A table that got the focus from the keyboard comes into view.
  function reveal(erd, table) {
    const [x, y] = [erd.x + table.x * erd.scale, erd.y + table.y * erd.scale];
    const move = (at, size, room) => (at < 0 || size > room ? MARGIN - at : at + size > room ? room - MARGIN - at - size : 0);
    const [dx, dy] = [move(x, table.width * erd.scale, erd.view.clientWidth), move(y, table.height * erd.scale, erd.view.clientHeight)];
    if (dx || dy) pan(erd, dx, dy);
  }

  // ---------- light ----------
  function light(erd, table, only = null) {
    const lines = only ? [only] : table ? erd.lines.filter((line) => [line.from, line.to].includes(table.name)) : [];
    const near = new Set(lines.flatMap((line) => [line.from, line.to]));
    if (table) near.add(table.name);
    erd.el.classList.toggle('is-lit', near.size > 0);
    erd.lines.forEach((line) => line.group.classList.toggle('is-near', lines.includes(line)));
    erd.tables.forEach((one) => {
      one.el.classList.toggle('is-near', near.has(one.name));
      const ends = new Set(lines.flatMap((line) => [...(line.from === one.name ? line.columns : []), ...(line.to === one.name ? line.references : [])]));
      one.rows.forEach((row, name) => row.classList.toggle('is-end', ends.has(name)));
    });
  }

  const tableOf = (erd, target) => erd.tables.get(target.closest?.('.azd-erd-table')?.dataset.table);

  // What is under the pointer, else what has the focus.
  function relight(erd, target) {
    const line = erd.lines.find(({ group }) => group === target?.closest?.('g'));
    const table = target && tableOf(erd, target);
    light(erd, line || table ? table : tableOf(erd, document.activeElement), line);
  }

  function search(erd) {
    erd.tables.forEach((table) => table.el.classList.toggle('is-out', !table.words.includes(query)));
  }

  // ---------- pointer and keys ----------
  function press(erd, event) {
    if (event.button !== 0 || event.target.closest('button')) return;
    const touch = event.pointerType === 'touch';
    if (touch && erd.fitted) return; // the page scrolls
    const table = touch ? undefined : tableOf(erd, event.target);
    let [x, y] = [event.clientX, event.clientY];
    const move = (next) => {
      if (next.pointerId !== event.pointerId) return;
      const [dx, dy] = [next.clientX - x, next.clientY - y];
      [x, y] = [next.clientX, next.clientY];
      if (!table) { pan(erd, dx, dy); return; }
      put(table, table.x + dx / erd.scale, table.y + dy / erd.scale);
      table.moved = true;
      redraw(erd, table);
    };
    const done = (last) => {
      if (last.pointerId !== event.pointerId) return;
      erd.view.removeEventListener('pointermove', move);
      ['pointerup', 'pointercancel', 'lostpointercapture'].forEach((name) => erd.view.removeEventListener(name, done));
      erd.view.classList.remove('is-dragging');
      if (!table?.moved) return;
      table.moved = false;
      put(table, Math.round(table.x), Math.round(table.y));
      redraw(erd, table);
      remember(table.name, table);
      touched(erd);
    };
    erd.view.setPointerCapture(event.pointerId);
    erd.view.classList.add('is-dragging');
    erd.view.addEventListener('pointermove', move);
    ['pointerup', 'pointercancel', 'lostpointercapture'].forEach((name) => erd.view.addEventListener(name, done));
  }

  function key(erd, event) {
    if (event.ctrlKey || event.metaKey || event.altKey || event.target.closest('button')) return;
    const way = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[event.key];
    const table = tableOf(erd, event.target);
    if (way && table) {
      const step = event.shiftKey ? 80 : 16;
      put(table, Math.round(table.x) + way[0] * step, Math.round(table.y) + way[1] * step);
      remember(table.name, table);
      redraw(erd, table);
      reveal(erd, table);
      touched(erd);
    } else if (way) pan(erd, way[0] * -60, way[1] * -60);
    else if (event.key === '+' || event.key === '=') zoom(erd, 1.25);
    else if (event.key === '-') zoom(erd, 0.8);
    else if (event.key === '0') fit(erd);
    else if (event.key === 'Escape') document.activeElement.blur();
    else return;
    event.preventDefault();
  }

  // ---------- drawing ----------
  function build(el) {
    const view = $('.azd-erd-view', el);
    const canvas = $('.azd-erd-canvas', el);
    const svg = make('svg', { class: 'azd-erd-lines', 'aria-hidden': 'true' });
    const lines = JSON.parse(el.dataset.erd).map((line) => {
      const group = make('g', {});
      const paths = ['azd-erd-hit', 'azd-erd-line'].map((name) => make('path', { class: name }));
      const ends = make('path', { class: 'azd-erd-ends' });
      const says = make('title', {});
      says.textContent = line.says;
      group.append(says, ...paths, ends);
      svg.append(group);
      return { ...line, group, paths, ends };
    });
    canvas.prepend(svg);
    const tables = new Map($$('.azd-erd-table', canvas).map((box) => {
      const { table: name } = box.dataset;
      const rows = new Map($$('[data-column]', box).map((row) => [row.dataset.column, row]));
      return [name, { name, el: box, head: $('.azd-erd-name', box), rows, words: [name, ...rows.keys()].join(' ').toLowerCase() }];
    }));
    const erd = { el, view, canvas, lines, tables, x: 0, y: 0, scale: 1, fitted: true };

    view.addEventListener('pointerdown', (event) => press(erd, event));
    view.addEventListener('mousedown', (event) => { // the focus, without the page jumping to what is half out of view
      if (event.target.closest('button')) return;
      event.preventDefault();
      (event.target.closest('.azd-erd-table') || view).focus({ preventScroll: true });
    });
    view.addEventListener('pointerover', (event) => { if (!view.classList.contains('is-dragging')) relight(erd, event.target); });
    view.addEventListener('pointerleave', () => { if (!view.classList.contains('is-dragging')) relight(erd, null); });
    view.addEventListener('focusin', ({ target }) => {
      const table = tableOf(erd, target);
      relight(erd, target);
      if (table && target.matches(':focus-visible')) reveal(erd, table);
    });
    view.addEventListener('focusout', () => setTimeout(() => relight(erd, null)));
    view.addEventListener('keydown', (event) => key(erd, event));
    view.addEventListener('wheel', (event) => {
      if (!event.ctrlKey && !event.metaKey) return; // the page scrolls
      event.preventDefault();
      const box = view.getBoundingClientRect();
      zoom(erd, Math.exp(-clamp(event.deltaY, -60, 60) / 200), event.clientX - box.left, event.clientY - box.top);
    }, { passive: false });
    new ResizeObserver(() => { if (erd.fitted && view.offsetParent && view.clientWidth !== erd.wide) { erd.wide = view.clientWidth; fit(erd); } }).observe(view);
    return erd;
  }

  const current = () => $('[data-erd]');

  // Draws the diagram once it can be seen: a hidden one has no sizes to lay it out by.
  function start() {
    const el = current();
    if (!el) return;
    if (!sources.has(el)) sources.set(el, el.outerHTML);
    if (views.has(el) || !el.parentElement.offsetParent) return;
    el.hidden = false;
    const erd = build(el);
    views.set(el, erd);
    arrange(erd);
    erd.wide = erd.view.clientWidth;
    fit(erd);
    search(erd);
    const list = $('#azd-erd-list');
    if (!folded) list.open = false;
    folded = true;
  }

  const active = () => views.get(current());

  return {
    start,

    // Keeps the diagram of the page in *next* when the tables are the same.
    keep(next) {
      const [now, fresh] = [current(), $('[data-erd]', next)];
      if (now && fresh && sources.get(now) === fresh.outerHTML) fresh.replaceWith(now);
    },

    filter(text) {
      query = text;
      const erd = active();
      if (erd) search(erd);
    },

    actions: {
      'erd-zoom': ({ dataset }) => zoom(active(), Number(dataset.by)),
      'erd-fit': () => fit(active()),
      'erd-reset': () => { store.set('erd', '{}'); arrange(active()); fit(active()); },
      'erd-more': (button) => {
        const erd = active();
        const table = tableOf(erd, button);
        const open = button.getAttribute('aria-expanded') !== 'true';
        button.setAttribute('aria-expanded', String(open));
        table.said ??= button.textContent;
        button.textContent = open ? 'Fewer columns' : table.said;
        table.el.classList.toggle('is-open', open);
        table.el.style.zIndex = open ? 1 : '';
        measure(table);
        redraw(erd, table);
      },
    },
  };
};

/*
 * A place for each box, `[x, y]` by name, from the sizes (`{ name, width, height }`) and the relations (`{ from, to }`).
 * Nothing is random: the same tables always get the same places.
 *
 * What is joined makes a group. In a group a table stands right of those it refers to, so that the lines go one way
 * (a relation that would close a circle is left out of this), the tables of a column are ordered so that fewer lines
 * cross, and a column that gets too tall becomes several. The groups, and then the tables on their own, fill rows.
 */
window.azdERD.layout = (boxes, relations) => {
  'use strict';

  const [ACROSS, DOWN, APART] = [100, 28, 56];
  const byName = new Map(boxes.map((box) => [box.name, box]));
  const names = [...byName.keys()].sort();
  const parents = new Map(names.map((name) => [name, new Set()]));
  const joined = new Map(names.map((name) => [name, new Set()]));
  relations.forEach(({ from, to }) => {
    if (from === to || !byName.has(from) || !byName.has(to)) return;
    parents.get(from).add(to);
    joined.get(from).add(to);
    joined.get(to).add(from);
  });

  const area = boxes.reduce((sum, { width, height }) => sum + (width + ACROSS) * (height + DOWN), 0);
  const tallest = Math.max(700, Math.sqrt(area / 3));
  const mean = (list) => list.reduce((sum, one) => sum + one, 0) / list.length;

  // How many tables a table is away from one that refers to none. One that is being looked at closes a circle.
  const ranks = new Map();
  const open = new Set();
  function rank(name) {
    if (ranks.has(name)) return ranks.get(name);
    open.add(name);
    const found = [...parents.get(name)].sort().filter((parent) => !open.has(parent)).map((parent) => rank(parent) + 1);
    open.delete(name);
    ranks.set(name, Math.max(0, ...found));
    return ranks.get(name);
  }
  names.forEach(rank);

  function groupOf(first, seen) {
    const group = [first];
    seen.add(first);
    for (let i = 0; i < group.length; i += 1) {
      [...joined.get(group[i])].sort().forEach((next) => { if (!seen.has(next)) { seen.add(next); group.push(next); } });
    }
    return group;
  }

  // The boxes of one group from (0, 0) on, with the size it takes.
  function place(group) {
    // A table that refers to none stands next to the first that refers to it, not at the far left
    group.filter((name) => !parents.get(name).size).forEach((name) => {
      const children = [...joined.get(name)].map((child) => ranks.get(child));
      if (children.length) ranks.set(name, Math.max(0, Math.min(...children) - 1));
    });
    let columns = [];
    group.forEach((name) => { (columns[ranks.get(name)] ??= []).push(name); });
    columns = columns.filter(Boolean).map((column) => column.sort());

    // Each table goes to the middle of what it is joined to, a few times from both sides
    const at = new Map();
    const number = () => columns.forEach((column) => column.forEach((name, i) => at.set(name, (i + 0.5) / column.length)));
    number();
    for (let round = 0; round < 8; round += 1) {
      (round % 2 ? [...columns].reverse() : columns).forEach((column) => {
        const wish = new Map(column.map((name) => [name, mean([...joined.get(name)].map((other) => at.get(other)))]));
        column.sort((a, b) => wish.get(a) - wish.get(b) || (a < b ? -1 : 1));
        column.forEach((name, i) => at.set(name, (i + 0.5) / column.length));
      });
    }

    const size = (column) => column.reduce((sum, name) => sum + byName.get(name).height + DOWN, -DOWN);
    columns = columns.flatMap((column) => {
      const parts = Math.ceil(size(column) / tallest);
      if (parts < 2) return [column];
      const [split, share] = [[[]], size(column) / parts];
      column.forEach((name) => {
        if (split.at(-1).length && split.length < parts && size(split.at(-1)) >= share) split.push([]);
        split.at(-1).push(name);
      });
      return split;
    });

    const spots = new Map();
    let x = 0;
    columns.forEach((column) => {
      let y = -size(column) / 2;
      column.forEach((name) => { spots.set(name, [x, y]); y += byName.get(name).height + DOWN; });
      x += Math.max(...column.map((name) => byName.get(name).width)) + ACROSS;
    });

    // Then up or down towards what it is joined to, as far as its column has room
    const middle = (name) => spots.get(name)[1] + byName.get(name).height / 2;
    for (let round = 0; round < 6; round += 1) {
      (round % 2 ? [...columns].reverse() : columns).forEach((column) => {
        const wish = column.map((name) => mean([...joined.get(name)].map(middle)) - byName.get(name).height / 2);
        let low = -Infinity;
        const tops = column.map((name, i) => { const y = Math.max(wish[i], low); low = y + byName.get(name).height + DOWN; return y; });
        const shift = mean(wish.map((y, i) => y - tops[i])); // what was pushed down is shared by all of them
        column.forEach((name, i) => { spots.get(name)[1] = tops[i] + shift; });
      });
    }
    const top = Math.min(...group.map((name) => spots.get(name)[1]));
    spots.forEach((spot) => { spot[1] -= top; });
    return { spots, width: x - ACROSS, height: Math.max(...group.map((name) => spots.get(name)[1] + byName.get(name).height)) };
  }

  const seen = new Set();
  const groups = names.filter((name) => joined.get(name).size && !seen.has(name)).map((name) => (seen.has(name) ? null : place(groupOf(name, seen)))).filter(Boolean);
  const alone = names.filter((name) => !joined.get(name).size);
  const wide = Math.max(900, Math.sqrt(area * 4), ...groups.map((group) => group.width));

  const result = new Map();
  let [x, y, row] = [0, 0, 0];
  groups.sort((a, b) => b.width * b.height - a.width * a.height).forEach((group) => {
    if (x && x + group.width > wide) [x, y, row] = [0, y + row + APART, 0];
    group.spots.forEach(([left, up], name) => result.set(name, [x + left, y + up]));
    x += group.width + ACROSS;
    row = Math.max(row, group.height);
  });

  // Those on their own: each in the column that is the shortest so far
  if (alone.length) {
    const below = groups.length ? y + row + APART : 0;
    const width = Math.max(...alone.map((name) => byName.get(name).width)) + APART;
    const ends = Array.from({ length: Math.min(alone.length, Math.max(1, Math.floor((wide + APART) / width))) }, () => below);
    alone.forEach((name) => {
      const column = ends.indexOf(Math.min(...ends));
      result.set(name, [column * width, ends[column]]);
      ends[column] += byName.get(name).height + DOWN;
    });
  }
  return result;
};
