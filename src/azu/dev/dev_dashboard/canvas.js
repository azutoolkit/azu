/*
 * The canvas under the diagrams of the Azu development dashboard: the tables (`erd.js`) and the architecture map (`map.js`).
 * Vanilla JS, no dependencies.
 *
 * The server writes the boxes as HTML and the lines as JSON in an attribute. This script gives the boxes their places
 * (`azdCanvas.layout`) and lets a person move around:
 *
 *   view     pan and zoom: a transform on the canvas. It follows the size of the page until somebody changes it
 *   boxes    dragged ones keep their place in the browser's storage; the others are laid out
 *   light    the box or line that is pointed at, focused or selected stays bright with what it is joined to
 *   minimap  shown while a part of the diagram is out of view
 *
 * *kind* says what differs between the diagrams:
 *
 *   key             where the places are stored, and the name of the diagram's attribute: `data-<key>`
 *   box             selector of a box; `name(el)` is its name, and `about(el)` what else is kept with it (`words` for the filter)
 *   lines(el)       the lines, each with `from` and `to`; `paths(line)` are the SVG nodes of one, and `draw(board, line)` puts them in place
 *   uses            true when a box stands left of what its lines go to, not right of it
 *   lit(box, lines) optional: marks inside a box what the lit lines end at
 *   pick(board, box) optional: a box, or the background, was clicked or got Enter
 *   merge(board, el) optional: takes over what a refresh brought, so that the diagram stays as it is. Without it a diagram
 *                   that changed is drawn anew
 */
