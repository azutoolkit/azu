/*
 * The CQL Runner tab of the Azu development dashboard: Crystal CQL in the editor (`editor.js`), checked while it is
 * written, and what came of a run. Vanilla JS, no dependencies; `dashboard.js` calls it with its own helpers.
 *
 *   colours   a scanner of Crystal's tokens, not a parser: it knows texts, symbols, keywords and the app's models
 *   suggest   models, and along a chain that starts at one: query methods, scopes, columns, relations
 *   check     the syntax while typing (`validate`); names and types, which take the compiler seconds, on "Check"
 *   run       compiled and run by `Dev::CQLRunner`, rolled back unless "Commit changes" is on
 *
 * What the server sends is written with textContent, never innerHTML.
 */
window.azdCQL = (helpers) => {
  'use strict';

  const { $, $$, callTool, node, output, resultTable, remember, readHistory, renderHistory } = helpers;

  const models = () => JSON.parse($('#azd-cql-models')?.dataset.models || '[]');
  const modelNamed = (name) => models().find((model) => model.name === name.replace(/^::/, ''));

  // ---------- colours ----------
  const KEYWORDS = `abstract alias as begin break case class def do else elsif end ensure enum extend false for if in include is_a? lib macro
    module next nil nil? of out private protected puts raise require rescue responds_to? return select self sizeof struct super then true
    typeof uninitialized union unless until verbatim when while with yield`.split(/\s+/);
  const TOKEN = new RegExp([
    '(?<comment>#[^\\n]*)', '(?<text>"(?:#\\{[^}]*\\}|\\\\[\\s\\S]?|[^"\\\\])*(?:"|$)|\'(?:\\\\[^\\n]?|[^\'\\\\\\n])[^\'\\n]*\'|%[wiq]?(?:\\([^)]*(?:\\)|$)|\\[[^\\]]*(?:\\]|$)|\\{[^}]*(?:\\}|$))|(?<=[(,=~]\\s*)/(?![\\s/])(?:\\\\.|[^/\\\\\\n])+/[imx]*)',
    '(?<symbol>(?<![:\\w]):(?:"[^"]*"?|[\\p{L}_][\\p{L}\\p{N}_]*[?!]?))', '(?<number>\\b\\d[\\d_]*(?:\\.\\d+)?(?:_?[iuf]\\d+)?\\b)',
    '(?<constant>\\b\\p{Lu}[\\p{L}\\p{N}_]*(?:::\\p{Lu}[\\p{L}\\p{N}_]*)*)', '(?<word>[\\p{L}_][\\p{L}\\p{N}_]*[?!]?)',
  ].join('|'), 'gu');

  function* parts(text) {
    const known = models();
    const names = new Set(known.map((model) => model.name));
    const columns = new Set(known.flatMap((model) => model.columns.map((column) => column.name)));
    let at = 0;
    for (const match of text.matchAll(TOKEN)) {
      if (match.index > at) yield [text.slice(at, match.index), ''];
      const { comment, text: string, symbol, number, constant, word } = match.groups;
      at = match.index + match[0].length;
      const method = text[match.index - 1] === '.';
      const argument = text[at] === ':' && text[at + 1] !== ':';
      yield [match[0], comment ? 'comment' : string ? 'text' : number ? 'number' : symbol ? (columns.has(symbol.slice(1)) ? 'column' : 'symbol')
        : constant ? (names.has(constant) ? 'table' : '') : argument ? (columns.has(word) ? 'column' : '')
          : method ? 'function' : KEYWORDS.includes(word) ? 'keyword' : ''];
    }
    if (at < text.length) yield [text.slice(at), ''];
  }

  // ---------- suggestions ----------
  // Methods of CQL, the most used first. `spec/azu/dev/cql_editor_spec.cr` reads these lists and asks CQL whether it has them.
  const METHODS = {
    model: `where find find_by all first last count order limit create! new select joins preload pluck exists? find_by! find! last! first!
      left_joins eager_load group having distinct offset pick ids sum average minimum maximum any? empty? many? take sole find_each find_in_batches
      each reorder reverse_order rewhere none explain find_or_initialize_by create_or_find_by first_or_create first_or_initialize unscoped
      delete_all`.split(/\s+/),
    query: `where order limit all first last count select joins preload pluck exists? find_by to_a to_sql update_all delete_all left_joins
      eager_load group having distinct offset pick ids sum average minimum maximum any? empty? many? take sole find_each find_in_batches each
      reorder reverse_order rewhere none explain find find! find_by! first! last! unscope`.split(/\s+/),
    many: 'all where order limit first last count size build create find_by exists? empty? ids each map'.split(' '),
    record: 'save! update! delete! reload! save valid? errors attributes persisted? touch!'.split(' '),
  };
  // What a method answers, when that can be followed further: the same query, or one record.
  const CHAINS = new Set('where order limit select joins preload left_joins eager_load group having distinct offset reorder reverse_order rewhere none unscoped unscope'.split(' '));
  const RECORDS = new Set('find find! find_by find_by! first first! last last! take sole create! new find_or_initialize_by create_or_find_by first_or_create first_or_initialize build create'.split(' '));
  // What the arguments of a method name: columns with a value, columns, or relations.
  const FIELDS = new Set('where rewhere find_by find_by! exists? create! new update! update_all find_or_initialize_by create_or_find_by first_or_create first_or_initialize build create'.split(' '));
  const COLUMNS = new Set('order reorder select pluck pick group sum average minimum maximum'.split(' '));
  const RELATIONS = new Set('joins left_joins preload eager_load'.split(' '));
  const CLOSERS = { ')': '(', ']': '[', '}': '{' };

  // The text with what is in quotes and comments blanked, so that only code is left to look at. As long as the text.
  const codeOf = (text) => [...parts(text)].map(([part, kind]) => (kind === 'text' || kind === 'comment' ? part.replace(/[^\n]/g, '_') : part)).join('');

  // Where the bracket opens that the caret is in, or the one that closes at the end of `code`.
  function opening(code) {
    const open = [];
    for (let i = code.length - 1; i >= 0; i -= 1) {
      if (CLOSERS[code[i]]) open.push(CLOSERS[code[i]]);
      else if ('([{'.includes(code[i])) {
        if (!open.length) return i;
        if (open.pop() !== code[i]) return -1;
      }
    }
    return -1;
  }

  // What the expression at the end of `code` is: { model, kind }, kind being one of METHODS, or null when that is not known.
  function typeAt(code, depth = 0) {
    const calls = [];
    let rest = code.trimEnd();
    for (;;) {
      let args = false;
      while (rest.endsWith(')') || rest.endsWith('}')) {
        const open = opening(rest.slice(0, -1));
        if (open < 0) return null;
        args ||= rest.slice(open + 1, -1).trim() !== '';
        rest = rest.slice(0, open).trimEnd();
      }
      const name = rest.match(/(?:::)?[A-Z]\w*(?:::[A-Z]\w*)*$|[a-z_]\w*[?!]?$/)?.[0];
      if (!name) return null;
      const before = rest.slice(0, -name.length);
      if (!/(?<!\.)\.$/.test(before)) return follow(typeOf(name, before, depth), calls);
      calls.unshift({ name, args });
      rest = before.slice(0, -1).trimEnd();
    }
  }

  function follow(start, calls) {
    return calls.reduce((type, { name, args }) => {
      if (!type) return null;
      const { model, kind } = type;
      if (kind === 'record') {
        const relation = model.relations.find((one) => one.name === name);
        const target = relation?.model && modelNamed(relation.model);
        return target ? { model: target, kind: ['has_many', 'through'].includes(relation.kind) ? 'many' : 'record' } : null;
      }
      if (CHAINS.has(name) || (kind !== 'many' && model.scopes.includes(name))) return { model, kind: 'query' };
      return RECORDS.has(name) && !(args && ['first', 'last', 'take'].includes(name)) ? { model, kind: 'record' } : null; // `first(3)` is a list
    }, start);
  }

  // A model by its name, or a variable by what it was given last.
  function typeOf(name, before, depth) {
    if (/^(?:::)?[A-Z]/.test(name)) { const model = modelNamed(name); return model ? { model, kind: 'model' } : null; }
    const given = [...before.matchAll(new RegExp(`(?<![\\w.@:])${name.replace(/[?!]$/, '\\$&')}\\s*=(?![=~>])`, 'g'))].at(-1);
    if (!given || depth > 5) return null;
    const value = before.slice(given.index + given[0].length);
    return typeAt(before.slice(0, given.index) + value.slice(0, statementEnd(value)), depth + 1);
  }

  // Up to the line break or `;` that ends the statement: not one in brackets, nor before a line that goes on with a `.`.
  function statementEnd(code) {
    let depth = 0;
    for (let i = 0; i < code.length; i += 1) {
      if ('([{'.includes(code[i])) depth += 1;
      else if (CLOSERS[code[i]]) depth -= 1;
      else if (depth <= 0 && (code[i] === ';' || (code[i] === '\n' && code.slice(0, i).trim() && !/^\s*\./.test(code.slice(i))))) return i;
    }
    return code.length;
  }

  // The call whose arguments the caret is in, when it is one that names columns or relations.
  function callAt(code) {
    const open = opening(code);
    const name = open > 0 && code[open] === '(' ? code.slice(0, open).match(/\.([a-z_]\w*[?!]?)$/)?.[1] : null;
    if (!name || !(FIELDS.has(name) || COLUMNS.has(name) || RELATIONS.has(name))) return null;
    const type = typeAt(code.slice(0, open - name.length - 1));
    return type && { name, model: type.model, given: code.slice(open + 1) };
  }

  const column = (item) => ({ note: item.type, within: true, ...item });

  function argumentsOf({ name, model, given }, symbol) {
    const used = new Set([...given.matchAll(/(\w+):(?!:)|(?<!:):(\w+)/g)].map((found) => found[1] || found[2]));
    const left = model.columns.filter((one) => !used.has(one.name));
    if (FIELDS.has(name)) return symbol ? [] : left.map((one) => column({ name: one.name, type: one.type, insert: `${one.name}: ` }));
    const names = RELATIONS.has(name)
      ? model.relations.filter((one) => !used.has(one.name)).map((one) => ({ name: one.name, type: `${one.kind}${one.model ? ` ${one.model}` : ''}` }))
      : left;
    return names.map((one) => column({ name: symbol ? `:${one.name}` : one.name, type: one.type, insert: `:${one.name}` }));
  }

  function membersOf({ model, kind }) {
    const methods = METHODS[kind].map((name) => ({ name, note: 'method' }));
    if (kind === 'record') {
      return [...model.columns.map(({ name, type }) => ({ name, note: type })), ...model.relations.map((one) => ({ name: one.name, note: one.kind })), ...methods];
    }
    return [...(kind === 'many' ? [] : model.scopes.map((name) => ({ name, note: 'scope' }))), ...methods];
  }

  function candidates(text, caret, asked) {
    const code = codeOf(text).slice(0, caret);
    const word = code.match(/(?:(?<![:\w]):)?(?:[A-Za-z_]\w*(?:::\w*)*[?!]?)?$/)[0];
    const symbol = word.startsWith(':');
    const lead = code.slice(0, code.length - word.length);
    const start = caret - word.length;
    const { match } = window.azdEditor;
    if (/(?<!\.)\.\s*$/.test(lead)) {
      const type = !symbol && !/\d\.$/.test(lead) && typeAt(lead.trimEnd().slice(0, -1));
      return match(type ? membersOf(type) : [], word, start);
    }
    // At the start of an argument; right after a comma only once something is written, so that Enter still ends the line
    if (/\(\s*$/.test(lead) || (/,\s*$/.test(lead) && (word || asked || /\s$/.test(lead)))) {
      const call = callAt(lead);
      const items = match(call ? argumentsOf(call, symbol) : [], word, start);
      if (items.items.length || !word) return items;
    }
    if (symbol || KEYWORDS.includes(word) || (!word && !asked)) return { items: [], start };
    const variables = [...new Set([...lead.matchAll(/(?<![\w.@:])([a-z_]\w*)\s*=(?![=~>])/g)].map((found) => found[1]))];
    const constants = /^[a-z]/.test(word) ? [] : models().map((model) => ({ name: model.name, note: model.table, within: true }));
    return match([...variables.map((name) => ({ name, note: 'variable' })), ...constants], word, start);
  }

  // ---------- check ----------
  async function ask(code, mode) {
    try {
      const answer = await callTool('cql', { code, mode });
      if (!answer) return null; // the formatter was too slow to say
      if (!answer.valid) return { problem: answer.problem };
      return { good: true, words: answer.types ? `The compiler accepts this snippet (${(answer.ms / 1000).toFixed(1)} s). Nothing was run.` : 'The syntax is fine. Check looks at names and types too.' };
    } catch (error) {
      return { problem: { error: error.message } };
    }
  }

  const editor = window.azdEditor(helpers, 'azd-cql-code', {
    parts,
    candidates,
    insert: ({ name, insert = name }) => insert,
    check: (code) => ask(code, 'validate'),
    run: (event) => (event.shiftKey ? check() : run()),
    indents: true,
  });

  const buttons = () => $$('[data-action="cql-run"], [data-action="cql-check"]');

  // One compiler at a time: the buttons wait, and the focus goes back to the one that was pressed.
  async function compiling(work) {
    if (!editor.text()?.trim() || buttons()[0].disabled) return;
    const focused = document.activeElement;
    editor.closeSuggestions();
    buttons().forEach((button) => { button.disabled = true; });
    await work(editor.text());
    buttons().forEach((button) => { button.disabled = false; });
    if (document.activeElement === document.body && buttons().includes(focused)) focused.focus(); // disabling took it away
  }

  const check = () => compiling(() => {
    editor.say('Compiling, to look at names and types. Nothing is run.');
    return editor.judge((code) => ask(code, 'check'));
  });

  // ---------- run ----------
  const history = () => renderHistory($('#azd-cql-history'), 'cql', (code) => code.replace(/\s+/g, ' '));

  const run = (mode = 'run') => compiling(async (code) => {
    const out = $('#azd-cql-result');
    remember('cql', code);
    history();
    out.replaceChildren(node('p', 'Compiling and running. The first run takes longest.', 'azd-muted'));
    try {
      const answer = await callTool('cql', { code, commit: $('#azd-cql-commit').checked, mode });
      showRun(out, answer, mode);
      if (answer.problem) editor.fail(code, answer.problem);
    } catch (error) {
      out.replaceChildren(node('p', error.message, 'azd-sql-error'));
    }
  });

  // The database's plan for each statement the snippet sent.
  function showPlans(out, result, mode) {
    const analyze = mode === 'explain_analyze';
    if (analyze && !result.analyzes) out.append(node('p', 'The runner can only time statements on PostgreSQL. This is the plan without times.', 'azd-muted'));
    if (!result.plans.length) out.append(node('p', 'The snippet sent no statement that has a plan.', 'azd-muted'));
    for (const plan of result.plans) {
      out.append(node('h4', plan.count > 1 ? `Plan (sent ${plan.count} times)` : 'Plan'), node('code', plan.sql, 'azd-plan-sql'));
      if (analyze && result.analyzes && !plan.analyzed && !plan.error) out.append(node('p', 'Not timed: only a read is run a second time.', 'azd-muted'));
      if (plan.error) out.append(node('p', plan.error, 'azd-sql-error'));
      else out.append(plan.text ? output(plan.text) : node('p', 'The database has no steps to show for it.', 'azd-muted'));
    }
    const more = result.plan_count - result.plans.length;
    if (more > 0) out.append(node('p', `${more} more statement(s) were not explained.`, 'azd-muted'));
  }

  function showRun(out, run, mode) {
    const result = run.result;
    const error = run.error || result?.error;
    const times = [`compiled in ${(run.compile_ms / 1000).toFixed(1)} s`];
    if (result && !result.plans) times.unshift(`ran in ${result.ms.toFixed(1)} ms`); // with plans, the time to explain is in it
    if (result) times.unshift(result.committed ? 'Committed' : 'Rolled back');
    out.replaceChildren(node('p', times.join(', '), 'azd-muted'));
    if (error) out.append(node('p', run.line ? `Line ${run.line}: ${error}` : error, 'azd-sql-error'));
    if (result?.plans) showPlans(out, result, mode);
    const value = result?.plans ? null : result?.value; // the plans are what was asked for
    if (value?.columns) {
      out.append(node('p', `${value.rows.length} row(s)${value.truncated ? ', more were left out' : ''}`, 'azd-muted'));
      out.append(resultTable(value.columns, value.rows));
    } else if (value) {
      out.append(output(value.text + (value.truncated ? '\n... (cut)' : '')));
    }
    if (run.output) out.append(node('h4', 'Printed'), output(run.output));
    if (result?.statements.length) {
      const more = result.statement_count - result.statements.length;
      out.append(node('h4', `SQL${more > 0 ? ` (the first ${result.statements.length} of ${result.statement_count})` : ''}`));
      out.append(resultTable(['Statement', 'Time'], result.statements.map((s) => [s.error ? `${s.sql}\n${s.error}` : s.sql, `${s.ms.toFixed(2)} ms`])));
    }
  }

  // The editor of a refreshed page, too: the runner can become available while the page is open.
  function start() {
    if (editor.start()) history();
  }

  const actions = { 'cql-run': (el) => run(el.dataset.mode), 'cql-check': check };

  return { actions, run, start, open: (code) => { if (code) editor.open(code); } };
};
