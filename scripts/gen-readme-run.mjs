// The README's "one run" diagram: the 24 links of a lgtmgate run, in three paths (advance, correct, escalate).
// Usage: node scripts/gen-readme-run.mjs .github/assets/run-workflow.svg
//        node scripts/gen-readme-run.mjs .github/assets/run-workflow-dark.svg '{"theme":"dark"}'   (GitHub's dark theme)
//        node scripts/gen-readme-run.mjs .github/assets/run-workflow-still.svg '{"still":true}'   (no animation)
//        node scripts/gen-readme-run.mjs .github/assets/run-workflow-still-dark.svg '{"theme":"dark","still":true}'
//        node scripts/gen-readme-run.mjs <dir>/frame.svg '{"at":14}'   (one frozen frame, second 14 of the loop)
// Node stdlib only. Output: one SVG, CSS keyframes (none in the still), no JS, no web font, no external resource.
//
// What the scene says: the whole figure, then the ADVANCE path, the CORRECT path, the turns of Sam, of Nick and of
// Morgan each followed by its escalation, then the ESCALATE path. A dot counts one automatic correction.
// The stills are shown under prefers-reduced-motion and linked under the diagram in the README.
// The README's <img> alt text is "One lgtmgate run, one diagram with three paths. " followed by describe(): nothing
// checks it, update it when a link changes.
import { writeFileSync } from 'node:fs';

const [OUT_PATH, JSON_OPTIONS] = process.argv.slice(2);
const OPTIONS = JSON.parse(JSON_OPTIONS || '{}');
const THEME = OPTIONS.theme === 'dark' ? 'dark' : 'light';
const MOTION = !OPTIONS.still;

const COLOR = {
  light: { page: '#F7F6F3', line: '#DDDBE6', ink: '#1E1B3A', mute: '#5B6472',
    acc: '#5B3FE0', accFill: '#EEEAFD', det: '#1B84C4', detInk: '#1D5A94', detFill: '#E3F0FB', bad: '#C62F3C', you: '#F1EEE6', youLine: '#8A806A' },
  dark: { page: '#0F1319', line: '#30363D', ink: '#E6EDF3', mute: '#9DA7B3',
    acc: '#9475F0', accFill: '#2A2550', det: '#1FA3C9', detInk: '#9CCBF5', detFill: '#1D3550', bad: '#E5605C', you: '#1E1D1A', youLine: '#80775F' },
}[THEME];

// ---------------------------------------------------------------------------------------------------------------- layout
const BRICKS = {
  you: { name: 'You', kind: 'human', verb: 'launch · arbitrate · order merge' },
  lead: { name: 'Lead', aside: '(your session)', kind: 'agent', verb: 'launch run · triage returns' },
  theo: { name: 'Theo', kind: 'agent', verb: 'diagnose' },
  sam: { name: 'Sam', kind: 'agent', verb: 'plan' },
  nick: { name: 'Nick', kind: 'agent', verb: 'code' },
  morgan: { name: 'Morgan', kind: 'agent', verb: 'review' },
  replay: { name: 'Replay script', kind: 'script', verb: 'replay proofs · tick' },
  script: { name: 'Merge script', kind: 'script', verb: 'reuse or replay · merge' },
};
const WIDTH = 920, HEIGHT = 718;
const FULL = [16, WIDTH - 32];
const YOU_Y = 76, YOU_H = 40, LEAD_Y = 216, LEAD_H = 44, ROW = 444, AGENT_H = 52, CY = ROW + AGENT_H / 2, BOT = ROW + AGENT_H;
const AGENTS = ['theo', 'sam', 'nick', 'morgan'];
const ax = (index) => 16 + 176 * index;
const AGENT_W = 80, R = 13;
const gx = (index) => ax(index) + AGENT_W + 22;
const SX = 724, SW = 156;
// The replay that follows the review sits on its own row under the agents; RMID is where its side links leave.
const RX = 640, RW = 140, RY = 600, RMID = RY + AGENT_H / 2;
const top = (y) => LEAD_Y + LEAD_H + y;
const A = 304, B = 372;
const CAUSE_Y = 414;   // baseline of the after-loop cause, the line nearest the "if"

