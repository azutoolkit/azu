/*
 * The entity-relationship diagram of the Azu development dashboard (Catalog tab, "Data"), on the canvas of `canvas.js`.
 *
 * The server writes a box for each table and the relations as JSON in `data-erd`. Here are the lines between the columns, and
 * the tables that open to show all of theirs.
 */
window.azdERD = (helpers) => {
  'use strict';

  const { $, $$ } = helpers;
  const { curve } = window.azdCanvas;

  // The middle of a column's row, or of the name when the table does not show that column.
  function height(table, column) {
    const row = table.rows.get(column);
    const at = row?.offsetParent ? row : table.head;
    return table.y + at.offsetTop + at.offsetHeight / 2;
  }

  // The end of a line at a table: a fork for many, a bar for one, and further out a circle where there may be none.
  function end([x, y, way], many, none) {
    const at = (far) => x + far * way;
    const foot = many ? `M${x} ${y - 6}L${at(12)} ${y}L${x} ${y + 6}` : `M${at(8)} ${y - 6}V${y + 6}`;
    return foot + (none ? `M${at(13)} ${y}a4 4 0 1 0 ${8 * way} 0a4 4 0 1 0 ${-8 * way} 0` : `M${at(13)} ${y - 6}V${y + 6}`);
  }

  const canvas = window.azdCanvas(helpers, {
    key: 'erd',
    box: '.azd-erd-table',
    name: (el) => el.dataset.table,
    lines: (el) => JSON.parse(el.dataset.erd),

    about(el) {
      const rows = new Map($$('[data-column]', el).map((row) => [row.dataset.column, row]));
      return { head: $('.azd-erd-name', el), rows, words: [el.dataset.table, ...rows.keys()].join(' ').toLowerCase() };
    },

    paths(line, make) {
      line.curves = ['azd-canvas-hit', 'azd-erd-line'].map((name) => make('path', { class: name }));
      line.ends = make('path', { class: 'azd-erd-ends' });
      return [make('title', {}, line.says), ...line.curves, line.ends];
    },

    draw(board, line) {
      const [from, to] = [line.from, line.to].map((name) => board.boxes.get(name));
      const { path, ends } = curve(from, to, height(from, line.columns[0]), height(to, line.references[0]));
      line.curves.forEach((el) => el.setAttribute('d', path));
      line.ends.setAttribute('d', end(ends[0], line.many, true) + end(ends[1], false, line.optional));
    },

    lit(table, lines) {
      const ends = new Set(lines.flatMap((line) => [...(line.from === table.name ? line.columns : []), ...(line.to === table.name ? line.references : [])]));
      table.rows.forEach((row, name) => row.classList.toggle('is-end', ends.has(name)));
    },
  });

  return {
    ...canvas,

    // Goes to a table, once the diagram can be seen.
    find(name) {
      const board = canvas.active();
      const table = board?.boxes.get(name);
      if (!table) return;
      table.el.focus({ preventScroll: true });
      board.view.scrollIntoView({ block: 'nearest' });
      canvas.reveal(board, table);
    },

    actions: {
      ...canvas.actions,
      'erd-more': (button) => {
        const board = canvas.active();
        const table = canvas.boxOf(board, button);
        const open = button.getAttribute('aria-expanded') !== 'true';
        button.setAttribute('aria-expanded', String(open));
        table.said ??= button.textContent;
        button.textContent = open ? 'Fewer columns' : table.said;
        table.el.classList.toggle('is-open', open);
        table.el.style.zIndex = open ? 1 : '';
        canvas.measure(table);
        canvas.redraw(board, table);
        canvas.show(board);
      },
    },
  };
};