window.azdCanvas = (helpers, kind) => {
  'use strict';

  const { $, $$, store } = helpers;
  const { layout, spot, small } = window.azdCanvas;

  const SVG = $('svg').namespaceURI; // an icon's: the page names no address, not even this one
  const [SMALLEST, LARGEST] = [0.1, 2];
  const MARGIN = 24;
  const DOTS = 22;
  const MINI = [168, 104];
  const attribute = `[data-${kind.key}]`;
  const sources = new WeakMap(); // diagram -> the markup the server wrote for it
  const boards = new WeakMap(); // diagram -> what is known about it (see `build`)
  const fresh = new WeakMap(); // diagram -> what a refresh brought, until it can be seen
  let folded = false; // the list was closed once; after that it is the reader's
  let query = '';

  const clamp = (value, low, high) => Math.min(Math.max(value, low), high);
  const make = (tag, attributes = {}, ...children) => {
    const node = document.createElementNS(SVG, tag);
    Object.entries(attributes).forEach(([name, value]) => node.setAttribute(name, value));
    node.append(...children);
    return node;
  };

  // ---------- places ----------
  function places() {
    try { const found = JSON.parse(store.get(kind.key)); return found && typeof found === 'object' ? found : {}; } catch { return {}; }
  }

  function remember(name, { x, y }) {
    store.set(kind.key, JSON.stringify({ ...places(), [name]: [x, y] }));
  }

  function measure(box) {
    box.width = box.el.offsetWidth;
    box.height = box.el.offsetHeight;
  }

  function put(box, x, y) {
    [box.x, box.y] = [x, y];
    box.el.style.transform = `translate(${x}px, ${y}px)`;
  }

  const relations = (board) => (kind.uses ? board.lines.map(({ from, to }) => ({ from: to, to: from })) : board.lines);

  function arrange(board) {
    const kept = places();
    board.boxes.forEach(measure);
    const found = layout([...board.boxes.values()], relations(board));
    board.boxes.forEach((box, name) => {
      const own = Object.hasOwn(kept, name) && Array.isArray(kept[name]) && kept[name].every(Number.isFinite) ? kept[name] : null;
      put(box, ...(own || found.get(name)));
    });
    board.lines.forEach((line) => kind.draw(board, line));
  }

  // A place for a box that was not there before: beside what it is joined to, where nothing else moves.
  function settle(board, box) {
    measure(box);
    const placed = [...board.boxes.values()].filter((one) => one !== box && Number.isFinite(one.x));
    const line = relations(board).find(({ from, to }) => from !== to && [from, to].includes(box.name) && placed.some((one) => [from, to].includes(one.name)));
    let wish = [0, Math.max(0, ...placed.map((one) => one.y + one.height)) + 56];
    if (line) {
      const [next, right] = line.from === box.name ? [board.boxes.get(line.to), true] : [board.boxes.get(line.from), false];
      wish = [right ? next.x + next.width + 100 : next.x - box.width - 100, next.y];
    }
    put(box, ...spot(box, wish, placed));
  }

  const redraw = (board, box) => board.lines.filter((line) => [line.from, line.to].includes(box.name)).forEach((line) => kind.draw(board, line));

  // ---------- view ----------
  function show(board) {
    board.canvas.style.transform = `translate(${board.x}px, ${board.y}px) scale(${board.scale})`;
    $('.azd-canvas-scale', board.el).textContent = `${Math.round(board.scale * 100)}%`;
    let step = DOTS * board.scale;
    while (step < DOTS * 0.7) step *= 2;
    const rows = Array.from({ length: Math.ceil(board.view.clientHeight / step) + 1 }, (_, i) => `M${(board.x % step) - step} ${(board.y % step) + i * step}H${board.view.clientWidth}`);
    board.dots.setAttribute('d', rows.join(''));
    board.dots.setAttribute('stroke-dasharray', `0 ${step}`);
    minimap(board);
  }

  function bounds(board) {
    const all = [...board.boxes.values()];
    const loops = board.lines.some((line) => line.from === line.to) ? 90 : 0; // on the right of its box
    const [left, top] = [Math.min(...all.map((one) => one.x)), Math.min(...all.map((one) => one.y))];
    return { left, top, width: Math.max(...all.map((one) => one.x + one.width)) + loops - left, height: Math.max(...all.map((one) => one.y + one.height)) - top };
  }

  // Everything in view, never larger than life. The view is as tall as that takes, up to most of the window, unless its
  // height is *held*.
  function fit(board, held = false) {
    const { left, top, width, height } = bounds(board);
    const wide = Math.min(1, (board.view.clientWidth - 2 * MARGIN) / width);
    if (!held) board.view.style.height = `${clamp(height * wide + 2 * MARGIN, 240, Math.max(320, window.innerHeight * 0.7))}px`;
    board.scale = clamp(Math.min(wide, (board.view.clientHeight - 2 * MARGIN) / height), SMALLEST, 1);
    board.x = (board.view.clientWidth - width * board.scale) / 2 - left * board.scale;
    board.y = (board.view.clientHeight - height * board.scale) / 2 - top * board.scale;
    touched(board, false);
    show(board);
  }

  // Once a person has chosen a view it stays, and a finger pans it; before that a finger scrolls the page.
  function touched(board, yes = true) {
    board.fitted = !yes;
    board.view.classList.toggle('is-moved', yes);
  }

  function pan(board, x, y) {
    board.x += x;
    board.y += y;
    touched(board);
    show(board);
  }

  // Around a point of the view, which stays where it is.
  function zoom(board, by, x = board.view.clientWidth / 2, y = board.view.clientHeight / 2) {
    const scale = clamp(board.scale * by, SMALLEST, LARGEST);
    board.x = x - ((x - board.x) * scale) / board.scale;
    board.y = y - ((y - board.y) * scale) / board.scale;
    board.scale = scale;
    touched(board);
    show(board);
  }

  // A step a button takes is seen as a movement; a drag follows the hand.
  function glide(board, run) {
    board.canvas.classList.add('is-gliding');
    run();
    clearTimeout(board.gliding);
    board.gliding = setTimeout(() => board.canvas.classList.remove('is-gliding'), 300);
  }

  // A box large enough to read, in the middle.
  function approach(board, box, scale = 0.7) {
    board.scale = scale;
    board.x = board.view.clientWidth / 2 - (box.x + box.width / 2) * scale;
    board.y = board.view.clientHeight / 2 - (box.y + box.height / 2) * scale;
    touched(board);
    show(board);
  }

  // A box that got the focus from the keyboard, or was gone on to, comes into view.
  function reveal(board, box) {
    const [x, y] = [board.x + box.x * board.scale, board.y + box.y * board.scale];
    const move = (at, size, room) => (at < 0 || size > room ? MARGIN - at : at + size > room ? room - MARGIN - at - size : 0);
    const [dx, dy] = [move(x, box.width * board.scale, board.view.clientWidth), move(y, box.height * board.scale, board.view.clientHeight)];
    if (dx || dy) pan(board, dx, dy);
  }

  // ---------- minimap ----------
  const frame = (node, x, y, width, height) => Object.entries({ x, y, width, height }).forEach(([name, value]) => node.setAttribute(name, value));

  function minimap(board) {
    const { left, top, width, height } = bounds(board);
    const [x, y] = [-board.x / board.scale, -board.y / board.scale];
    const [wide, tall] = [board.view.clientWidth / board.scale, board.view.clientHeight / board.scale];
    const all = left >= x - 1 && top >= y - 1 && left + width <= x + wide + 1 && top + height <= y + tall + 1;
    board.whole = all;
    board.mini.classList.toggle('is-off', all);
    if (all) return;
    const { scale, dx, dy } = board.small = small({ left, top, width, height }, MINI);
    const place = (node, bx, by, bw, bh) => frame(node, bx * scale + dx, by * scale + dy, Math.max(bw * scale, 1.5), Math.max(bh * scale, 1.5));
    board.boxes.forEach((box) => place(box.mark, box.x, box.y, box.width, box.height));
    place(board.window, x, y, wide, tall);
  }

  // The view goes to the point of the minimap that is pressed, and follows the pointer.
  function jump(board, event) {
    const go = ({ clientX, clientY }) => {
      const at = board.mini.getBoundingClientRect();
      const { scale, dx, dy } = board.small;
      const [x, y] = [(clientX - at.left - dx) / scale, (clientY - at.top - dy) / scale];
      board.x = board.view.clientWidth / 2 - x * board.scale;
      board.y = board.view.clientHeight / 2 - y * board.scale;
      touched(board);
      show(board);
    };
    event.stopPropagation();
    event.preventDefault();
    board.mini.setPointerCapture(event.pointerId);
    board.mini.onpointermove = go;
    board.mini.onlostpointercapture = () => { board.mini.onpointermove = null; };
    go(event);
  }

  // ---------- light ----------
  function light(board, box, only = null) {
    const lines = only ? [only] : box ? board.lines.filter((line) => [line.from, line.to].includes(box.name)) : [];
    const near = new Set(lines.flatMap((line) => [line.from, line.to]));
    if (box) near.add(box.name);
    board.el.classList.toggle('is-lit', near.size > 0);
    board.lines.forEach((line) => line.group.classList.toggle('is-near', lines.includes(line)));
    board.boxes.forEach((one) => {
      one.el.classList.toggle('is-near', near.has(one.name));
      kind.lit?.(one, lines);
    });
  }

  const boxOf = (board, target) => { const el = target?.closest?.(kind.box); return el && board.boxes.get(kind.name(el)); };

  // What is under the pointer, else what has the focus, else what is selected.
  function relight(board, target) {
    const line = board.lines.find(({ group }) => group === target?.closest?.('g'));
    light(board, line ? null : boxOf(board, target) || boxOf(board, document.activeElement) || board.boxes.get(board.selected), line);
  }

  function search(board) {
    board.boxes.forEach((box) => box.el.classList.toggle('is-out', !box.words.includes(query)));
  }

  // ---------- pointer and keys ----------
  // A mouse or pen drags the box under it, or the background; one finger pans a view that was chosen, and two zoom.
  function press(board, event) {
    board.dragged = false;
    if (event.button !== 0 || event.target.closest('button')) return;
    const touch = event.pointerType === 'touch';
    const { fingers } = board;
    fingers.set(event.pointerId, [event.clientX, event.clientY]);
    if (fingers.size > 1) return; // the first one's listeners see to it
    const box = touch ? undefined : boxOf(board, event.target);
    const over = new AbortController();
    const listen = (name, run) => window.addEventListener(name, run, { signal: over.signal });

    const begin = () => {
      board.dragged = true;
      board.canvas.classList.remove('is-gliding');
      board.view.classList.add('is-dragging');
      if (!touch) board.view.setPointerCapture(event.pointerId);
    };
    listen('pointermove', (next) => {
      const from = fingers.get(next.pointerId);
      if (!from) return;
      const to = [next.clientX, next.clientY];
      const [dx, dy] = [to[0] - from[0], to[1] - from[1]];
      if (fingers.size > 1) {
        const other = [...fingers].find(([id]) => id !== next.pointerId)[1];
        const [before, now] = [from, to].map((one) => Math.hypot(one[0] - other[0], one[1] - other[1]));
        const at = board.view.getBoundingClientRect();
        board.dragged = true;
        pan(board, dx / 2, dy / 2);
        if (before > 0 && now > 0) zoom(board, now / before, (to[0] + other[0]) / 2 - at.left, (to[1] + other[1]) / 2 - at.top);
      } else if (!(touch && board.fitted)) { // there the page scrolls
        if (!board.dragged && Math.hypot(dx, dy) < 3) return; // a click that is not quite still
        if (!board.dragged) begin();
        if (box) {
          put(box, box.x + dx / board.scale, box.y + dy / board.scale);
          redraw(board, box);
          minimap(board);
        } else pan(board, dx, dy);
      }
      fingers.set(next.pointerId, to);
    });
    const done = (last) => {
      if (!fingers.delete(last.pointerId) || fingers.size) return;
      over.abort();
      board.view.classList.remove('is-dragging');
      if (box && board.dragged) moved(board, box, box.x, box.y);
    };
    listen('pointerup', done);
    listen('pointercancel', done);
  }

  function moved(board, box, x, y) {
    put(box, Math.round(x), Math.round(y));
    redraw(board, box);
    remember(box.name, box);
    touched(board);
    minimap(board);
  }

  function key(board, event) {
    if (event.ctrlKey || event.metaKey || event.altKey || event.target.closest('button')) return;
    const way = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[event.key];
    const box = boxOf(board, event.target);
    if (way && box) {
      const step = event.shiftKey ? 80 : 16;
      moved(board, box, Math.round(box.x) + way[0] * step, Math.round(box.y) + way[1] * step);
      reveal(board, box);
    } else if (way) pan(board, way[0] * -60, way[1] * -60);
    else if (event.key === '+' || event.key === '=') glide(board, () => zoom(board, 1.25));
    else if (event.key === '-') glide(board, () => zoom(board, 0.8));
    else if (event.key === '0') glide(board, () => fit(board, !!board.selected));
    else if (event.key === 'Escape' && board.selected) kind.pick(board, null);
    else if (event.key === 'Escape') document.activeElement.blur();
    else if ((event.key === 'Enter' || event.key === ' ') && box && kind.pick) kind.pick(board, box, true);
    else return;
    event.preventDefault();
  }

  // ---------- drawing ----------
  function addBox(board, el) {
    const name = kind.name(el);
    const box = { name, el, mark: make('rect', { rx: 1 }), ...kind.about(el) };
    box.mark.setAttribute('class', el.dataset.kind || '');
    board.boxes.set(name, box);
    board.window.before(box.mark);
    return box;
  }

  function addLines(board, lines) {
    board.lines = lines.map((line) => {
      const group = make('g', {}, ...kind.paths(line, make));
      return Object.assign(line, { group });
    });
    board.svg.replaceChildren(...board.lines.map(({ group }) => group));
  }

  function build(el) {
    const view = $('.azd-canvas-view', el);
    const canvas = $('.azd-canvas', el);
    const dots = make('path');
    const board = {
      el, view, canvas, dots, lines: [], boxes: new Map(), fingers: new Map(), selected: null, x: 0, y: 0, scale: 1, fitted: true,
      svg: make('svg', { class: 'azd-canvas-lines', 'aria-hidden': 'true' }),
      window: make('rect', { class: 'azd-canvas-window' }),
    };
    board.mini = make('svg', { class: 'azd-canvas-mini is-off', width: MINI[0], height: MINI[1], 'aria-hidden': 'true' }, board.window);
    view.prepend(make('svg', { class: 'azd-canvas-dots', 'aria-hidden': 'true' }, dots));
    view.append(board.mini);
    canvas.prepend(board.svg);
    $$(kind.box, canvas).forEach((box) => addBox(board, box));
    addLines(board, kind.lines(el));

    view.addEventListener('pointerdown', (event) => press(board, event));
    board.mini.addEventListener('pointerdown', (event) => jump(board, event));
    view.addEventListener('mousedown', (event) => { // the focus, without the page jumping to what is half out of view
      if (event.target.closest('button')) return;
      event.preventDefault();
      (event.target.closest(kind.box) || view).focus({ preventScroll: true });
    });
    view.addEventListener('click', (event) => {
      if (!board.dragged && !event.target.closest('button, .azd-canvas-mini')) kind.pick?.(board, boxOf(board, event.target));
    });
    view.addEventListener('pointerover', (event) => { if (!view.classList.contains('is-dragging')) relight(board, event.target); });
    view.addEventListener('pointerleave', () => { if (!view.classList.contains('is-dragging')) relight(board, null); });
    view.addEventListener('focusin', ({ target }) => {
      const box = boxOf(board, target);
      relight(board, target);
      if (box && target.matches(':focus-visible')) reveal(board, box);
    });
    view.addEventListener('focusout', () => setTimeout(() => relight(board, null)));
    view.addEventListener('keydown', (event) => key(board, event));
    el.addEventListener('keydown', (event) => { // beside the view, in the panel of what is selected
      if (event.key !== 'Escape' || !board.selected || view.contains(event.target)) return;
      event.preventDefault();
      kind.pick(board, null);
    });
    view.addEventListener('wheel', (event) => {
      if (!event.ctrlKey && !event.metaKey) return; // the page scrolls
      event.preventDefault();
      const at = view.getBoundingClientRect();
      zoom(board, Math.exp(-clamp(event.deltaY, -60, 60) / 200), event.clientX - at.left, event.clientY - at.top);
    }, { passive: false });
    new ResizeObserver(() => {
      if (!view.offsetParent || view.clientWidth === board.wide) return;
      board.wide = view.clientWidth;
      if (board.fitted && !board.selected) glide(board, () => fit(board)); else show(board); // a selection leaves the zoom alone
    }).observe(view);
    return board;
  }

  const current = () => $(attribute);
  const active = () => boards.get(current());

  // Draws the diagram once it can be seen: a hidden one has no sizes to lay it out by.
  function start() {
    const el = current();
    if (!el) return;
    if (!sources.has(el)) sources.set(el, el.outerHTML);
    if (!el.parentElement.offsetParent) return;
    const known = boards.get(el);
    if (known) {
      if (fresh.has(el)) kind.merge(known, fresh.get(el));
      fresh.delete(el);
      search(known);
      return;
    }
    el.hidden = false;
    const board = build(el);
    boards.set(el, board);
    arrange(board);
    board.wide = board.view.clientWidth;
    fit(board);
    search(board);
    const list = $(`#azd-${kind.key}-list`);
    if (!folded) list.open = false;
    folded = true;
  }

  return {
    start, active, addBox, addLines, approach, boxOf, fit, glide, measure, redraw, relight, reveal, settle, show, whole: (board) => board.whole,

    // Keeps the diagram of the page in *next*: when it is the same, or when it can take over what changed.
    keep(next) {
      const [now, other] = [current(), $(attribute, next)];
      if (!now || !other) return;
      const source = other.outerHTML;
      if (sources.get(now) !== source) {
        if (!kind.merge || !boards.has(now)) return;
        sources.set(now, source);
        fresh.set(now, other);
      }
      other.replaceWith(now);
    },

    filter(text) {
      query = text;
      const board = active();
      if (board) search(board);
    },

    actions: {
      [`${kind.key}-zoom`]: ({ dataset }) => glide(active(), () => zoom(active(), Number(dataset.by))),
      [`${kind.key}-fit`]: () => glide(active(), () => fit(active(), !!active().selected)),
      [`${kind.key}-reset`]: () => { store.set(kind.key, '{}'); arrange(active()); fit(active(), !!active().selected); },
    },
  };
};

