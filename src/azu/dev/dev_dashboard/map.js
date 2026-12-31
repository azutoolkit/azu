/*
 * The architecture map of the Azu development dashboard (Catalog tab, "Map"), on the canvas of `canvas.js`.
 *
 * The server writes a box for each service, table, job and so on, and the lines in `data-map`. Here are the lines, which box
 * is selected, and what a refresh adds to a map that is drawn. What is known of a box is in the dashboard's drawer.
 */
window.azdMap = (helpers) => {
  'use strict';

  const { $, $$ } = helpers;
  const { curve } = window.azdCanvas;

  const MOVING = 80; // with more dotted lines only those that are lit move
  const BETWEEN = 12; // apart, for lines between the same boxes

  const titleOf = (name) => name.slice(name.indexOf('/') + 1);
  const same = (line) => JSON.stringify([line.from, line.to, line.note, line.seen]);

  // What the quick filter looks in: the text of a box, and the routes of a service.
  const words = (el) => `${el.textContent} ${el.dataset.words || ''}`.toLowerCase();

  // The lines the server wrote into *el*. The map it is for, *drawn*, is told when there are too many to move.
  function read(el, drawn = el) {
    const lines = JSON.parse(el.dataset.map);
    drawn.classList.toggle('is-calm', lines.filter(({ seen }) => seen).length > MOVING);
    const between = new Map();
    lines.forEach((line) => {
      const pair = [line.from, line.to].sort().join('\n');
      (between.get(pair) || between.set(pair, []).get(pair)).push(line);
    });
    between.forEach((all) => all.forEach((line, i) => { line.shift = (i - (all.length - 1) / 2) * BETWEEN; }));
    return lines;
  }

  // ---------- the selected box ----------
  // Selects the box *name*, or none. Its drawer is the dashboard's (`showBox`), which calls this.
  function mark(name) {
    const board = canvas.active();
    if (!board) return;
    const [before, box] = [board.selected, name].map((one) => board.boxes.get(one));
    before?.el.setAttribute('aria-expanded', 'false');
    before?.el.classList.remove('is-selected');
    board.selected = box ? name : null;
    box?.el.setAttribute('aria-expanded', 'true');
    box?.el.classList.add('is-selected');
    canvas.relight(board, null);
    if (!box) return;
    requestAnimationFrame(() => { // the drawer took some of the room
      if (board.selected !== name) return;
      const tiny = board.scale < 0.45 && board.view.clientWidth < 500; // a phone shows the whole map too small to read
      canvas.glide(board, () => (tiny ? canvas.approach(board, box) : canvas.reveal(board, box)));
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
    pick: (board, box, focus = false) => helpers.showBox(box ? box.name : null, { focus }),
    name: (el) => el.dataset.box,
    about: (el) => ({ words: words(el) }),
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
        ['aria-label', 'data-words'].forEach((key) => (now.hasAttribute(key) ? box.el.setAttribute(key, now.getAttribute(key)) : box.el.removeAttribute(key)));
        box.words = words(box.el);
        canvas.measure(box);
      });
      const added = [...found].filter(([name]) => !board.boxes.has(name)).map(([, box]) => { $('.azd-canvas', board.el).append(box); return canvas.addBox(board, box); });
      canvas.addLines(board, lines);
      added.forEach((box) => canvas.settle(board, box));
      const changed = added.map((box) => box.el).concat(board.lines.filter((line) => !before.has(same(line))).map((line) => line.group));
      changed.forEach((one) => one.classList.add('is-new'));
      setTimeout(() => changed.forEach((one) => one.classList.remove('is-new')), 2500);
      board.lines.forEach((line) => draw(board, line));
      if (board.selected && !board.boxes.has(board.selected)) helpers.showBox(null);
      canvas.show(board);
      if (board.fitted && !canvas.whole(board)) canvas.glide(board, () => canvas.fit(board, !!board.selected));
      canvas.relight(board, null);
    },
  });

  return { ...canvas, mark, element: (name) => canvas.active()?.boxes.get(name)?.el };
};
