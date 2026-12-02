#!/usr/bin/env node
'use strict';
// The merge hook's only reader of a Bash command (#755): it lexes the command text as shell words and reports every merge it holds.
//   node merge-command.cjs < command-text
// One line per finding on stdout, exit 0:
//   merge <gh|api|script> <N|-> <repo|-> <selector|->   a merge to judge (gh pr merge, a PUT on pulls/<N>/merge, lead-merge.sh)
//   refuse <reason>                                      a merge that cannot be judged (a non-literal word, a GraphQL merge)
// Exit 2 when the text cannot be lexed (an unterminated quote or substitution). Stdlib only, no gh, no git.
// A word is LITERAL only when its source text holds no quote, backslash, `$`, backtick, glob character or brace list.
// A simple command is recognised by its first word only: `gh`, or `lead-merge.sh` (behind bash/sh, with a path). Wrappers are not
// parsed (`bash -c`, `eval`, `env`, `xargs`, a script that calls `gh`): a merge hidden in one is a written limit of the rule.
const path = require('path');

const NONLIT = /['"\\$`*?[]|\{[^}]*(?:,|\.\.)[^}]*\}/;
const RESERVED = new Set(['!', '{', 'then', 'do', 'else', 'elif', 'if', 'while', 'until', 'time']);
const MERGE_VALUE_FLAGS = new Set(['-t', '--subject', '-b', '--body', '-F', '--body-file', '-A', '--author-email', '--match-head-commit']);
const GRAPHQL_MERGE = /mergePullRequest|enablePullRequestAutoMerge/;

function backtick(src, i, cmds) { // the commands inside `...`, starting after the opening backtick; returns the index after the closing one
  let e = i;
  while (e < src.length && src[e] !== '`') { if (src[e] === '\\') e++; e++; }
  if (e >= src.length) throw new Error('unterminated backtick');
  parseSeq(src.slice(i, e), 0, false, cmds);
  return e + 1;
}

function scanBody(body, cmds) { // an unquoted heredoc body still runs its $(...) and backticks
  let k = 0;
  while (k < body.length) {
    if (body[k] === '\\') k += 2;
    else if (body.startsWith('$(', k)) k = parseSeq(body, k + 2, true, cmds);
    else if (body[k] === '`') k = backtick(body, k + 1, cmds);
    else k++;
  }
}

function readHeredoc(src, i, h, cmds) { // consume the body of a heredoc, from index i; returns the index after its delimiter line
  let body = '';
  while (i < src.length) {
    const e = src.indexOf('\n', i);
    const line = (e < 0 ? src.slice(i) : src.slice(i, e)).replace(/\r$/, '');
    i = e < 0 ? src.length : e + 1;
    if ((h.strip ? line.replace(/^\t+/, '') : line) === h.delim) break;
    body += line + '\n';
  }
  if (!h.quoted) scanBody(body, cmds);
  return i;
}

// Parse the commands of src from index start into cmds (each a list of {text, lit}). With inParen it stops after the `)` that closes a
// `$(` and returns the index after it. Nested substitutions are parsed into the same cmds list.
function parseSeq(src, start, inParen, cmds) {
  const n = src.length;
  let i = start, cur = null, cmd = [], depth = 0;
  const pend = [];
  const endWord = () => { if (cur) { cmd.push({ text: cur.text, lit: !NONLIT.test(cur.src) }); cur = null; } };
  const endCmd = () => { endWord(); if (cmd.length) cmds.push(cmd); cmd = []; };
  const word = () => cur || (cur = { text: '', src: '' });
  while (i < n) {
    const ch = src[i];
    if (ch === '\n') {
      endCmd(); i++;
      for (const h of pend) i = readHeredoc(src, i, h, cmds);
      pend.length = 0;
    } else if (ch === ' ' || ch === '\t' || ch === '\r') { endWord(); i++; }
    else if (ch === ';' || ch === '&' || ch === '|') { endCmd(); i++; }
    else if (ch === '(') { endCmd(); depth++; i++; }
    else if (ch === ')') {
      endCmd();
      if (depth > 0) { depth--; i++; } else if (inParen) return i + 1; else i++;
    } else if (ch === '#' && !cur) { while (i < n && src[i] !== '\n') i++; }
    else if (ch === '<' && src[i + 1] === '<' && src[i + 2] !== '<') {
      endWord();
      let j = i + 2, strip = false, delim = '', quoted = false;
      if (src[j] === '-') { strip = true; j++; }
      while (src[j] === ' ' || src[j] === '\t') j++;
      while (j < n && !/[\s;&|()<>]/.test(src[j])) {
        const c = src[j];
        if (c === "'" || c === '"') {
          const e = src.indexOf(c, j + 1);
          if (e < 0) throw new Error('unterminated quote');
          quoted = true; delim += src.slice(j + 1, e); j = e + 1;
        } else if (c === '\\') { quoted = true; delim += src[j + 1] || ''; j += 2; }
        else { delim += c; j++; }
      }
      pend.push({ delim, strip, quoted });
      i = j;
    } else if (ch === "'") {
      const e = src.indexOf("'", i + 1);
      if (e < 0) throw new Error('unterminated quote');
      const w = word(); w.text += src.slice(i + 1, e); w.src += src.slice(i, e + 1); i = e + 1;
    } else if (ch === '"') {
      const w = word(); w.src += '"'; i++;
      let closed = false;
      while (i < n) {
        const c = src[i];
        if (c === '"') { w.src += '"'; i++; closed = true; break; }
        if (c === '\\' && i + 1 < n) {
          const d = src[i + 1];
          w.src += c + d;
          if ('\\"$`'.includes(d)) w.text += d; else if (d !== '\n') w.text += c + d;
          i += 2;
        } else if (c === '$' && src[i + 1] === '(') { i = parseSeq(src, i + 2, true, cmds); w.text += '$()'; w.src += '$'; }
        else if (c === '`') { i = backtick(src, i + 1, cmds); w.text += '`'; w.src += '`'; }
        else { w.text += c; w.src += c; i++; }
      }
      if (!closed) throw new Error('unterminated quote');
    } else if (ch === '\\') {
      if (src[i + 1] === '\n') { i += 2; continue; }
      const w = word(); w.text += src[i + 1] || ''; w.src += '\\' + (src[i + 1] || ''); i += 2;
    } else if (ch === '$' && src[i + 1] === '(') {
      const w = word(); i = parseSeq(src, i + 2, true, cmds); w.text += '$()'; w.src += '$';
    } else if (ch === '`') {
      const w = word(); i = backtick(src, i + 1, cmds); w.text += '`'; w.src += '`';
    } else { const w = word(); w.text += ch; w.src += ch; i++; }
  }
  if (inParen) throw new Error('unterminated $(');
  endCmd();
  return i;
}

const merge = (out, kind, num, repo, sel) => out.push(['merge', kind, num || '-', repo || '-', sel || '-'].join(' '));
const refuse = (out, reason) => out.push('refuse ' + reason);

// The repository named by a -R/--repo flag at args[i]: {repo (a word), next index} or null when args[i] is not such a flag.
function repoFlag(args, i) {
  const t = args[i].text;
  if (t === '-R' || t === '--repo') return args[i + 1] ? { repo: args[i + 1], next: i + 2 } : { repo: null, next: i + 1 };
  if (t.startsWith('--repo=')) return { repo: { text: t.slice(7), lit: args[i].lit }, next: i + 1 };
  if (t.startsWith('-R') && t.length > 2) return { repo: { text: t.slice(2), lit: args[i].lit }, next: i + 1 };
  return null;
}

// Read the repository word: its text when literal, or false after reporting a refusal.
function repoText(out, w) {
  if (!w) return '';
  if (!w.lit) { refuse(out, 'the repository is not a literal word'); return false; }
  return w.text;
}

function ghApi(args, out) {
  let method = null;
  for (let i = 0; i < args.length; i++) {
    const t = args[i].text;
    if ((t === '-X' || t === '--method') && args[i + 1]) { method = args[i + 1]; i++; }
    else if (t.startsWith('--method=')) method = { text: t.slice(9), lit: args[i].lit };
    else if (t.startsWith('-X') && t.length > 2) method = { text: t.slice(2), lit: args[i].lit };
  }
  if (args.some((w) => w.text === 'graphql') && args.some((w) => GRAPHQL_MERGE.test(w.text))) {
    refuse(out, 'a GraphQL merge cannot be checked here; merge through scripts/lead-merge.sh <N>');
    return;
  }
  for (const w of args) {
    const m = /pulls\/([^/]*)\/merge$/.exec(w.text);
    if (!m) continue;
    if (!method) continue; // a read
    if (!method.lit) { refuse(out, 'the method of a call on a pull request merge path is not a literal word'); continue; }
    if (method.text.toUpperCase() !== 'PUT') continue;
    if (!w.lit || !/^[0-9]+$/.test(m[1])) { refuse(out, 'the pull request number of the merge path is not a literal word'); continue; }
    const r = /^\/?repos\/(.+)\/pulls\//.exec(w.text);
    merge(out, 'api', m[1], r ? r[1] : '-', '-');
  }
}

function ghPrMerge(args, out, repoWord) { // args: the words after `merge`
  let pr = null;
  for (let i = 0; i < args.length;) {
    const rf = repoFlag(args, i);
    if (rf) { if (rf.repo) repoWord = rf.repo; i = rf.next; continue; }
    const t = args[i].text;
    if (t.startsWith('-')) { i += MERGE_VALUE_FLAGS.has(t) ? 2 : 1; continue; }
    pr = args[i]; break;
  }
  let repo = repoText(out, repoWord);
  if (repo === false) return;
  if (!pr) { merge(out, 'gh', '', repo, ''); return; }
  if (!pr.lit) { refuse(out, 'the pull request of the merge is not a literal word'); return; }
  if (/^[0-9]+$/.test(pr.text)) { merge(out, 'gh', pr.text, repo, ''); return; }
  const u = /^https?:\/\/[^/]+\/([^/]+\/[^/]+)\/pull\/([0-9]+)(?:[/?#].*)?$/.exec(pr.text);
  if (u) { merge(out, 'gh', u[2], repo || u[1], ''); return; }
  merge(out, 'gh', '', repo, pr.text);
}

function gh(args, out) { // args: the words after `gh`
  let repoWord = null;
  const pos = [];
  for (let i = 0; i < args.length;) {
    const rf = repoFlag(args, i);
    if (rf) { if (rf.repo) repoWord = rf.repo; i = rf.next; continue; }
    if (args[i].text.startsWith('-')) { i++; continue; }
    pos.push(i);
    if (args[pos[0]].text === 'api') {
      const rest = args.slice(i + 1);
      ghApi(rest, out);
      return;
    }
    if (pos.length === 2) {
      if (args[pos[0]].text === 'pr' && args[pos[1]].text === 'merge') ghPrMerge(args.slice(i + 1), out, repoWord);
      return;
    }
    i++;
  }
}

function script(args, out) { // args: the words after lead-merge.sh
  let repoWord = null, pr = null;
  for (let i = 0; i < args.length;) {
    const rf = repoFlag(args, i);
    if (rf) { if (rf.repo) repoWord = rf.repo; i = rf.next; continue; }
    const t = args[i].text;
    if (t === '--tick-ids') { i += 2; continue; }
    if (t.startsWith('-')) { i++; continue; }
    pr = args[i]; break;
  }
  const repo = repoText(out, repoWord);
  if (repo === false) return;
  if (pr && !pr.lit) { refuse(out, 'the pull request number of lead-merge.sh is not a literal word'); return; }
  merge(out, 'script', pr && /^[0-9]+$/.test(pr.text) ? pr.text : '', repo, '');
}

function interpret(ws, out) {
  let k = 0;
  while (k < ws.length && (/^[A-Za-z_][A-Za-z0-9_]*=/.test(ws[k].text) || RESERVED.has(ws[k].text))) k++;
  const a = ws.slice(k);
  if (!a.length) return;
  const base = path.basename(a[0].text);
  if (base === 'gh') return gh(a.slice(1), out);
  if (base === 'lead-merge.sh') return script(a.slice(1), out);
  if (base === 'bash' || base === 'sh') {
    for (let m = 1; m < a.length; m++) {
      if (a[m].text === '-c') return; // a wrapper: not parsed
      if (a[m].text.startsWith('-')) continue;
      if (path.basename(a[m].text) === 'lead-merge.sh') script(a.slice(m + 1), out);
      return;
    }
  }
}

function findings(text) {
  const cmds = [];
  parseSeq(text, 0, false, cmds);
  const out = [];
  for (const c of cmds) interpret(c, out);
  return out;
}

function main(argv) {
  void argv;
  let text;
  try { text = require('fs').readFileSync(0, 'utf8'); } catch (e) { process.stderr.write('merge-command: cannot read stdin\n'); return 2; }
  let out;
  try { out = findings(text); } catch (e) { process.stderr.write('merge-command: ' + e.message + '\n'); return 2; }
  if (out.length) process.stdout.write(out.join('\n') + '\n');
  return 0;
}

module.exports = { findings, main };
if (require.main === module) process.exit(main(process.argv.slice(2)));