// A curve from box *from* at height *y1* to box *to* at *y2*. It leaves the sides that face each other; one above the other,
// or the same box: both on the right, in a loop. `ends` are `[x, y, way]`, where way is 1 for a right side and -1 for a left one.
window.azdCanvas.curve = (from, to, y1, y2) => {
  'use strict';

  let [a, b] = [1, 1];
  if (to.x + to.width + 40 <= from.x) [a, b] = [-1, 1];
  else if (from.x + from.width + 40 <= to.x) [a, b] = [1, -1];
  const [x1, x2] = [from.x + (a > 0 ? from.width : 0), to.x + (b > 0 ? to.width : 0)];
  const bend = a === b ? 60 + Math.min(Math.abs(y1 - y2) / 6, 60) : Math.min(Math.max(Math.abs(x2 - x1) / 2, 40), 160);
  const [s1, s2] = [x1 + 24 * a, x2 + 24 * b];
  return {
    path: `M${x1} ${y1}H${s1}C${s1 + bend * a} ${y1} ${s2 + bend * b} ${y2} ${s2} ${y2}H${x2}`,
    ends: [[x1, y1, a], [x2, y2, b]],
    middle: [(s1 + s2) / 2 + (3 * bend * (a + b)) / 8, (y1 + y2) / 2],
  };
};

