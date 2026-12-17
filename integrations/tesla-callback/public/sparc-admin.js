// SPARC Admin: search and filter the log, show "x min ago", and refresh quietly every minute.
(() => {
  const $ = (s, root = document) => root.querySelector(s);
  const $$ = (s, root = document) => [...root.querySelectorAll(s)];

  const analytics = '/sparc/admin/analytics';
  const addLink = (before, url, title, cls) => {
    if (!before) return;
    const a = document.createElement('a');
    a.href = url;
    a.className = cls;
    a.textContent = title;
    before.before(a);
  };
  if (!$('.top a[href="' + analytics + '"]')) {
    addLink($('.top .toplink') || $('.top form'), analytics, 'Analytics', 'toplink');
  }
  for (const account of $$('.account[id^="u-"]')) {
    addLink($('.compose', account) || account.lastElementChild,
      analytics + '?user=' + encodeURIComponent(account.id.slice(2)), 'View analytics', 'btn analytics-link');
  }
  for (const field of $$('.an-select select, .an-select input[type="date"]')) {
    field.addEventListener('change', () => {
      if (field.form.checkValidity()) field.form.requestSubmit();
    });
  }

  // Software Updates: publish a signed release file (sparc_release.py build). The server checks the signature
  // with SPARC_RELEASE_KEYS; the signing key never comes near the browser.
  for (const upload of $$('form[data-upload]')) {
    upload.addEventListener('submit', async event => {
      event.preventDefault();
      const out = $('output', upload), file = $('input[type=file]', upload).files[0], button = $('button', upload);
      if (!file) return;
      if (file.size > 4.4e6) { out.textContent = 'That file is too large.'; return; }
      button.disabled = true;
      out.textContent = 'Checking signature…';
      try {
        const response = await fetch(upload.dataset.upload, { method: 'POST', credentials: 'same-origin',
          headers: { 'Content-Type': 'application/json' }, body: await file.text() });
        const reply = await response.json().catch(() => ({}));
        if (response.ok && reply.url) { location.href = reply.url; return; }
        out.textContent = reply.error || 'Couldn’t publish.';
      } catch {
        out.textContent = 'Couldn’t reach SPARC Admin.';
      }
      button.disabled = false;
    });
  }

  const ago = at => {
    const diff = Date.now() - Date.parse(at);
    if (!Number.isFinite(diff)) return 'never';
    if (diff < 60e3) return 'just now';
    if (diff < 36e5) return Math.floor(diff / 60e3) + ' min ago';
    if (diff < 864e5) return Math.floor(diff / 36e5) + ' h ago';
    return Math.floor(diff / 864e5) + ' d ago';
  };
  const paint = () => {
    $$('[data-ago]').forEach(el => { el.textContent = ago(el.dataset.ago); });
    $$('[data-w]').forEach(el => { el.style.width = Math.max(0, Math.min(100, Number(el.dataset.w))) + '%'; });
    $$('[data-at]').forEach(el => { el.style.left = 'calc(' + Math.max(0, Math.min(100, Number(el.dataset.at))) + '% - 1px)'; });
  };

  const KEY = 'sparc-admin-filter';
  const saved = JSON.parse(sessionStorage.getItem(KEY) || '{}');
  const q = $('#q'), problems = $('#problems');
  if (q && saved.q) q.value = saved.q;
  if (problems && saved.problems) problems.checked = true;

  const filter = () => {
    const list = $('#log');
    if (!list) return;
    const text = (q?.value || '').trim().toLowerCase();
    const onlyProblems = problems?.checked;
    sessionStorage.setItem(KEY, JSON.stringify({ q: q?.value || '', problems: !!onlyProblems }));
    let shown = 0;
    $$('.row', list).forEach(row => {
      const ok = (!text || row.dataset.search.includes(text))
        && (!onlyProblems || row.classList.contains('tone-bad') || row.classList.contains('tone-warn'));
      row.hidden = !ok;
      if (ok) shown += 1;
    });
    $$('.day', list).forEach(day => {
      let next = day.nextElementSibling, any = false;
      while (next && !next.classList.contains('day')) { if (!next.hidden) { any = true; break; } next = next.nextElementSibling; }
      day.hidden = !any;
    });
    const empty = $('#log-empty');
    if (empty) {
      empty.hidden = shown > 0;
      if (!shown && list.children.length) empty.textContent = 'Nothing matches';
    }
  };
  q?.addEventListener('input', filter);
  problems?.addEventListener('change', filter);
  document.addEventListener('keydown', e => {
    if (e.key === '/' && q && document.activeElement !== q && !/INPUT|TEXTAREA/.test(document.activeElement?.tagName)) { e.preventDefault(); q.focus(); }
    if (e.key === 'Escape' && document.activeElement === q) { q.value = ''; filter(); q.blur(); }
  });
  document.addEventListener('click', e => {
    const button = e.target.closest('[data-confirm]');
    if (button && !confirm(button.dataset.confirm)) e.preventDefault();
    $$('details.menu[open]').forEach(menu => { if (!menu.contains(e.target)) menu.open = false; });
  });

  // Swap the live parts of the page without losing the search box, scroll or an open menu.
  const refresh = async () => {
    if (document.hidden || $('details.menu[open]') || !$('[data-live]')) return;
    try {
      const response = await fetch(location.href, { credentials: 'same-origin', cache: 'no-store' });
      if (!response.ok || response.redirected) return;
      const doc = new DOMParser().parseFromString(await response.text(), 'text/html');
      $$('[data-live]').forEach(part => {
        const fresh = part.id && doc.getElementById(part.id);
        if (fresh && fresh.innerHTML !== part.innerHTML) part.innerHTML = fresh.innerHTML;
      });
      paint();
      filter();
    } catch { /* offline: try again next minute */ }
  };
  // Chart hover: the text in data-tip, above the pointer.
  const tip = $('#tip');
  document.addEventListener('pointermove', e => {
    const target = e.target.closest?.('[data-tip]');
    if (!tip) return;
    if (!target) { tip.hidden = true; return; }
    tip.textContent = target.dataset.tip;
    tip.style.left = Math.min(window.innerWidth - 90, Math.max(90, e.clientX)) + 'px';
    tip.style.top = e.clientY + 'px';
    tip.hidden = false;
  });
  document.addEventListener('pointerleave', () => { if (tip) tip.hidden = true; });

  // "Sent" shows once: a reload doesn't repeat it.
  const here = new URL(location.href);
  const flags = ['sent', 'pushed', 'error', 'saved'].filter(k => here.searchParams.has(k));
  if (flags.length) {
    flags.forEach(k => here.searchParams.delete(k));
    history.replaceState(null, '', here.pathname + here.search + here.hash);
  }

  paint();
  filter();
  setInterval(paint, 30e3);
  setInterval(refresh, 60e3);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
})();
