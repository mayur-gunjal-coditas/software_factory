// Dashboard page: fetches public GitHub data and draws the board from docs/board.js.
// All GitHub text is untrusted: it is only ever set with textContent.
(function () {
  'use strict';
  const REPO_RE = /^[\w.-]+\/[\w.-]+$/;
  const $ = (id) => document.getElementById(id);
  const repoIn = $('repo');
  const tokenIn = $('token');
  const statusEl = $('status');
  // Set by local/server.js, which holds the token itself; null on GitHub Pages.
  const PROXY = window.AF_API || null;
  let timer = null;
  let shownRepo = ''; // the repo the board on screen belongs to

  function el(tag, attrs, ...kids) {
    const n = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (k === 'text') n.textContent = v;
      else n.setAttribute(k, v);
    }
    for (const k of kids) if (k) n.append(k);
    return n;
  }
  // Only github.com links: an API response could in theory carry any URL.
  function link(url, text) {
    return /^https:\/\/github\.com\//.test(url || '')
      ? el('a', { href: url, target: '_blank', rel: 'noopener noreferrer', text })
      : el('span', { text });
  }
  function setStatus(text, isError) {
    statusEl.textContent = text;
    statusEl.className = isError ? 'error' : '';
  }

  async function api(path, token) {
    const headers = { Accept: 'application/vnd.github+json' };
    if (token && !PROXY) headers.Authorization = 'Bearer ' + token;
    const res = await fetch((PROXY || 'https://api.github.com') + path, { headers });
    const left = res.headers.get('x-ratelimit-remaining');
    if (res.status === 404) return { data: [], left };
    if (!res.ok) {
      throw new Error(res.status === 403 && left === '0'
        ? 'GitHub rate limit reached. Add a token or wait an hour.'
        : 'GitHub said ' + res.status + ' for ' + path);
    }
    return { data: await res.json(), left };
  }

  function runBadge(run) {
    if (!run) return null;
    if (run.status !== 'completed') return el('span', { class: 'badge warn', text: 'run: ' + run.status });
    const cls = run.conclusion === 'success' ? 'ok' : 'bad';
    return el('span', { class: 'badge ' + cls }, link(run.url, 'run: ' + run.conclusion));
  }
  function prBadge(pr) {
    if (!pr) return null;
    const cls = pr.state === 'merged' ? 'ok' : pr.state === 'closed' ? 'bad' : '';
    return el('span', { class: 'badge ' + cls }, link(pr.url, 'PR: ' + pr.state));
  }
  function confBadge(c) {
    if (!c) return null;
    const cls = { High: 'ok', Medium: 'warn', Low: 'bad' }[c];
    return el('span', { class: 'badge ' + cls, text: 'confidence: ' + c });
  }

  // Only on the local server with a write token: approve (merge) or reject a factory PR in Verify.
  function actions(c) {
    if (!window.AF_ACTIONS || c.stage !== 'verify' || !c.pr || c.pr.state !== 'open') return null;
    const go = async (kind, question, btns) => {
      if (!confirm(question)) return;
      btns.forEach((b) => (b.disabled = true));
      setStatus(kind === 'approve' ? 'Merging…' : 'Rejecting…');
      try {
        const res = await fetch('/act/' + kind, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-Agent-Factory': '1' },
          body: JSON.stringify({ repo: shownRepo, issue: c.number, pr: c.pr.number, sha: c.pr.sha }),
        });
        const out = await res.json().catch(() => ({}));
        if (res.ok) await load(); // refresh first so the result message stays on screen
        setStatus(out.message || 'Server said ' + res.status, !res.ok);
      } catch (e) {
        setStatus(e.message, true);
      }
      btns.forEach((b) => (b.disabled = false));
    };
    const approve = el('button', { type: 'button', class: 'approve', text: 'Approve & merge' });
    const reject = el('button', { type: 'button', class: 'reject', text: 'Reject' });
    const btns = [approve, reject];
    approve.addEventListener('click', () => go('approve',
      `Merge PR #${c.pr.number} for issue #${c.number}?\nOnly the commit you see now (${(c.pr.sha || '').slice(0, 7)}) is merged.`, btns));
    reject.addEventListener('click', () => go('reject',
      `Reject PR #${c.pr.number}? It gets a comment and issue #${c.number} moves to Needs human.`, btns));
    return el('div', { class: 'actions' }, approve, reject);
  }

  function render(board) {
    const t = board.totals;
    $('totals').replaceChildren(
      ...[['Issues', t.issues], ['PRs opened', t.prs], ['Merged', t.merged], ['Needs human', t.needsHuman]]
        .map(([k, v]) => el('div', { class: 'tile' }, el('b', { text: String(v) }), el('span', { text: k }))),
    );
    $('board').replaceChildren(...board.columns.map((col) => el('div', { class: 'col' },
      el('h2', { text: col.label + ' (' + col.cards.length + ')' }),
      ...(col.cards.length ? col.cards.map((c) => el('article', { class: 'card' },
        link(c.url, '#' + c.number + ' ' + c.title),
        el('div', { class: 'meta' },
          prBadge(c.pr), confBadge(c.pr && c.pr.confidence), runBadge(c.run),
          c.agent ? el('span', { class: 'badge', text: c.agent + (c.model ? ' · ' + c.model : '') }) : null),
        actions(c),
      )) : [el('p', { class: 'empty', text: 'Nothing here' })]),
    )));
    $('agents').replaceChildren(board.agents.length ? el('table', {},
      el('caption', { text: 'Results by agent' }),
      el('tr', {}, ...['Agent', 'PRs', 'Merged', 'Merge rate'].map((h) => el('th', { scope: 'col', text: h }))),
      ...board.agents.map((a) => el('tr', {},
        el('td', { text: a.agent }), el('td', { text: String(a.prs) }), el('td', { text: String(a.merged) }),
        el('td', { text: Math.round((100 * a.merged) / a.prs) + '%' }))),
    ) : '');
  }

  async function load() {
    const repo = repoIn.value.trim();
    if (!REPO_RE.test(repo)) return setStatus('Enter a repository as owner/name.', true);
    const token = tokenIn.value.trim();
    localStorage.setItem('af-repo', repo);
    if (token) sessionStorage.setItem('af-token', token); else sessionStorage.removeItem('af-token');
    history.replaceState(null, '', '?repo=' + encodeURIComponent(repo));
    setStatus('Loading…');
    try {
      const [issues, pulls, runs] = await Promise.all([
        api('/repos/' + repo + '/issues?state=all&per_page=100', token),
        api('/repos/' + repo + '/pulls?state=all&per_page=100', token),
        api('/repos/' + repo + '/actions/workflows/factory.yml/runs?per_page=50', token),
      ]);
      shownRepo = repo;
      render(window.Board.buildBoard(issues.data, pulls.data, runs.data.workflow_runs || []));
      setStatus('Updated ' + new Date().toLocaleTimeString() +
        (runs.left !== null ? ' · ' + runs.left + ' API calls left' : ''));
    } catch (e) {
      setStatus(e.message, true);
    }
    // Without a token the limit is 60 calls an hour (3 per load), so only auto-refresh with one.
    clearInterval(timer);
    if (token || PROXY) timer = setInterval(load, 60000);
  }

  repoIn.value = new URLSearchParams(location.search).get('repo') || localStorage.getItem('af-repo') || '';
  tokenIn.value = sessionStorage.getItem('af-token') || '';
  if (PROXY) $('token-field').hidden = true;
  $('load').addEventListener('click', load);
  repoIn.addEventListener('keydown', (e) => { if (e.key === 'Enter') load(); });
  if (REPO_RE.test(repoIn.value)) load();
})();