// How a diagram goes into a minimap of *size*: a point x is at `x * scale + dx`.
window.azdCanvas.small = (box, size) => {
  'use strict';

  const { left, top, width, height } = box;
  const [wide, tall] = size;
  const pad = 8;
  const scale = Math.min((wide - 2 * pad) / width, (tall - 2 * pad) / height);
  return { scale, dx: (wide - width * scale) / 2 - left * scale, dy: (tall - height * scale) / 2 - top * scale };
};

// The free place nearest to *wish* for a box, among the *others*, which stay.
window.azdCanvas.spot = (box, wish, others) => {
  'use strict';

  const { width, height } = box;
  const GAP = 28;
  const free = ([x, y]) => others.every((one) => x + width + GAP <= one.x || one.x + one.width + GAP <= x || y + height + GAP <= one.y || one.y + one.height + GAP <= y);
  const beside = others.flatMap((one) => [
    [wish[0], one.y + one.height + GAP], [wish[0], one.y - height - GAP], [one.x + one.width + GAP, wish[1]], [one.x - width - GAP, wish[1]],
  ]);
  const far = ([x, y]) => Math.hypot(x - wish[0], y - wish[1]);
  return [wish, ...beside].filter(free).sort((a, b) => far(a) - far(b))[0]; // under the lowest one is always free
};

/*
 * A place for each box, `[x, y]` by name, from the sizes (`{ name, width, height }`) and the relations (`{ from, to }`).
 * Nothing is random: the same boxes always get the same places.
 *
 * What is joined makes a group. In a group a box stands right of those it refers to, so that the lines go one way
 * (a relation that would close a circle is left out of this), the boxes of a column are ordered so that fewer lines
 * cross, and a column that gets too tall becomes several. The groups, and then the boxes on their own, fill rows.
 */
window.azdCanvas.layout = (boxes, relations) => {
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

  // How many boxes a box is away from one that refers to none. One that is being looked at closes a circle.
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
    // A box that refers to none stands next to the first that refers to it, not at the far left
    group.filter((name) => !parents.get(name).size).forEach((name) => {
      const children = [...joined.get(name)].map((child) => ranks.get(child));
      if (children.length) ranks.set(name, Math.max(0, Math.min(...children) - 1));
    });
    let columns = [];
    group.forEach((name) => { (columns[ranks.get(name)] ??= []).push(name); });
    columns = columns.filter(Boolean).map((column) => column.sort());

    // Each box goes to the middle of what it is joined to, a few times from both sides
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