// The 24 links: from, to, category, route (points), label lines, label placement, position of the order number,
// and for an escalation that follows a loop the cause reached after the turns.
// Escalations that follow a loop: causes with no loop first, then (nearest the "if") the cause reached after the turns.
const LINKS = {
  1: ['you', 'lead', 'advance', [[110, YOU_Y + YOU_H], [110, LEAD_Y]], ['issue to deliver', 'human gates', 'merge order'], { on: [110, 162] }, [110, 138]],
  2: ['lead', 'theo', 'advance', [[40, top(0)], [40, ROW]], ['run', 'launched'], { on: [40, A] }, [40, A - 22]],
  3: ['theo', 'sam', 'advance', [[gx(0) + R, CY], [ax(1), CY]], ['issue', 'confirmed'], { by: [gx(0) + 43, CY + 24, 'middle'] }, [gx(0) + 31, CY]],
  4: ['sam', 'nick', 'advance', [[gx(1) + R, CY], [ax(2), CY]], ['plan', 'conforms'], { by: [gx(1) + 43, CY + 24, 'middle'] }, [gx(1) + 31, CY]],
  5: ['nick', 'morgan', 'advance', [[gx(2) + R, CY], [ax(3), CY]], ['PR open', 'checks', 'green'], { by: [gx(2) + 43, CY + 24, 'middle'] }, [gx(2) + 31, CY]],
  6: ['morgan', 'replay', 'advance', [[gx(3) + R, CY], [676, CY], [676, RY]], ['LGTM'], { on: [676, 552] }, [676, 522]],
  7: ['replay', 'lead', 'advance', [[710, RY], [710, top(0)]], ['green: ticked,', 'status set,', 'out of draft'], { on: [710, A] }, [710, A - 22]],
  8: ['lead', 'you', 'advance', [[560, LEAD_Y], [560, YOU_Y + YOU_H]], ['PR ready', 'to merge'], { on: [560, 164] }, [560, 141]],
  9: ['lead', 'script', 'advance', [[756, top(0)], [756, ROW]], ['merge on', 'your order'], { on: [756, B] }, [756, B - 22]],
  10: ['script', 'script', 'advance', [[836, BOT], [836, BOT + 16], [772, BOT + 16], [772, BOT]], ['nothing changed: reuse', 'else replay', 'CI green · tick · merge'], { by: [804, BOT + 36, 'middle'] }, [804, BOT + 16]],
  11: ['sam', 'sam', 'correct', [[gx(1), CY + R], [gx(1), BOT + 22], [ax(1) + 44, BOT + 22], [ax(1) + 44, BOT]], ['plan to redo'], { by: [(gx(1) + ax(1) + 44) / 2, BOT + 41, 'middle'] }],
  12: ['nick', 'nick', 'correct', [[gx(2), CY + R], [gx(2), BOT + 22], [ax(2) + 44, BOT + 22], [ax(2) + 44, BOT]], ['mechanical', 'check failed'], { by: [(gx(2) + ax(2) + 44) / 2, BOT + 41, 'middle'] }],
  13: ['morgan', 'nick', 'correct', [[gx(3), CY + R], [gx(3), BOT + 74], [ax(2) + 26, BOT + 74], [ax(2) + 26, BOT]], ['changes requested'], { on: [524, BOT + 78] }],
  14: ['replay', 'nick', 'correct', [[RX, RMID], [ax(2) + 8, RMID], [ax(2) + 8, BOT]], ['red replay · same 3 rounds'], { on: [514, RMID + 4] }],
  15: ['replay', 'sam', 'correct', [[676, RY + AGENT_H], [676, 682], [ax(1) + 16, 682], [ax(1) + 16, BOT]], ['wrong proof: back to plan'], { on: [432, 686] }],
  16: ['script', 'lead', 'correct', [[808, ROW], [808, top(0)]], ['merge refused:', 'red proof · box', 'verdict · list', 'CI · base'], { on: [808, A - 12] }],
  17: ['theo', 'lead', 'escalate', [[gx(0), CY - R], [gx(0), top(0)]], ['issue refuted', 'design decision', 'agent died'], { on: [gx(0), B] }],
  18: ['sam', 'lead', 'escalate', [[gx(1), CY - R], [gx(1), top(0)]], ['plan rejected', 'one-way door', 'agent died'], { on: [gx(1), 0] }, null, 'not conforming'],
  19: ['nick', 'lead', 'escalate', [[gx(2), CY - R], [gx(2), top(0)]], ['no PR', 'agent died'], { on: [gx(2), 0] }, null, 'preflight stuck'],
  20: ['morgan', 'lead', 'escalate', [[gx(3), CY - R], [gx(3), top(0)]], ['PR conflicting', 'agent died'], { on: [gx(3), 0] }, null, 'review unresolved'],
  21: ['replay', 'lead', 'escalate', [[RX + RW, RMID], [896, RMID], [896, top(0)]], ['human gate open', 'red in sandbox', 'cannot replay', 'still red', 'wrong proof twice'], { by: [892, RMID + 20, 'end'], bold: 2 }],
  22: ['lead', 'lead', 'escalate', [[270, LEAD_Y], [270, LEAD_Y - 28], [340, LEAD_Y - 28], [340, LEAD_Y]], ['agent died', 'no PR', 'preflight stuck'], { by: [350, 176, 'start'] }],
  23: ['lead', 'you', 'escalate', [[690, LEAD_Y], [690, YOU_Y + YOU_H]], ['issue refuted', 'plan refused', 'design decision', 'review unresolved', 'human gates left'], { by: [701, 141, 'start'] }],
  24: ['script', 'lead', 'escalate', [[860, ROW], [860, top(0)]], ['human', 'gate', 'unticked'], { on: [860, B] }],
};
const AFTER = { 18: 11, 19: 12, 20: 13 };   // escalate link -> the loop its after-loop cause follows
const IDS = Object.keys(LINKS).map(Number);

