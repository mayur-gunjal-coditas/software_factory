#!/usr/bin/env node
// Token and cost metering for agent phases. Agents that report usage (Claude Code with
// --output-format json) are measured; others are logged as "not measured", never guessed.
//   usage.js record <phase> <usage.jsonl>   reads the agent's JSON on stdin, prints its result
//                                           text and a "factory: usage" line, appends a record
//   usage.js total <usage.jsonl>            prints the run's total
'use strict';
const fs = require('fs');

const n = (x) => Math.round(Number(x) || 0).toLocaleString('en-US');
// Turns and seconds go last, so readers of the older line format still match.
const steps = (u) => (u.turns || u.secs ? `, ${u.turns} turn${u.turns === 1 ? '' : 's'}, ${u.secs}s` : '');
const line = (label, u) => u
  ? `factory: usage ${label}: ${n(u.in)} in, ${n(u.out)} out, $${u.cost.toFixed(4)}${steps(u)}`
  : `factory: usage ${label}: not measured for this agent`;

function parse(text) {
  let j;
  try { j = JSON.parse(text.trim().split('\n').filter(Boolean).pop() || ''); } catch { return null; }
  if (!j || typeof j !== 'object') return null;
  const result = typeof j.result === 'string' ? j.result : '';
  if (!j.usage) return { result, usage: null };
  const u = j.usage;
  return {
    result,
    usage: {
      in: (u.input_tokens || 0) + (u.cache_creation_input_tokens || 0) + (u.cache_read_input_tokens || 0),
      out: u.output_tokens || 0,
      cost: Number(j.total_cost_usd) || 0,
      turns: Number(j.num_turns) || 0,
      secs: Math.round((Number(j.duration_ms) || 0) / 1000),
    },
  };
}

function record(phase, file, text) {
  const p = parse(text);
  if (!p) return `${text}\n${line(phase, null)}`;
  if (p.usage) fs.appendFileSync(file, JSON.stringify({ phase, ...p.usage }) + '\n');
  return `${p.result}\n${line(phase, p.usage)}`;
}

function total(file) {
  if (!fs.existsSync(file)) return line('total', null);
  const t = { in: 0, out: 0, cost: 0, turns: 0, secs: 0 };
  for (const l of fs.readFileSync(file, 'utf8').split('\n').filter(Boolean)) {
    const r = JSON.parse(l);
    t.in += r.in; t.out += r.out; t.cost += r.cost; t.turns += r.turns || 0; t.secs += r.secs || 0;
  }
  return line('total', t);
}

if (require.main === module) {
  const [cmd, a, b] = process.argv.slice(2);
  if (cmd === 'record') console.log(record(a, b, fs.readFileSync(0, 'utf8')));
  else if (cmd === 'total') console.log(total(a));
  else { console.error('usage: usage.js record <phase> <file> | total <file>'); process.exit(1); }
}
module.exports = { parse, record, total };
