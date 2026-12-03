#!/usr/bin/env node
'use strict';
// The merge hook's only reader of a Bash command (#755): it lexes the command text as shell words and reports every merge it holds.
//   node merge-command.cjs < command-text
// One line per finding on stdout, exit 0:
//   merge <gh|api|script> <N|-> <repository|-> <selector|->   a merge to judge (gh pr merge, a PUT on pulls/<N>/merge, lead-merge.sh)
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

function backtick(source, index, cmds) { // the commands inside `...`, starting after the opening backtick; returns the index after the closing one
  let endAt = index;
  while (endAt < source.length && source[endAt] !== '`') { if (source[endAt] === '\\') endAt++; endAt++; }
  if (endAt >= source.length) throw new Error('unterminated backtick');
  parseSeq(source.slice(index, endAt), 0, false, cmds);
  return endAt + 1;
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

function readHeredoc(source, index, h, cmds) { // consume the body of a heredoc, from index index; returns the index after its delimiter line
  let body = '';
  while (index < source.length) {
    const endAt = source.indexOf('\n', index);
    const line = (endAt < 0 ? source.slice(index) : source.slice(index, endAt)).replace(/\r$/, '');
    index = endAt < 0 ? source.length : endAt + 1;
    if ((h.strip ? line.replace(/^\t+/, '') : line) === h.delim) break;
    body += line + '\n';
  }
  if (!h.quoted) scanBody(body, cmds);
  return index;
}

// Parse the commands of source from index start into cmds (each a list of {text, lit}). With inParen it stops after the `)` that closes a
// `$(` and returns the index after it. Nested substitutions are parsed into the same cmds list.
function parseSeq(source, start, inParen, cmds) {
  const n = source.length;
  let index = start, current = null, command = [], depth = 0, redirect = false;
  const pend = [];
  // A redirection target (the word after `>`, `<`, `>>`, `2>`, `>&`...) is no argument of the command: it is dropped from the words.
  const endWord = () => { if (current) { if (redirect) redirect = false; else command.push({ text: current.text, lit: !NONLIT.test(current.source) }); current = null; } };
  const endCommand = () => { endWord(); redirect = false; if (command.length) cmds.push(command); command = []; };
  const word = () => current || (current = { text: '', source: '' });
  while (index < n) {
    const ch = source[index];
    if (ch === '\n') {
      endCommand(); index++;
      for (const h of pend) index = readHeredoc(source, index, h, cmds);
      pend.length = 0;
    } else if (ch === ' ' || ch === '\t' || ch === '\r') { endWord(); index++; }
    else if (ch === ';' || ch === '&' || ch === '|') { endCommand(); index++; }
    else if (ch === '(') { endCommand(); depth++; index++; }
    else if (ch === ')') {
      endCommand();
      if (depth > 0) { depth--; index++; } else if (inParen) return index + 1; else index++;
    } else if (ch === '#' && !current) { while (index < n && source[index] !== '\n') index++; }
    else if ((ch === '<' || ch === '>') && !(ch === '<' && source[index + 1] === '<' && source[index + 2] !== '<')) {
      if (current && /^[0-9]+$/.test(current.source)) current = null; // the file descriptor of `2>`
      else endWord();
      index++;
      if (source[index] === ch || (ch === '>' && source[index] === '|') || (ch === '<' && source[index] === '>')) index++; // >> >| <>
      if (source[index] === '&') index++; // >&1, <&0
      if (source[index] !== '(') redirect = true; // >( and <( are process substitutions: their body is the command
    } else if (ch === '<' && source[index + 1] === '<' && source[index + 2] !== '<') {
      endWord();
      let position = index + 2, strip = false, delim = '', quoted = false;
      if (source[position] === '-') { strip = true; position++; }
      while (source[position] === ' ' || source[position] === '\t') position++;
      while (position < n && !/[\s;&|()<>]/.test(source[position])) {
        const c = source[position];
        if (c === "'" || c === '"') {
          const endAt = source.indexOf(c, position + 1);
          if (endAt < 0) throw new Error('unterminated quote');
          quoted = true; delim += source.slice(position + 1, endAt); position = endAt + 1;
        } else if (c === '\\') { quoted = true; delim += source[position + 1] || ''; position += 2; }
        else { delim += c; position++; }
      }
      pend.push({ delim, strip, quoted });
      index = position;
    } else if (ch === "'") {
      const endAt = source.indexOf("'", index + 1);
      if (endAt < 0) throw new Error('unterminated quote');
      const w = word(); w.text += source.slice(index + 1, endAt); w.source += source.slice(index, endAt + 1); index = endAt + 1;
    } else if (ch === '"') {
      const w = word(); w.source += '"'; index++;
      let closed = false;
      while (index < n) {
        const c = source[index];
        if (c === '"') { w.source += '"'; index++; closed = true; break; }
        if (c === '\\' && index + 1 < n) {
          const d = source[index + 1];
          w.source += c + d;
          if ('\\"$`'.includes(d)) w.text += d; else if (d !== '\n') w.text += c + d;
          index += 2;
        } else if (c === '$' && source[index + 1] === '(') { index = parseSeq(source, index + 2, true, cmds); w.text += '$()'; w.source += '$'; }
        else if (c === '`') { index = backtick(source, index + 1, cmds); w.text += '`'; w.source += '`'; }
        else { w.text += c; w.source += c; index++; }
      }
      if (!closed) throw new Error('unterminated quote');
    } else if (ch === '\\') {
      if (source[index + 1] === '\n') { index += 2; continue; }
      const w = word(); w.text += source[index + 1] || ''; w.source += '\\' + (source[index + 1] || ''); index += 2;
    } else if (ch === '$' && source[index + 1] === '(') {
      const w = word(); index = parseSeq(source, index + 2, true, cmds); w.text += '$()'; w.source += '$';
    } else if (ch === '`') {
      const w = word(); index = backtick(source, index + 1, cmds); w.text += '`'; w.source += '`';
    } else { const w = word(); w.text += ch; w.source += ch; index++; }
  }
  if (inParen) throw new Error('unterminated $(');
  endCommand();
  return index;
}

const merge = (out, kind, prNumber, repository, sel) => out.push(['merge', kind, prNumber || '-', repository || '-', sel || '-'].join(' '));
const refuse = (out, reason) => out.push('refuse ' + reason);

// The repository named by a -R/--repo flag at words[index]: {repository (a word), next index} or null when words[index] is not such a flag.
function repositoryFlag(words, index) {
  const t = words[index].text;
  if (t === '-R' || t === '--repo') return words[index + 1] ? { repository: words[index + 1], next: index + 2 } : { repository: null, next: index + 1 };
  if (t.startsWith('--repo=')) return { repository: { text: t.slice(7), lit: words[index].lit }, next: index + 1 };
  if (t.startsWith('-R') && t.length > 2) return { repository: { text: t.slice(2), lit: words[index].lit }, next: index + 1 };
  return null;
}

// Read the repository word: its text when literal, or false after reporting a refusal.
function repositoryText(out, w) {
  if (!w) return '';
  if (!w.lit) { refuse(out, 'the repository is not a literal word'); return false; }
  return w.text;
}

function ghApi(words, out) {
  let method = null;
  for (let index = 0; index < words.length; index++) {
    const t = words[index].text;
    if ((t === '-X' || t === '--method') && words[index + 1]) { method = words[index + 1]; index++; }
    else if (t.startsWith('--method=')) method = { text: t.slice(9), lit: words[index].lit };
    else if (t.startsWith('-X') && t.length > 2) method = { text: t.slice(2), lit: words[index].lit };
  }
  if (words.some((w) => w.text === 'graphql') && words.some((w) => GRAPHQL_MERGE.test(w.text))) {
    refuse(out, 'a GraphQL merge cannot be checked here; merge through scripts/lead-merge.sh <N>');
    return;
  }
  for (const w of words) {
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

function ghPrMerge(words, out, repositoryWord) { // words: the words after `merge`
  let pr = null;
  for (let index = 0; index < words.length;) {
    const rf = repositoryFlag(words, index);
    if (rf) { if (rf.repository) repositoryWord = rf.repository; index = rf.next; continue; }
    const t = words[index].text;
    if (t.startsWith('-')) { index += MERGE_VALUE_FLAGS.has(t) ? 2 : 1; continue; }
    if (!pr) pr = words[index];
    index++;
  }
  let repository = repositoryText(out, repositoryWord);
  if (repository === false) return;
  if (!pr) { merge(out, 'gh', '', repository, ''); return; }
  if (!pr.lit) { refuse(out, 'the pull request of the merge is not a literal word'); return; }
  if (/^[0-9]+$/.test(pr.text)) { merge(out, 'gh', pr.text, repository, ''); return; }
  const u = /^https?:\/\/[^/]+\/([^/]+\/[^/]+)\/pull\/([0-9]+)(?:[/?#].*)?$/.exec(pr.text);
  if (u) { merge(out, 'gh', u[2], repository || u[1], ''); return; }
  merge(out, 'gh', '', repository, pr.text);
}

function gh(words, out) { // words: the words after `gh`
  let repositoryWord = null;
  const pos = [];
  for (let index = 0; index < words.length;) {
    const rf = repositoryFlag(words, index);
    if (rf) { if (rf.repository) repositoryWord = rf.repository; index = rf.next; continue; }
    if (words[index].text.startsWith('-')) { index++; continue; }
    pos.push(index);
    if (words[pos[0]].text === 'api') {
      const rest = words.slice(index + 1);
      ghApi(rest, out);
      return;
    }
    if (pos.length === 2) {
      if (words[pos[0]].text === 'pr' && words[pos[1]].text === 'merge') ghPrMerge(words.slice(index + 1), out, repositoryWord);
      return;
    }
    index++;
  }
}

function script(words, out) { // words: the words after lead-merge.sh
  let repositoryWord = null, pr = null;
  for (let index = 0; index < words.length;) {
    const rf = repositoryFlag(words, index);
    if (rf) { if (rf.repository) repositoryWord = rf.repository; index = rf.next; continue; }
    const t = words[index].text;
    if (t === '--tick-ids') { index += 2; continue; }
    if (t.startsWith('-')) { index++; continue; }
    if (!pr) pr = words[index];
    index++;
  }
  const repository = repositoryText(out, repositoryWord);
  if (repository === false) return;
  if (pr && !pr.lit) { refuse(out, 'the pull request number of lead-merge.sh is not a literal word'); return; }
  merge(out, 'script', pr && /^[0-9]+$/.test(pr.text) ? pr.text : '', repository, '');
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

// A simple command that moves the working directory: `cd`, `pushd`, `git -C <dir>` (also `git -C<dir>`).
function movesDirectory(ws) {
  let k = 0;
  while (k < ws.length && (/^[A-Za-z_][A-Za-z0-9_]*=/.test(ws[k].text) || RESERVED.has(ws[k].text))) k++;
  if (k >= ws.length) return false;
  const base = path.basename(ws[k].text);
  if (base === 'cd' || base === 'pushd') return true;
  return base === 'git' && ws.slice(k + 1).some((w) => w.text === '-C' || (w.text.startsWith('-C') && w.text.length > 2));
}

function findings(text) {
  const cmds = [];
  parseSeq(text, 0, false, cmds);
  const out = [];
  let moved = false;
  for (const c of cmds) {
    const before = out.length;
    interpret(c, out);
    if (moved) {
      // After a directory change the hook's own repository is not the merge's: a direct merge must name its repository (-R, a URL, an API path).
      for (let at = before; at < out.length; at++) {
        if (/^merge (?:gh|api) \S+ (?:-|\S*\{\S*) /.test(out[at])) out[at] = 'refuse a merge after cd, pushd or git -C must name its repository with -R (the hook cannot tell which repository it targets)';
      }
    }
    if (movesDirectory(c)) moved = true;
  }
  return out;
}

function main(argv) {
  void argv;
  let text;
  try { text = require('fs').readFileSync(0, 'utf8'); } catch (error) { process.stderr.write('merge-command: cannot read stdin\n'); return 2; }
  let out;
  try { out = findings(text); } catch (error) { process.stderr.write('merge-command: ' + error.message + '\n'); return 2; }
  if (out.length) process.stdout.write(out.join('\n') + '\n');
  return 0;
}

module.exports = { findings, main };
if (require.main === module) process.exit(main(process.argv.slice(2)));
