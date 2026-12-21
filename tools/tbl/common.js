/* Shared by the three pages: talking to the database, drawing, and the timer. */
const TBL = (() => {
  const demo = window.name.startsWith('tbl-demo') && window.parent !== window;
  const cfg = window.TBL_CONFIG || {};
  const ready = demo || !!(cfg.url && cfg.key);

  /* In the practice version the page sits in a frame and its parent holds the database. */
  let seq = 0; const waiting = new Map();
  if (demo) addEventListener('message', e => {
    if (e.source !== window.parent || !e.data || !waiting.has(e.data.tbl)) return;
    const [ok, no] = waiting.get(e.data.tbl); waiting.delete(e.data.tbl);
    e.data.error ? no(new Error(e.data.error)) : ok(e.data.data);
  });

  async function rpc(fn, args) {
    if (demo) return new Promise((ok, no) => { const id = ++seq; waiting.set(id, [ok, no]); window.parent.postMessage({ tbl: id, fn, args }, '*'); });
    let res;
    try {
      res = await fetch(`${cfg.url.replace(/\/$/, '')}/rest/v1/rpc/${fn}`, {
        method: 'POST', headers: { 'Content-Type': 'application/json', apikey: cfg.key }, body: JSON.stringify(args) });
    } catch { const e = new Error('No connection. Trying again…'); e.offline = true; throw e; }
    const body = await res.json().catch(() => null);
    if (!res.ok) {
      const e = new Error(body && body.message || 'Something went wrong. Try again.');
      e.offline = res.status >= 500 || res.status === 429; throw e;
    }
    return body;
  }

  const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const letter = i => String.fromCharCode(65 + i);
  const $ = s => document.querySelector(s);
  const plural = (n, one, many) => `${n} ${n === 1 ? one : many || one + 's'}`;

  const store = {
    get(k) { if (demo) return null; try { return localStorage.getItem('tbl.' + k); } catch { return null; } },
    set(k, v) { if (demo) return; try { v == null ? localStorage.removeItem('tbl.' + k) : localStorage.setItem('tbl.' + k, v); } catch { /* private window */ } }
  };

  /* Redraw without losing what someone is typing. */
  const last = new WeakMap();
  function draw(el, html) {
    const was = last.get(el);
    if (was && was.html === html && el.firstChild === was.first) return false;
    const keep = {}; const act = document.activeElement;
    el.querySelectorAll('input[id],textarea[id],select[id]').forEach(i => { if (i.dataset.dirty) keep[i.id] = i.value; });
    const open = [...el.querySelectorAll('details[id][open]')].map(d => d.id);
    const focus = act && el.contains(act) && act.id ? [act.id, act.selectionStart, act.selectionEnd] : null;
    el.innerHTML = html; last.set(el, { html, first: el.firstChild });
    for (const id in keep) { const i = document.getElementById(id); if (i) { i.value = keep[id]; i.dataset.dirty = 1; } }
    open.forEach(id => { const d = document.getElementById(id); if (d) d.open = true; });
    if (focus) { const i = document.getElementById(focus[0]); if (i) { i.focus({ preventScroll: true }); try { i.setSelectionRange(focus[1], focus[2]); } catch { /* not a text field */ } } }
    return true;
  }
  addEventListener('input', e => { if (e.target.id) e.target.dataset.dirty = 1; }, true);

  let toastT;
  function toast(msg) {
    let t = $('#toast');
    if (!t) { t = document.createElement('div'); t.id = 'toast'; t.className = 'toast'; t.setAttribute('role', 'status'); document.body.append(t); }
    t.textContent = msg; t.classList.add('show'); clearTimeout(toastT); toastT = setTimeout(() => t.classList.remove('show'), 4200);
  }

  /* Timers count against the database clock, so every device agrees. */
  let skew = 0, ends = null;
  function clock(state) { if (state.now) skew = Date.parse(state.now) - Date.now(); ends = state.endsAt ? Date.parse(state.endsAt) : null; tick(); }
  function tick() {
    const left = ends == null ? null : Math.max(0, Math.round((ends - Date.now() - skew) / 1000));
    document.querySelectorAll('[data-clock]').forEach(el => {
      el.hidden = left == null;
      if (left != null) { const t = left ? `${Math.floor(left / 60)}:${String(left % 60).padStart(2, '0')}` : 'Time’s up'; if (el.textContent !== t) el.textContent = t; el.classList.toggle('low', left <= 60); }
    });
  }
  setInterval(tick, 500);

  /* Ask for the state every couple of seconds; back off when the connection drops. */
  function poll(get, use, fail) {
    let stop = false, timer, wait = 2000, busy = false, again = false;
    async function run() {
      if (stop) return; if (busy) { again = true; return; }
      clearTimeout(timer); busy = true;
      try { const s = await get(); if (stop) return; wait = 2000; offline(false); clock(s); use(s); }
      catch (e) { if (stop) return; if (e.offline) { wait = Math.min(wait * 1.5, 10000); offline(true); } else if (fail) { fail(e); } }
      finally { busy = false; }
      if (again) { again = false; return run(); }
      if (!stop) timer = setTimeout(run, wait + Math.random() * 300);
    }
    run();
    const wake = () => { if (!document.hidden) run(); };
    document.addEventListener('visibilitychange', wake);
    return { now: run, stop() { stop = true; clearTimeout(timer); document.removeEventListener('visibilitychange', wake); } };
  }
  function offline(on) {
    let b = $('#offline');
    if (on && !b) { b = document.createElement('div'); b.id = 'offline'; b.className = 'offline'; b.setAttribute('role', 'status'); b.textContent = 'Connection lost. Trying again…'; document.body.append(b); }
    if (b) b.hidden = !on;
  }

  const STEP = {
    lobby: 'Join', quiz: 'Individual quiz', team: 'Team quiz', appeals: 'Appeals', clarify: 'Clarification', match: 'Step back',
    task: 'Application task', reveal: 'Reveal', peer: 'Peer feedback', debrief: 'Debrief', plan: 'Plan your own', end: 'Finish', card: 'What just happened?'
  };
  const stepName = (st, tasks = st.tasks) => st.k === 'card' ? 'What just happened?' : (st.k === 'task' || st.k === 'reveal') && tasks > 1 ? `${STEP[st.k]} ${st.i + 1}` : STEP[st.k];

  const cardHtml = c => `<p class="eyebrow">What just happened?</p><h1>${esc(c?.title)}</h1><p class="card-body">${esc(c?.body)}</p>${c?.why ? `<p class="card-why"><strong>Why it works.</strong> ${esc(c.why)}</p>` : ''}`;

  /* Individuals against their team, on first choices only. */
  function resultsHtml(rs, max, mine) {
    const pc = v => `${Math.round(100 * (v || 0) / max)}%`;
    const bar = (cls, v, label) => `<div class="bar-row"><span>${label}</span><div class="bar"><i class="${cls}" style="width:${pc(v)}"></i></div><b>${v ?? '–'}</b></div>`;
    return `<div class="results">${rs.map(r => `<section class="result${r.team === mine ? ' mine' : ''}"><h3>Team ${r.team}${r.team === mine ? ' (yours)' : ''}</h3>
      ${bar('avg', r.average, 'Average person')}${bar('best', r.best, 'Best person')}${bar('team', r.right, 'Team')}
      <p class="muted">${plural(r.points, 'point')} of ${max * 4} on the scratch card, with appeals</p></section>`).join('')}</div>`;
  }
  const votesHtml = (task, votes) => `<div class="votes">${task.options.map((o, i) => { const v = votes.filter(x => x.choice === i); return `<section class="vote-col${v.length ? '' : ' none'}"><h3><span class="let">${letter(i)}</span> ${esc(o)}</h3>${v.map(x => `<div class="vote"><strong>Team ${x.team}</strong>${x.reason ? `<p>${esc(x.reason)}</p>` : ''}</div>`).join('') || '<p class="muted">No team chose this</p>'}</section>`; }).join('')}</div>`;

  /* Questions in the order the room found them hardest. */
  const hardest = tr => [...tr].filter(t => t.people || t.teams).sort((a, b) => (a.teams ? a.teamsRight / a.teams : 1) - (b.teams ? b.teamsRight / b.teams : 1) || (a.people ? a.peopleRight / a.people : 1) - (b.people ? b.peopleRight / b.people : 1));

  async function copy(text) {
    try { await navigator.clipboard.writeText(text); toast('Copied'); }
    catch { const t = document.createElement('textarea'); t.value = text; document.body.append(t); t.select(); let ok = false; try { ok = document.execCommand('copy'); } catch { /* blocked */ } t.remove(); toast(ok ? 'Copied' : 'Copying is blocked here'); }
  }
  const setupNote = '<div class="narrow"><h1>Not connected yet</h1><p>This page needs a database before it can run a session. The steps are in the “Team Based Learning sessions” part of the site’s README.</p></div>';

  return { demo, ready, rpc, esc, letter, $, plural, store, draw, toast, clock, poll, stepName, cardHtml, resultsHtml, votesHtml, hardest, copy, setupNote };
})();
