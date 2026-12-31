/*
 * The code editor of the Azu development dashboard, for the SQL editor and the CQL Runner.
 * Vanilla JS, no dependencies: a <textarea> over a coloured copy of its text, so the browser keeps typing, undo,
 * selection and input methods. The markup is `Dashboard::Editor`.
 *
 *   window.azdEditor(helpers, id, language) -> an editor for `#<id>`
 *
 * What it does not know is the language's to say:
 *
 *   parts(text)                    yields [piece, kind]: every piece of the text and the class it is coloured by
 *   candidates(text, caret, asked) what could be written at the caret: { items: [{ name, note }], start }
 *   insert(item)                   the text an item, or the name a problem suggests, is written as
 *   check(text)                    the word on the text, while it is written: null, or { good, words, problem }
 *   run(event)                     Ctrl/Cmd+Enter
 *   indents                        whether a new line starts where the one before it did
 *
 * A problem is `Dev::Problem`: { error, line, column, offset, length, suggestion }, its place counted in characters.
 * Everything is written with textContent, never innerHTML.
 */
window.azdEditor = (helpers, id, language) => {
  'use strict';

  const { $, $$, node } = helpers;
  const area = () => $(`#${id}`);
  const box = () => area().closest('.azd-editor');
  const list = () => $('.azd-suggest', box());
  const link = (text, onclick) => {
    const el = node('button', text, 'azd-link');
    el.type = 'button';
    el.addEventListener('click', onclick);
    return el;
  };

  // ---------- colours, lines, the underline ----------
  let problem = null; // { start, end } of the underline, in the text it was found in
  let problemText = '';

  function paint() {
    const input = area();
    if (!input) return;
    const text = input.value;
    const marked = problem && problemText === text ? problem : null;
    const pieces = [];
    let at = 0;
    for (const [part, kind] of language.parts(text)) {
      const cuts = marked ? [marked.start, marked.end].map((cut) => Math.min(Math.max(cut - at, 0), part.length)) : [0, 0];
      [[part.slice(0, cuts[0]), ''], [part.slice(...cuts), ' is-wrong'], [part.slice(cuts[1]), '']].forEach(([piece, wrong]) => {
        if (piece) pieces.push(node('span', piece, `${kind && `azd-sql-${kind}`}${wrong}`.trim()));
      });
      at += part.length;
    }
    $('.azd-editor-paint', box()).replaceChildren(...pieces, '\n');
    const count = text.split('\n').length;
    const wrongLine = marked ? text.slice(0, marked.start).split('\n').length : 0;
    $('.azd-editor-lines', box()).replaceChildren(...Array.from({ length: count }, (_, i) => node('span', String(i + 1), i + 1 === wrongLine ? 'is-wrong' : '')));
    input.rows = Math.min(Math.max(count, 4), 18);
    follows();
  }

  // The coloured copy and the line numbers go where the textarea is scrolled to.
  function follows() {
    const input = area();
    $('.azd-editor-paint', box()).style.transform = `translate(${-input.scrollLeft}px, ${-input.scrollTop}px)`;
    $('.azd-editor-lines', box()).style.transform = `translateY(${-input.scrollTop}px)`;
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

  // Another text, with the caret left where it is on the page.
  function fill(text) {
    area().value = text;
    edited();
  }

  // Another text to go on with, as from the history.
  function open(text) {
    fill(text);
    box().scrollIntoView({ block: 'center' });
    area().focus({ preventScroll: true });
  }

  // ---------- check ----------
  let checkTimer;
  let checks = 0;

  function checkSoon() {
    clearTimeout(checkTimer);
    checks += 1; // an answer on its way is about an older text
    say('');
    checkTimer = setTimeout(() => judge(language.check), 350);
  }

  // Shows what `ask` answers about the text, unless it was edited or judged anew in the meantime.
  async function judge(ask) {
    const text = area()?.value;
    if (text === undefined) return;
    clearTimeout(checkTimer);
    const asked = ++checks;
    const answer = text.trim() ? await ask(text) : null;
    if (asked === checks) show(text, answer);
  }

  // Characters as the server counts them, in the units a textarea counts in.
  const unit = (text, characters) => [...text].slice(0, characters).join('').length;

  function show(text, answer) {
    const found = answer?.problem;
    problem = null;
    if (Number.isInteger(found?.offset)) {
      const start = unit(text, found.offset);
      problem = { start, end: Math.max(unit(text, found.offset + (found.length || 1)), start + 1) };
      problemText = text;
    }
    paint();
    if (found) say(found.error, 'is-bad', found);
    else say(answer?.words || '', answer?.good ? 'is-good' : '');
  }

  function say(words, status = '', found = {}) {
    const line = $(`#${id}-check`);
    line.className = `azd-sql-check ${status}`.trim();
    line.replaceChildren();
    if (found.line) line.append(link(`Line ${found.line}, column ${found.column}`, goTo));
    line.append(node('span', words, ''));
    if (found.suggestion && problem) line.append(link(`Use ${found.suggestion}`, () => fix(found.suggestion)));
  }

  function goTo() {
    if (!problem) return;
    area().focus();
    area().setSelectionRange(problem.start, problem.end);
  }

  function fix(name) {
    if (problem && problemText === area().value) write(problem.start, problem.end, language.insert({ name, quote: true }));
  }

  // The word of a run that failed, when the text is still the one that ran.
  function fail(text, found) {
    if (area().value !== text) return;
    clearTimeout(checkTimer);
    checks += 1;
    show(text, { problem: found });
  }

  // ---------- suggestions ----------
  const suggest = { items: [], active: 0, start: 0 };

  // Whether the caret is in a comment or a text, which an open one is up to its end.
  function insideText(text, caret) {
    let at = 0;
    for (const [part, kind] of language.parts(text)) {
      if (at >= caret) return false;
      if ((kind === 'comment' || kind === 'text') && caret < at + part.length + (/^(?:--|#)|[^'"]$/.test(part) ? 1 : 0)) return true;
      at += part.length;
    }
    return false;
  }

  function openSuggestions(asked = false) {
    const input = area();
    const caret = input.selectionStart;
    if (caret !== input.selectionEnd || insideText(input.value, caret)) { closeSuggestions(); return; }
    Object.assign(suggest, language.candidates(input.value, caret, asked), { active: 0 });
    list().hidden = !suggest.items.length;
    list().replaceChildren(...suggest.items.map((item, index) => {
      const option = node('li', item.name, '');
      option.id = `${id}-option-${index}`;
      option.setAttribute('role', 'option');
      option.dataset.index = index;
      if (item.note) option.append(node('span', item.note, 'azd-muted'));
      return option;
    }));
    placeSuggestions();
    markSuggestion();
  }

  function placeSuggestions() {
    const input = area();
    if (list().hidden) return;
    const range = document.createRange();
    const walker = document.createTreeWalker($('.azd-editor-paint', box()), NodeFilter.SHOW_TEXT);
    let left = suggest.start;
    let text = walker.nextNode();
    while (text && left > text.length) { left -= text.length; text = walker.nextNode(); }
    if (!text) return;
    range.setStart(text, left);
    range.collapse(true);
    const place = range.getClientRects()[0] || text.parentElement.getBoundingClientRect();
    const around = input.getBoundingClientRect();
    list().style.top = `${place.bottom - around.top + 2}px`;
    list().style.left = `${Math.max(0, Math.min(place.left - around.left, around.width - list().offsetWidth))}px`;
  }

  function markSuggestion() {
    $$('[role="option"]', list()).forEach((option, index) => {
      option.setAttribute('aria-selected', String(index === suggest.active));
      if (index === suggest.active) option.scrollIntoView({ block: 'nearest' });
    });
    if (suggest.items.length) area().setAttribute('aria-activedescendant', `${id}-option-${suggest.active}`);
    else area().removeAttribute('aria-activedescendant');
  }

  function closeSuggestions() {
    if (!area()) return;
    suggest.items = [];
    list().hidden = true;
    markSuggestion();
  }

  function accept(index = suggest.active) {
    const item = suggest.items[index];
    if (!item) return;
    write(suggest.start, area().selectionStart, language.insert(item));
    closeSuggestions();
  }

  // ---------- events ----------
  function indent() {
    const { value, selectionStart: start, selectionEnd: end } = area();
    const [margin] = value.slice(value.lastIndexOf('\n', start - 1) + 1, start).match(/^[ \t]*/);
    if (margin) write(start, end, `\n${margin}`);
    return Boolean(margin);
  }

  // Whether the key was the editor's.
  function key(event) {
    if (event.isComposing) return false;
    const control = event.metaKey || event.ctrlKey;
    if (event.key === 'Enter' && control) { language.run(event); return true; }
    if (event.key === ' ' && event.ctrlKey) { openSuggestions(true); return true; }
    const count = suggest.items.length;
    if (!count) return Boolean(language.indents) && event.key === 'Enter' && !event.shiftKey && !event.altKey && indent();
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      suggest.active = (suggest.active + (event.key === 'ArrowDown' ? 1 : -1) + count) % count;
      markSuggestion();
    } else if (event.key === 'Enter' || (event.key === 'Tab' && !event.shiftKey)) accept();
    else if (event.key === 'Escape') closeSuggestions();
    else return false;
    return true;
  }

  // Listens to the editor that is on the page: a refresh keeps it, or brings one that was not there before. True for a new one.
  const known = new WeakSet();
  function start() {
    const input = area();
    if (!input || known.has(input)) return false;
    known.add(input);
    input.addEventListener('keydown', (event) => { if (key(event)) event.preventDefault(); }); // what is done with it, `dashboard.js` leaves alone
    input.addEventListener('input', (event) => edited({
      suggest: (event.inputType === 'insertText' && event.data?.length === 1 && event.data !== '\n')
        || (event.inputType?.startsWith('delete') && suggest.items.length > 0),
    }));
    input.addEventListener('scroll', () => { follows(); closeSuggestions(); });
    input.addEventListener('blur', closeSuggestions);
    list().addEventListener('mousedown', (event) => {
      event.preventDefault(); // the caret stays where it is
      const option = event.target.closest('[role="option"]');
      if (option) accept(Number(option.dataset.index));
    });
    paint();
    return true;
  }

  return { start, paint, open, fill, judge, say, fail, closeSuggestions, text: () => area()?.value };
};

// The items that begin with the word, then those that hold it (`within`); none once the word is complete.
window.azdEditor.match = (pool, word, start) => {
  const typed = word.toLowerCase();
  const starts = pool.filter(({ name }) => name.toLowerCase().startsWith(typed));
  const holds = typed.length > 1 ? pool.filter(({ name, within }) => within && name.toLowerCase().indexOf(typed) > 0) : [];
  const items = [...starts, ...holds].slice(0, 8);
  const finished = items.some(({ name, insert = name }) => insert.toLowerCase() === typed);
  return { items: finished ? [] : items, start };
};
