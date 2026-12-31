/*
 * The workflows of the Azu development dashboard: what a panel draws with `workflow`, from the first step down to the last.
 * Vanilla JS, no dependencies; `dashboard.js` calls it with its own helpers.
 *
 * The server writes the whole workflow, with a state on each step (`data-state`: pending, running, done, warn, failed) and
 * `data-current` true on the one to look at. The styles draw those states. This script adds what takes time:
 *
 *   follow   a refresh hands over the new markup, and only what changed is taken from it, so that the styles can animate it
 *   rocket   flies to the current step
 *   sparks   when a step is done, and confetti when the last one is
 *   replay   the same way once more, up to where it is
 *
 * Somebody who asked for less motion gets the states without the sparks.
 */
window.azdWorkflow = (helpers) => {
  'use strict';

  const { $, $$ } = helpers;

  const QUIET_MS = 120000; // a workflow in which nothing happens for so long is looked at less often
  const calm = window.matchMedia('(prefers-reduced-motion: reduce)');
  const seen = new WeakMap(); // workflow -> the markup it shows
  const observed = new WeakSet();
  const replaying = new WeakSet();
  let changedAt = Date.now();

  const flows = () => $$('[data-flow]');
  const stepsOf = (flow) => $$('.azd-flow-step', flow);
  const wait = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });

  // ---------- the rocket ----------
  function fly(flow) {
    const current = $('[data-current="true"]', flow);
    const rocket = $('.azd-flow-rocket', flow);
    if (!current || !flow.offsetParent) return; // in a part or a tab that is not open
    const first = !rocket.style.transform;
    if (first) rocket.style.transition = 'none';
    rocket.dataset.state = current.dataset.state;
    rocket.style.transform = `translateY(${current.offsetTop}px)`;
    if (!first) return;
    void rocket.offsetTop; // it starts where it is, it does not fly in
    rocket.style.transition = '';
  }

  const resized = new ResizeObserver((entries) => entries.forEach(({ target }) => fly(target)));

  // ---------- sparks ----------
  const COLOURS = ['--good', '--accent', '--chart', '--warn', '--v-patch'];

  function burst(flow, mark, count, reach) {
    if (calm.matches || !flow.offsetParent) return;
    const [box, at] = [flow, mark].map((el) => el.getBoundingClientRect());
    for (let i = 0; i < count; i += 1) {
      const spark = document.createElement('i');
      const angle = (i / count) * 2 * Math.PI + Math.random() * 0.5;
      const far = reach * (0.45 + Math.random() * 0.55);
      const [x, y] = [Math.cos(angle) * far, Math.sin(angle) * far];
      spark.className = 'azd-flow-spark';
      spark.style.cssText = `left:${at.left - box.left + at.width / 2}px;top:${at.top - box.top + at.height / 2}px;background:var(${COLOURS[i % COLOURS.length]})`;
      flow.append(spark);
      spark.animate([
        { transform: 'translate(-50%, -50%) scale(1)', opacity: 1 },
        { transform: `translate(${x}px, ${y}px) rotate(${angle * 90}deg) scale(1)`, opacity: 1, offset: 0.55 },
        { transform: `translate(${x * 1.15}px, ${y + reach * 0.5}px) rotate(${angle * 220}deg) scale(0.3)`, opacity: 0 },
      ], { duration: 700 + Math.random() * reach * 4, easing: 'cubic-bezier(0.15, 0.7, 0.4, 1)' }).finished.then(() => spark.remove(), () => spark.remove());
    }
  }

  // ---------- states ----------
  // Puts a step, or the finish, in a state. One that gets done sparks.
  function put(flow, el, state) {
    const before = el.dataset.state;
    if (before === state) return;
    el.dataset.state = state;
    const index = stepsOf(flow).indexOf(el);
    if (index >= 0) $$('.azd-flow-meter i', flow)[index].dataset.state = state;
    if (state === 'done') burst(flow, $('.azd-flow-mark', el), index < 0 ? 120 : 10, index < 0 ? 280 : 34);
  }

  function point(flow, el) {
    $$('[data-current]', flow).forEach((one) => { one.dataset.current = String(one === el); });
    fly(flow);
  }

  const same = (a, b) => a.getAttribute('aria-label') === b.getAttribute('aria-label') && stepsOf(a).length === stepsOf(b).length;

  // Takes from *fresh*, the same workflow as the server writes it now, what is different.
  function follow(flow, fresh) {
    if (replaying.has(flow) || seen.get(flow) === fresh.outerHTML) return;
    if (seen.has(flow)) changedAt = Date.now();
    seen.set(flow, fresh.outerHTML);
    flow.dataset.moving = fresh.dataset.moving;
    if (!same(flow, fresh)) { // another deploy: nothing to compare it with
      flow.setAttribute('aria-label', fresh.getAttribute('aria-label'));
      flow.replaceChildren(...document.importNode(fresh, true).childNodes);
      fly(flow);
      return;
    }
    ['.azd-flow-now', '.azd-flow-count'].forEach((part) => {
      const [now, next] = [$(part, flow), $(part, fresh).textContent];
      if (now.textContent !== next) now.textContent = next;
    });
    const [ours, theirs] = [flow, fresh].map((one) => [...stepsOf(one), $('.azd-flow-end', one)]);
    theirs.forEach((next, i) => {
      const [body, news] = [ours[i], next].map((el) => $('.azd-flow-body', el));
      if (body.innerHTML !== news.innerHTML) body.replaceChildren(...document.importNode(news, true).childNodes);
      put(flow, ours[i], next.dataset.state);
    });
    point(flow, ours[theirs.findIndex((el) => el.dataset.current === 'true')]);
  }

  // ---------- replay ----------
  async function replay(flow) {
    if (replaying.has(flow)) return;
    const steps = stepsOf(flow);
    const end = $('.azd-flow-end', flow);
    const all = [...steps, end];
    const states = all.map((el) => el.dataset.state);
    const current = $('[data-current="true"]', flow);
    const pace = Math.max(280, Math.min(700, 8000 / steps.length));
    const now = $('.azd-flow-now', flow);
    const said = now.textContent;
    replaying.add(flow);
    now.textContent = 'Replay';
    flow.classList.add('is-replaying');
    all.forEach((el) => put(flow, el, 'pending'));
    point(flow, steps[0]);
    await wait(pace);
    for (let i = 0; i < steps.length && states[i] !== 'pending' && flow.isConnected; i += 1) {
      put(flow, steps[i], 'running');
      point(flow, steps[i]);
      await wait(pace);
      put(flow, steps[i], states[i]);
    }
    point(flow, current);
    await wait(pace);
    all.forEach((el, i) => put(flow, el, states[i]));
    fly(flow);
    now.textContent = said;
    flow.classList.remove('is-replaying');
    replaying.delete(flow);
  }

  return {
    // What a person sees is still going on, so the page asks for news often.
    moving: () => Date.now() - changedAt < QUIET_MS && flows().some((flow) => flow.dataset.moving === 'true' && flow.offsetParent),

    // Keeps the workflows of *page* that *next* has too: puts them in the place of the new ones and answers what makes them
    // follow, to be called when they are back in the document.
    keep(next) {
      const pairs = $$('[data-flow]', next).map((fresh) => [document.getElementById(fresh.id), fresh]).filter(([flow]) => flow);
      pairs.forEach(([flow, fresh]) => fresh.replaceWith(flow));
      return () => pairs.forEach(([flow, fresh]) => {
        void flow.offsetTop; // the styles see the old state first, and animate from it
        follow(flow, fresh);
      });
    },

    // The same without touching the rest of the page.
    news: (next) => flows().forEach((flow) => { const fresh = next.getElementById(flow.id); if (fresh) follow(flow, fresh); }),

    start() {
      flows().forEach((flow) => {
        if (!seen.has(flow)) seen.set(flow, flow.outerHTML);
        if (!observed.has(flow)) { observed.add(flow); resized.observe(flow); }
        fly(flow);
        // What turns for ever goes on from where it was, though a refresh has just put it into the document again
        flow.getAnimations({ subtree: true }).filter((one) => one.effect.getTiming().iterations === Infinity).forEach((one) => { one.startTime = 0; });
      });
    },

    actions: { 'flow-replay': (el) => replay(el.closest('[data-flow]')) },
  };
};
