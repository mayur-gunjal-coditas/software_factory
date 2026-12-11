// Turns GitHub API data into the factory board. Pure functions, shared by
// docs/index.html (browser) and tests/board.test.js (Node).
(function (exports) {
  'use strict';

  const STAGES = [
    { key: 'backlog', label: 'Backlog' },
    { key: 'in-progress', label: 'In progress' },
    { key: 'verify', label: 'Verify' },
    { key: 'needs-human', label: 'Needs human' },
    { key: 'done', label: 'Done' },
  ];

  // Most advanced label wins if an issue somehow carries several.
  const OPEN_ORDER = ['needs-human', 'verify', 'in-progress', 'backlog'];
  // Feature plans: waiting for approval needs a person; approved means a build is starting.
  const ALIAS = { 'factory:plan-review': 'factory:needs-human', 'factory:plan-approved': 'factory:in-progress' };

  function stageOf(issue) {
    const names = (issue.labels || []).map((l) => (typeof l === 'string' ? l : l.name)).map((n) => ALIAS[n] || n);
    if (!names.some((n) => n.startsWith('factory:'))) return null;
    if (issue.state === 'closed') return 'done';
    return OPEN_ORDER.find((s) => names.includes('factory:' + s)) || null;
  }

  // finish.sh writes: _agent-factory · agent: <agent> · model: <model>_
  function parseFooter(text) {
    const m = /agent-factory · agent: ([^·_\n]+?) · model: ([^_\n]+?)_/.exec(text || '');
    return m ? { agent: m[1].trim(), model: m[2].trim() } : null;
  }

  // merge-reviewer writes: ### Merge confidence: High
  function parseConfidence(text) {
    const m = /Merge confidence:\s*\**\s*(High|Medium|Low)\b/i.exec(text || '');
    return m ? m[1][0].toUpperCase() + m[1].slice(1).toLowerCase() : null;
  }

  // issues, pulls and runs are the raw arrays from the GitHub REST API, newest first.
  function buildBoard(issues, pulls, runs) {
    const prByIssue = new Map();
    for (const p of pulls || []) {
      const m = /^factory\/issue-(\d+)$/.exec((p.head && p.head.ref) || '');
      if (m && !prByIssue.has(Number(m[1]))) prByIssue.set(Number(m[1]), p);
    }
    // An issues-event run is titled with the issue's title; the newest run per title wins.
    const runByTitle = new Map();
    for (const r of runs || []) {
      if (!runByTitle.has(r.display_title)) runByTitle.set(r.display_title, r);
    }

    const cards = [];
    for (const issue of issues || []) {
      if (issue.pull_request) continue;
      const stage = stageOf(issue);
      if (!stage) continue;
      const pr = prByIssue.get(issue.number);
      const footer = pr ? parseFooter(pr.body) : null;
      const run = runByTitle.get(issue.title);
      cards.push({
        number: issue.number,
        title: issue.title,
        url: issue.html_url,
        stage,
        agent: footer ? footer.agent : null,
        model: footer ? footer.model : null,
        pr: pr
          ? {
              url: pr.html_url,
              number: pr.number,
              sha: pr.head && pr.head.sha, // the commit a person approves; the merge is pinned to it
              state: pr.merged_at ? 'merged' : pr.state,
              confidence: parseConfidence(pr.body),
            }
          : null,
        run: run ? { url: run.html_url, status: run.status, conclusion: run.conclusion } : null,
      });
    }

    const columns = STAGES.map((s) => ({ ...s, cards: cards.filter((c) => c.stage === s.key) }));

    const byAgent = new Map();
    for (const c of cards) {
      if (!c.pr || !c.agent) continue;
      const a = byAgent.get(c.agent) || { agent: c.agent, prs: 0, merged: 0 };
      a.prs += 1;
      if (c.pr.state === 'merged') a.merged += 1;
      byAgent.set(c.agent, a);
    }

    return {
      columns,
      totals: {
        issues: cards.length,
        prs: cards.filter((c) => c.pr).length,
        merged: cards.filter((c) => c.pr && c.pr.state === 'merged').length,
        needsHuman: cards.filter((c) => c.stage === 'needs-human').length,
      },
      agents: [...byAgent.values()].sort((a, b) => b.prs - a.prs),
    };
  }

  Object.assign(exports, { STAGES, stageOf, parseFooter, parseConfidence, buildBoard });
})(typeof module === 'object' && module.exports ? module.exports : (window.Board = {}));