const TITLE = 'One lgtmgate run';
const CATS = ['advance', 'correct', 'escalate'];
const NAME = { advance: 'ADVANCE', correct: 'CORRECT', escalate: 'ESCALATE' };

const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const text = (x, y, s, cls, anchor = 'start', extra = '') => `<text x="${x}" y="${y}" class="${cls}" text-anchor="${anchor}"${extra}>${esc(s)}</text>`;

// Approximate advance widths at 12.5px medium, only to size knock-outs.
const width = (s) => [...s].reduce((n, c) => n + (/[il.,:'!|]/.test(c) ? 3.4 : /[ftrj\- ()]/.test(c) ? 4.6 : /[mwMW]/.test(c) ? 10.4 : /[A-Z]/.test(c) ? 8.6 : c === '·' ? 4.2 : 7.0), 0);

function pathD(points, head) {
  const radius = 6;
  let d = `M${points[0][0]} ${points[0][1]}`;
  for (let index = 1; index < points.length - 1; index += 1) {
    const [px, py] = points[index - 1], [x, y] = points[index], [nx, ny] = points[index + 1];
    const a = Math.min(radius, Math.hypot(x - px, y - py) / 2), b = Math.min(radius, Math.hypot(nx - x, ny - y) / 2);
    d += ` L${x - Math.sign(x - px) * a} ${y - Math.sign(y - py) * a} Q${x} ${y} ${x + Math.sign(nx - x) * b} ${y + Math.sign(ny - y) * b}`;
  }
  const [ex, ey] = points.at(-1), [qx, qy] = points.at(-2);
  const ux = Math.sign(ex - qx), uy = Math.sign(ey - qy);
  d += head ? ` L${ex - ux * 6} ${ey - uy * 6}` : ` L${ex} ${ey}`;
  const bx = ex - ux * 9, by = ey - uy * 9;
  return { d, head: `M${ex} ${ey} L${bx - uy * 4.5} ${by + ux * 4.5} L${bx + uy * 4.5} ${by - ux * 4.5} Z` };
}
const pointList = (points) => points.map((q) => q.join(',')).join(' ');

// -------------------------------------------------------------------------------------------------------------- timeline
// Seconds. all | ADVANCE | CORRECT | Sam's turns | Nick's turns | Morgan's turns | ESCALATE
const T = 36;
const PH = { all: [0, 4], advance: [4, 8], correct: [8, 12], sam: [12, 17], nick: [17, 22], morgan: [22, 31], escalate: [31, 36] };
// Moments inside the turn phases (absolute seconds). One mark per automatic correction before the escalation,
// as read in workflows/deliver-pipeline.js.
const LOOP = {
  11: { phase: PH.sam, marks: [14.2], out: 15.0 },
  12: { phase: PH.nick, marks: [19.2], out: 20.0 },
  13: { phase: PH.morgan, marks: [23.7, 25.7, 27.7], out: 28.6 },
};
const FADE = 0.3;
const DIM = THEME === 'dark' ? 0.22 : 0.16;

const sheets = new Map();   // identical lit intervals share one animation
const css = [];
const percent = (t) => +((t / T) * 100).toFixed(3);
const addAnimation = (name, frames) => css.push(`@keyframes ${name}{${frames}}.${name}{animation:${name} ${T}s linear infinite}`);

// Class that is at `hi` during the intervals and `lo` elsewhere, with a short fade before each change.
function lit(intervals, { hi = 1, lo = DIM } = {}) {
  if (!MOTION) return '';
  const merged = [];
  [...intervals].sort((p, q) => p[0] - q[0]).forEach(([a, b]) => {
    const last = merged.at(-1);
    if (last && a <= last[1] + 1e-9) last[1] = Math.max(last[1], b); else merged.push([a, b]);
  });
  const key = JSON.stringify([merged, hi, lo]);
  if (!sheets.has(key)) {
    const name = `k${sheets.size}`;
    const value = (t) => (merged.some(([a, b]) => t >= a && t < b) ? hi : lo);
    const edges = [...new Set(merged.flat())].filter((t) => t > 0 && t < T).sort((p, q) => p - q);
    let frames = `0%{opacity:${value(0)}}`;
    edges.forEach((t) => { frames += `${percent(t - FADE)}%{opacity:${value(t - 0.01)}}${percent(t)}%{opacity:${value(t + 0.01)}}`; });
    frames += `${percent(T - FADE)}%{opacity:${value(T - 0.5)}}100%{opacity:${value(0)}}`;
    addAnimation(name, frames);
    sheets.set(key, name);
  }
  return sheets.get(key);
}
const group = (cls, inner) => (cls ? `<g class="${cls}">${inner}</g>` : inner);

// When each thing is in front.
const base = (cat) => [PH.all, PH[cat]];
function linkOn(id) {
  const [, , cat] = LINKS[id];
  const extra = [];
  if (LOOP[id]) extra.push(LOOP[id].phase);
  if (id === 5) extra.push(PH.morgan);                       // Morgan's turns come back through this line
  if (AFTER[id]) extra.push([LOOP[AFTER[id]].out, LOOP[AFTER[id]].phase[1]]);
  return [...base(cat), ...extra];
}

// ----------------------------------------------------------------------------------------------------------------- lines
function linkLines(id) {
  const [from, to, cat, route] = LINKS[id];
  const cls = lit(linkOn(id));
  const { d, head } = pathD(route, true);
  const attributes = `data-link="${id}" data-from="${from}" data-to="${to}" data-cat="${cat}"`;
  return group(cls, `<path d="${d}" class="l ${cat}" ${attributes} data-points="${pointList(route)}"/><path d="${head}" class="h ${cat}"/>`);
}

// ----------------------------------------------------------------------------------------------------------------- marks
function dot(x, y, hollowDuring) {
  let out = `<circle cx="${x}" cy="${y}" r="4.5" class="pip"/>`;
  // Hollow until its turn has been run; the base picture (still, reduced motion) shows it full.
  if (MOTION && hollowDuring) out += `<circle cx="${x}" cy="${y}" r="2.6" class="hollow ${lit([hollowDuring], { hi: 1, lo: 0 })}"/>`;
  return out;
}
function loopDots(id) {
  const xs = id === 13 ? [606, 619, 632] : [id === 11 ? 265 : 441];
  const y = id === 13 ? BOT + 74 : BOT + 22;
  const cls = lit(linkOn(id));
  const { phase, marks } = LOOP[id];
  return group(cls, `<g data-mark="loop-${id}">${xs.map((x, k) => dot(x, y, [phase[0], marks[k]])).join('')}</g>`);
}

// ---------------------------------------------------------------------------------------------------------------- labels
const plain = (id, list, x, y, anchor, cls, bold = 0) => group(cls, list.map((s, index) => text(x, y + index * 15, s, index < list.length - bold ? 'label' : 'label cause', anchor, ` data-of="${id}"`)).join(''));
const knock = (id, cx, y, w, h) => `<rect x="${cx - w / 2}" y="${y}" width="${w}" height="${h}" class="knock" data-knock="${id}"/>`;
const listKnock = (id, cx, y, list) => knock(id, cx, y - 13, Math.ceil(Math.max(...list.map(width))) + 8, list.length * 15 + 3);

// A cause list, then under it the cause reached after the loop's turns, with as many dots as the loop has.
function afterLabel(id, cx) {
  const [, , cat, , list, , , after] = LINKS[id];
  const { out: outAt, phase, marks } = LOOP[AFTER[id]];
  const count = marks.length;
  const causeY = CAUSE_Y + 4 - 11;
  const firstY = causeY - 9 - list.length * 15;
  let result = listKnock(id, cx, firstY, list);
  result += plain(id, list, cx, firstY, 'middle', lit(base(cat)));
  result += knock(id, cx, causeY - 13, Math.ceil(width(after) * 1.07) + 4, 15 + 3);
  const causeClass = lit(base(cat).concat([[outAt, phase[1]]]));
  const dotsWidth = (count - 1) * 13 + 9;
  result += knock(id, cx, causeY + 6, dotsWidth + 6, 11);
  const dots = Array.from({ length: count }, (_, k) => dot(cx - dotsWidth / 2 + 4.5 + 13 * k, causeY + 11.5)).join('');
  const cause = text(cx, causeY, after, 'label cause', 'middle', ` data-of="${id}"`);
  return result + group(causeClass, `${cause}<g data-mark="cause-${id}">${dots}</g>`);
}

function linkLabel(id) {
  const [, , cat, , list, place, , after] = LINKS[id];
  const cls = lit(base(cat).concat(LOOP[id] ? [LOOP[id].phase] : []));
  if (place.by) return plain(id, list, place.by[0], place.by[1], place.by[2], cls, place.bold);
  const [cx, y] = place.on;
  if (after) return afterLabel(id, cx);
  return listKnock(id, cx, y, list) + plain(id, list, cx, y, 'middle', cls);
}

// ---------------------------------------------------------------------------------------------------------------- bricks
const disc = (x, y, n, data = true) => `<circle cx="${x}" cy="${y}" r="8.5" class="disc"${data ? ` data-num="${n}"` : ''}/>${text(x, y + 3.8, String(n), 'num', 'middle')}`;
const number = (id) => (LINKS[id][6] ? group(lit(base('advance')), disc(...LINKS[id][6], id)) : '');

function shape(kind, x, y, w, h) {
  if (kind === 'script') {
    const k = 10;
    return `<path d="M${x + k} ${y} H${x + w - k} L${x + w} ${y + k} V${y + h - k} L${x + w - k} ${y + h} H${x + k} L${x} ${y + h - k} V${y + k} Z" class="b script"/>`;
  }
  return `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${kind === 'human' ? h / 2 : 9}" class="b ${kind}"/>`;
}

// Bricks are in front except when someone else's path is: then they step back.
const EVERYONE = [PH.all, PH.advance, PH.escalate];
const BRICK_ON = {
  you: EVERYONE, theo: EVERYONE, script: [...EVERYONE, PH.correct], replay: [...EVERYONE, PH.correct],
  lead: [...EVERYONE, PH.correct, ...Object.values(LOOP).map((l) => [l.out, l.phase[1]])],
  sam: [...EVERYONE, PH.correct, PH.sam],
  nick: [...EVERYONE, PH.correct, PH.nick, PH.morgan],
  morgan: [...EVERYONE, PH.correct, PH.morgan],
};
const dimBrick = (key) => lit(BRICK_ON[key], { lo: 0.35 });
// The page rect under a dimmed brick keeps lines from showing through it.
const under = (key, x, y, w, h) => (MOTION ? shape(BRICKS[key].kind, x, y, w, h).replace(/class="[^"]*"/, 'class="under"') : '');
const brickGroup = (key, [x, y, w, h], words) => `<g data-brick="${key}" data-box="${x},${y},${w},${h}">${under(key, x, y, w, h)}${group(dimBrick(key), shape(BRICKS[key].kind, x, y, w, h) + words)}</g>`;

function brick(key, x, y, w, h) {
  const b = BRICKS[key];
  const cx = x + w / 2, t = y + (h - 32) / 2;
  return brickGroup(key, [x, y, w, h], text(cx, t + 13, b.name, 'name', 'middle') + text(cx, t + 29, b.verb, 'verb', 'middle'));
}
function bar(key, y, h) {
  const b = BRICKS[key];
  const [x, w] = FULL;
  const words = `<text x="${x + w / 2}" y="${y + h / 2 + 5}" text-anchor="middle"><tspan class="name">${esc(b.name)}</tspan>${b.aside ? `<tspan class="aside" dx="5">${esc(b.aside)}</tspan>` : ''}<tspan class="verb" dx="14">${esc(b.verb)}</tspan></text>`;
  return brickGroup(key, [x, y, w, h], words);
}
function diamond(cx, owner) {
  const d = `M${cx} ${CY - R} L${cx + R} ${CY} L${cx} ${CY + R} L${cx - R} ${CY} Z`;
  return `<g data-gate="${owner}" data-box="${cx - R},${CY - R},${2 * R},${2 * R}">` +
    (MOTION ? `<path d="${d}" class="under"/>` : '') +
    group(dimBrick(owner), `<path d="${d}" class="gate"/>${text(cx, CY + 4, 'if', 'iftext', 'middle')}`) + '</g>';
}

function legend() {
  const y = 56;
  const sample = (x, cat, length) => `<path d="M${x} ${y - 4} h${length}" class="l ${cat}"/><path d="M${x + length + 8} ${y - 4} l-9 -4.5 v9 Z" class="h ${cat}"/>`;
  const frontOf = {
    advance: [PH.advance],
    correct: [PH.correct, [PH.sam[0], LOOP[11].out], [PH.nick[0], LOOP[12].out], [PH.morgan[0], LOOP[13].out]],
    escalate: [PH.escalate, ...Object.values(LOOP).map((l) => [l.out, l.phase[1]])],
  };
  const entry = (x, cat, tw, w, extra = '') =>
    (MOTION ? `<rect x="${x - 4}" y="${y + 8}" width="${w}" height="3" rx="1.5" class="mark m-${cat} ${lit(frontOf[cat], { lo: 0 })}"/>` : '') +
    group(lit([PH.all, ...frontOf[cat]]), text(x, y, NAME[cat], 'panel') + sample(x + tw, cat, 38) + extra);
  let out = entry(16, 'advance', 82, 134, disc(16 + 82 + 15, y - 4, 'n', false));
  out += entry(186, 'correct', 86, 138);
  out += entry(360, 'escalate', 94, 146);
  const turnsOn = lit([PH.all, [PH.correct[0], PH.morgan[1]]]);
  out += group(turnsOn, `<g data-mark="key">${dot(560, y - 4)}</g>${text(570, y, '1 automatic fix', 'verb')}`);
  out += `<rect x="${WIDTH - 196}" y="${y - 10}" width="18" height="12" rx="3.5" class="b agent"/>${text(WIDTH - 172, y, 'agent', 'verb')}`;
  out += `<path d="M${WIDTH - 111} ${y - 11} l7 7 l-7 7 l-7 -7 Z" class="gate"/>${text(WIDTH - 98, y, 'deterministic', 'verb')}`;
  return out;
}

// ------------------------------------------------------------------------- the travelling token: one lap = one automatic turn
function token(id, stops) {
  // stops: [seconds, [x, y] | null]. null hides the token (an agent is working, or nothing to show).
  const name = `tok${id}`;
  let frames = '';
  let last = stops.find((s) => s[1])[1];
  const put = (t, p, o) => { frames += `${percent(t)}%{transform:translate(${p[0]}px,${p[1]}px);opacity:${o}}`; };
  put(0, last, 0);
  stops.forEach(([t, p], index) => {
    const before = stops[index - 1]?.[1];
    if (p) {
      if (!before) put(t - 0.01, p, 0);
      put(t, p, 1);
      last = p;
    } else {
      put(t, last, before ? 1 : 0);
      put(t + 0.01, last, 0);
    }
  });
  put(T, last, 0);
  addAnimation(name, frames);
  return `<circle r="6" class="token ${name}"/>`;
}
// Waypoints along a route, timed by length, between t0 and t1.
function along(route, t0, t1) {
  const lengths = route.slice(1).map((p, index) => Math.hypot(p[0] - route[index][0], p[1] - route[index][1]));
  const total = lengths.reduce((a, b) => a + b, 0);
  let run = 0;
  return route.map((p, index) => {
    if (index) run += lengths[index - 1];
    return [+(t0 + (t1 - t0) * (run / total)).toFixed(3), p];
  });
}
const gate = (index) => [gx(index), CY];
const goingUp = (index, t0) => along([gate(index), [gx(index), CY - R], [gx(index), top(8)]], t0, t0 + 1.5);
function tokens() {
  let correct = '', escalate = '';
  [[11, 1], [12, 2]].forEach(([id, index]) => {
    const t0 = LOOP[id].phase[0], back = [ax(index) + AGENT_W, CY];
    correct += token(id, [
      [t0 + 0.4, gate(index)], [t0 + 0.9, gate(index)], ...along(LINKS[id][3], t0 + 0.9, t0 + 2.2), [t0 + 2.2, null],
      ...along([back, gate(index)], t0 + 2.4, t0 + 2.8), [t0 + 3.0, gate(index)], [t0 + 3.0, null],
    ]);
    escalate += token(`${id}up`, [...goingUp(index, LOOP[id].out), [t0 + 4.8, [gx(index), top(8)]], [t0 + 4.8, null]]);
  });
  const t0 = PH.morgan[0];
  const stops = [];
  for (let k = 0; k < 3; k += 1) {
    const s = t0 + 0.3 + 2 * k;
    const nickOut = [ax(2) + AGENT_W, CY];
    stops.push([s, gate(3)], [s + 0.2, gate(3)], ...along(LINKS[13][3], s + 0.2, s + 1.4), [s + 1.4, null],
      ...along([nickOut, gate(2), [ax(3), CY]], s + 1.55, s + 1.95), [s + 1.95, null]);
  }
  stops.push([t0 + 6.35, gate(3)], [LOOP[13].out, gate(3)], [LOOP[13].out, null]);
  correct += token(13, stops);
  escalate += token('13up', [...goingUp(3, LOOP[13].out), [t0 + 8.7, [gx(3), top(8)]], [t0 + 8.7, null]]);
  return correct + escalate;
}

// ------------------------------------------------------------------------------------------------------------------ text
const SPOKEN = [
  'issue to deliver, human gates, merge order', 'run launched', 'issue confirmed', 'plan conforms', 'PR open, checks green',
  'LGTM', 'green: ticked, status set, out of draft', 'PR ready to merge', 'merge on your order',
  'nothing changed: reuse the green replay, else replay; CI green, tick, merge',
  'plan to redo (once, then not conforming escalates)', 'mechanical check failed (once, then preflight stuck escalates)',
  'changes requested (up to three rounds, then review unresolved escalates)',
  'red replay, fixed in the same three rounds', 'wrong proof, back to the plan (once)',
  'merge refused: red proof, box, verdict, list, CI, base',
  'issue refuted, design decision, agent died', 'plan rejected, one-way door, agent died; after the redo: not conforming',
  'no PR, agent died; after the fix: preflight stuck', 'PR conflicting, agent died; after the rounds: review unresolved',
  'human gate open, red in sandbox, cannot replay; after the rounds: still red; after the return to the plan: wrong proof twice',
  'agent died, no PR, preflight stuck', 'issue refuted, plan refused, design decision, review unresolved, human gates left', 'human gate unticked',
];
const RULE = 'Agents judge, the script routes: each return of Theo, Sam, Nick and Morgan passes an if of the workflow script.';
function describe() {
  const name = (key) => (BRICKS[key].kind === 'script' ? BRICKS[key].name.toLowerCase() : BRICKS[key].name);
  const style = { advance: 'solid dark lines, numbered', correct: 'solid red lines', escalate: 'dashed red lines' };
  return CATS.map((category) => `${NAME[category]} (${style[category]}): ` + Object.values(LINKS).map((l, index) => [l, index]).filter(([l]) => l[2] === category)
    .map(([l, index]) => `${category === 'advance' ? `${index + 1}, ` : ''}${name(l[0])} to ${name(l[1])}: ${SPOKEN[index]}`).join('; ') + '.').join(' ') + ` ${RULE}`;
}

// -------------------------------------------------------------------------------------------------------------- assembly
// The order of the calls is the paint order, and it also numbers the animations.
function scene() {
  let out = text(16, 28, TITLE, 'title') + legend();
  AGENTS.forEach((a, index) => {
    const route = [[ax(index) + AGENT_W, CY], [gx(index) - R, CY]];
    out += group(dimBrick(a), `<path d="${pathD(route, false).d}" class="l stub" data-stub="${a}" data-points="${pointList(route)}"/>`);
  });
  out += IDS.map(linkLines).join('');
  // Knock-outs, then the token, then the words: the token stays in sight along its whole way (it is never hidden by a
  // label's page-coloured patch) and goes into an agent under its brick.
  const labels = IDS.map(linkLabel).join('');
  const patches = /<rect [^>]*class="knock"[^>]*\/>/g;
  out += (labels.match(patches) || []).join('');
  if (MOTION) out += tokens();
  out += labels.replace(patches, '');
  out += [11, 12, 13].map(loopDots).join('');
  // The one automatic return to the plan after a wrong proof: same dot, on its own line.
  out += group(lit(linkOn(15)), `<g data-mark="loop-15">${dot(632, 682)}</g>`);
  out += IDS.map(number).join('');
  out += AGENTS.map((a, index) => diamond(gx(index), a)).join('');
  out += bar('you', YOU_Y, YOU_H) + bar('lead', LEAD_Y, LEAD_H);
  out += AGENTS.map((a, index) => brick(a, ax(index), ROW, AGENT_W, AGENT_H)).join('') + brick('replay', RX, RY, RW, AGENT_H) + brick('script', SX, ROW, SW, AGENT_H);
  return out;
}

// Reads the animations registered by scene(): call it after.
function styleSheet() {
  const c = COLOR;
  let style = `text{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Inter,Helvetica,Arial,sans-serif;fill:${c.ink}}` +
    '.title{font-size:17px;font-weight:700}.panel{font-size:14px;font-weight:800;letter-spacing:1.2px}' +
    '.name{font-size:15px;font-weight:700}.aside{font-size:13px;font-weight:500}.label{font-size:12.5px;font-weight:500}.cause{font-weight:700}' +
    `.verb{font-size:12px;fill:${c.mute}}.iftext{font-size:12px;font-weight:800;fill:${c.detInk}}` +
    `.num{font-size:11px;font-weight:800;fill:${c.page}}.disc{fill:${c.ink}}.knock{fill:${c.page}}.under{fill:${c.page}}` +
    '.b{stroke-width:1.5}' +
    `.agent{fill:${c.accFill};stroke:${c.acc}}.script{fill:${c.detFill};stroke:${c.det}}.human{fill:${c.you};stroke:${c.youLine}}` +
    `.gate{fill:${c.detFill};stroke:${c.det};stroke-width:1.5}` +
    '.l{fill:none;stroke-width:1.75}.h{stroke:none}' +
    `.l.stub{stroke:${c.mute}}` +
    `.l.advance{stroke:${c.ink}}.h.advance{fill:${c.ink}}.l.correct{stroke:${c.bad}}.h.correct{fill:${c.bad}}` +
    `.l.escalate{stroke:${c.bad};stroke-dasharray:6 4}.h.escalate{fill:${c.bad}}` +
    // marks
    `.pip{fill:${c.bad};stroke:${c.page};stroke-width:2;paint-order:stroke}.hollow{fill:${c.page};opacity:0}` +
    `.glyph{fill:none;stroke-width:1.6}.glyph.correct{stroke:${c.bad}}.glyph.onbad{stroke:${c.page}}.onbadfill{fill:${c.page}}` +
    `.cell{fill:${c.page};stroke:${c.bad};stroke-width:1.5}.cellup{fill:${c.bad}}` +
    `.token{fill:${c.bad};stroke:${c.page};stroke-width:4;paint-order:stroke;opacity:0}` +
    `.mark{opacity:0}.m-advance{fill:${c.ink}}.m-correct,.m-escalate{fill:${c.bad}}`;
  if (MOTION) {
    // The un-animated state is the complete figure: every link visible, every mark full, no token, no focus marker.
    style += css.join('');
    if (OPTIONS.at !== undefined) style += `*{animation-delay:-${OPTIONS.at}s!important;animation-play-state:paused!important}`;
    style += '@media (prefers-reduced-motion:reduce){*{animation:none!important}}';
  }
  return style;
}

if (!OUT_PATH) throw new Error('usage: node scripts/gen-readme-run.mjs <out.svg> [json options]');
const body = scene();
const motionNote = MOTION ? ' Animation: the whole figure, then the ADVANCE path, the CORRECT path, the turns of Sam, of Nick and of Morgan each followed by its escalation, then the ESCALATE path.' : '';
const svg = `<?xml version="1.0" encoding="UTF-8"?>\n<!-- Generated by scripts/gen-readme-run.mjs (${THEME}, ${MOTION ? 'animated' : 'still'}). CSS keyframes only, no JS, no web font. -->\n` +
  `<svg viewBox="0 0 ${WIDTH} ${HEIGHT}" width="${WIDTH}" height="${HEIGHT}" xmlns="http://www.w3.org/2000/svg" role="img" aria-labelledby="t d">` +
  `<title id="t">${TITLE}: how links go forward, back, or up to the Lead</title><desc id="d">${esc(describe() + motionNote)}</desc>` +
  `<style>${styleSheet()}</style><rect width="${WIDTH}" height="${HEIGHT}" rx="12" fill="${COLOR.page}"/>${body}</svg>\n`;
writeFileSync(OUT_PATH, svg);
console.log(`wrote ${OUT_PATH} (${svg.length} bytes, ${MOTION ? `loop ${T}s` : 'still'})`);
