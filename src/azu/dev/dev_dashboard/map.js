/*
 * The architecture map of the Azu development dashboard (Catalog tab, "Map"), on the canvas of `canvas.js`.
 *
 * The server writes a box for each service, table, job and so on, and in `data-map` the lines and the endpoints of each
 * service. Here are the lines, the panel of the box that is selected, and what a refresh adds to a map that is drawn.
 */
window.azdMap = (helpers) => {
  'use strict';

  const { $, $$ } = helpers;
  const { curve } = window.azdCanvas;

  const MOVING = 80; // with more dotted lines only those that are lit move
  const BETWEEN = 12; // apart, for lines between the same boxes
  let services = {}; // the endpoints of each service, as the server wrote them last

  const kindOf = (name) => name.slice(0, name.indexOf('/'));
  const titleOf = (name) => name.slice(name.indexOf('/') + 1);
  const same = (line) => JSON.stringify([line.from, line.to, line.note, line.seen]);

  const node = (tag, { text, ...attributes } = {}, ...children) => {
    const el = document.createElement(tag);
    Object.entries(attributes).forEach(([name, value]) => el.setAttribute(name, value));
    el.append(...(text === undefined ? [] : [text]), ...children);
    return el;
  };

  // The lines the server wrote into *el*. The map it is for, *drawn*, is told when there are too many to move.
  function read(el, drawn = el) {
    const { lines, services: endpoints } = JSON.parse(el.dataset.map);
    services = endpoints;
    drawn.classList.toggle('is-calm', lines.filter(({ seen }) => seen).length > MOVING);
    const between = new Map();
    lines.forEach((line) => {
      const pair = [line.from, line.to].sort().join('\n');
      (between.get(pair) || between.set(pair, []).get(pair)).push(line);
    });
    between.forEach((all) => all.forEach((line, i) => { line.shift = (i - (all.length - 1) / 2) * BETWEEN; }));
    return lines;
  }

  // ---------- the panel ----------
  // What a box uses, or what uses it: each goes on to that box.
  function links(title, lines, end) {
    if (!lines.length) return [];
    return [node('h5', { text: `${title} (${lines.length})` }), node('ul', {}, ...lines.map((line) => {
      const known = line.seen ? 'seen' : line.note ? `declared: ${line.note}` : 'declared';
      return node('li', {}, node('button', { type: 'button', class: 'azd-map-link', 'data-action': 'map-go', 'data-box': line[end] },
        node('span', { class: 'azd-lane-kind', text: kindOf(line[end]).replace(/s$/, '') }), node('code', { text: titleOf(line[end]) }), node('small', { text: known })));
    }))];
  }

  function endpoints(all = []) {
    if (!all.length) return [];
    return [node('h5', { text: `Endpoints (${all.length})` }), node('ul', {}, ...all.map(({ id, called }) => node('li', {},
      node('button', { type: 'button', class: 'azd-map-link', 'data-action': 'catalog-find', 'data-place': 'services', 'data-entry': id },
        node('code', { text: id }), node('small', { text: { true: 'called', false: 'not called yet' }[called] || '' })))))];
  }

  const button = (text, action, data) => node('button', { type: 'button', class: 'azd-btn', 'data-action': action, ...data, text });

  // Where else in the dashboard the box is shown.
  function places(box, title) {
    const { place, rows } = box.el.dataset;
    const found = [];
    if (place) found.push(button(place === 'data' ? 'Show its columns' : 'Show its card', 'catalog-find', { 'data-place': place, 'data-entry': place === 'data' ? title : box.name }));
    if (rows) found.push(button('Browse the rows', 'browse-table', { 'data-table': title }));
    return found.length ? [node('div', { class: 'azd-map-buttons' }, ...found)] : [];
  }

  function describe(board, box) {
    const [kind, title] = [kindOf(box.name), titleOf(box.name)];
    const [uses, used] = ['from', 'to'].map((end) => board.lines.filter((line) => line[end] === box.name));
    const note = $('.azd-map-box-note', box.el)?.textContent;
    const heading = node('h4', { class: 'azd-mono', tabindex: '-1', text: title });
    $('.azd-map-panel-body', board.el).replaceChildren(
      node('p', { class: 'azd-lane-kind', text: kind.replace(/s$/, '') }), heading,
      ...(note ? [node('p', { class: 'azd-muted', text: note })] : []),
      ...places(box, title),
      ...links('Uses', uses, 'to'), ...links('Used by', used, 'from'),
      ...(uses.length + used.length ? [] : [node('p', { class: 'azd-muted', text: 'No lines yet: they appear once it is used.' })]),
      ...endpoints(kind === 'services' ? services[title] : []));
    return heading;
  }

  // Selects a box, or none. *into* moves the focus into the panel, for the keyboard.
  function pick(board, box, into = false) {
    const before = board.boxes.get(board.selected);
    before?.el.setAttribute('aria-expanded', 'false');
    before?.el.classList.remove('is-selected');
    board.selected = box ? box.name : null;
    board.el.classList.toggle('is-open', !!box);
    const panel = $('.azd-map-panel', board.el);
    const inside = panel.contains(document.activeElement);
    if (!box) {
      if (inside) before?.el.focus({ preventScroll: true });
      panel.hidden = true;
      canvas.relight(board, null);
      return;
    }
    const title = describe(board, box);
    if (panel.scrollTop) panel.scrollTop = 0;
    panel.hidden = false;
    panel.style.setProperty('--tall', board.view.style.height);
    box.el.setAttribute('aria-expanded', 'true');
    box.el.classList.add('is-selected');
    if (into || inside) title.focus({ preventScroll: true });
    canvas.relight(board, null);
    requestAnimationFrame(() => { // the panel took some of the room
      if (board.selected !== box.name) return;
      const tiny = board.scale < 0.45 && board.view.clientWidth < 500; // a phone shows the whole map too small to read
      canvas.glide(board, () => (tiny ? canvas.approach(board, box) : canvas.reveal(board, box)));
      if (panel.offsetTop > board.view.offsetTop) panel.scrollIntoView({ block: 'nearest' });
    });
  }

  // ---------- the map ----------
  function draw(board, line) {
    const [from, to] = [line.from, line.to].map((name) => board.boxes.get(name));
    const loop = from === to ? 10 : 0;
    const { path, ends, middle } = curve(from, to, from.y + from.height / 2 + line.shift - loop, to.y + to.height / 2 + line.shift + loop);
    const [x, y, way] = ends[1];
    line.curves.forEach((el) => el.setAttribute('d', path));
    line.arrow.setAttribute('d', `M${x} ${y}l${9 * way} -5v10z`);
    line.label.setAttribute('x', middle[0]);
    line.label.setAttribute('y', middle[1] - 5);
  }

  const canvas = window.azdCanvas(helpers, {
    key: 'map',
    box: '.azd-map-box',
    uses: true,
    pick,
    name: (el) => el.dataset.box,
    about: (el) => ({ words: el.textContent.toLowerCase() }),
    lines: (el) => read(el),

    paths(line, make) {
      line.curves = ['azd-canvas-hit', `azd-map-line${line.seen ? ' is-seen' : ''}`].map((name) => make('path', { class: name }));
      line.arrow = make('path', { class: 'azd-map-arrow' });
      line.label = make('text', { class: 'azd-map-label' }, line.note || '');
      const says = `${titleOf(line.from)} uses ${titleOf(line.to)}: ${line.seen ? 'seen' : 'declared'}${line.note ? `, ${line.note}` : ''}`;
      return [make('title', {}, says), ...line.curves, line.arrow, line.label];
    },

    draw,

    // What a refresh brought: boxes and lines come and go, and the others stay where they are.
    merge(board, el) {
      const lines = read(el, board.el);
      const before = new Set(board.lines.map(same));
      const found = new Map($$('.azd-map-box', el).map((box) => [box.dataset.box, box]));
      board.boxes.forEach((box, name) => {
        const now = found.get(name);
        if (!now) { box.el.remove(); box.mark.remove(); board.boxes.delete(name); return; }
        box.el.replaceChildren(...now.childNodes);
        ['aria-label', 'data-place', 'data-rows'].forEach((key) => (now.hasAttribute(key) ? box.el.setAttribute(key, now.getAttribute(key)) : box.el.removeAttribute(key)));
        box.words = box.el.textContent.toLowerCase();
        canvas.measure(box);
      });
      const added = [...found].filter(([name]) => !board.boxes.has(name)).map(([, box]) => { $('.azd-canvas', board.el).append(box); return canvas.addBox(board, box); });
      canvas.addLines(board, lines);
      added.forEach((box) => canvas.settle(board, box));
      const changed = added.map((box) => box.el).concat(board.lines.filter((line) => !before.has(same(line))).map((line) => line.group));
      changed.forEach((one) => one.classList.add('is-new'));
      setTimeout(() => changed.forEach((one) => one.classList.remove('is-new')), 2500);
      board.lines.forEach((line) => draw(board, line));
      if (board.boxes.has(board.selected)) describe(board, board.boxes.get(board.selected));
      else if (board.selected) pick(board, null);
      canvas.show(board);
      if (board.fitted && !canvas.whole(board)) canvas.glide(board, () => canvas.fit(board, !!board.selected));
      canvas.relight(board, null);
    },
  });

  return {
    ...canvas,

    actions: {
      ...canvas.actions,
      'map-go': ({ dataset }) => { const board = canvas.active(); pick(board, board.boxes.get(dataset.box), true); },
      'map-close': () => pick(canvas.active(), null),
    },
  };
};
